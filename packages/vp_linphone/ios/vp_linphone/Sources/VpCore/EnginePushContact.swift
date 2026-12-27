import Foundation

/// The engine as `EnginePushContact` sees it.
@MainActor public protocol EnginePushContactHost: AnyObject {
  var hasLiveCall: Bool { get }
  /// Puts the account's `pn-` parameters in its SIP contact, or takes them out,
  /// with the expiry that goes with it. liblinphone then registers by itself.
  func setContact(withPush: Bool)
  func log(_ message: String)
}

/// Whether the SIP contact carries the RFC 8599 push parameters now.
///
/// The platform answers 555 to a REGISTER that has them when it can't send a
/// push. The phone then registers without them at once, so the user can go on
/// making and taking calls while the app is open, and asks again later (IOS-59).
/// Nobody refused the account: the app hears nothing of a 555 that is dealt with
/// here. Left alone, liblinphone would send the same REGISTER again every
/// minute, and the phone would have no calls at all.
@MainActor public final class EnginePushContact {
  /// Push Notification Service Not Supported (RFC 8599).
  public nonisolated static let notSupported = 555
  /// Once a 555 has come, the open app asks again this often.
  public nonisolated static let retryAfter: TimeInterval = 900
  /// No sooner than this after a 555, whatever happens (IOS-59).
  public nonisolated static let rest: TimeInterval = 600

  public enum State: Equatable, Sendable {
    /// Nobody asked for push: no `pushParam`, or no token yet.
    case none
    case push
    /// Registered without push after a 555.
    case refused
  }

  public private(set) var state = State.none
  /// From a 555, or from another try with push, until the answer. The contact
  /// at the edge is still good meanwhile.
  private var isSettling = false
  /// A 555 has come and the contact still has the parameters.
  private var mustFallBack = false
  /// So that nothing planned for an earlier contact is done to this one.
  private var turn = 0
  /// The last 555, whoever was signed in: it is about the platform.
  private var refusedAt: Date?
  private var cancelRetry: (() -> Void)?
  private weak var host: (any EnginePushContactHost)?
  private let scheduler: any VpScheduling
  private let clock: () -> Date

  public init(
    host: any EnginePushContactHost, scheduler: any VpScheduling, clock: @escaping () -> Date = { Date() }
  ) {
    self.host = host
    self.scheduler = scheduler
    self.clock = clock
  }

  /// An account is about to register, or it gets a new token. True when its
  /// contact is to carry the push parameters.
  public func registering(wantsPush: Bool) -> Bool {
    let now = wantsPush && hasRested
    start(now ? .push : wantsPush ? .refused : .none)
    if state == .refused { planRetry() }
    return now
  }

  public func accountGone() { start(.none) }

  private var hasRested: Bool {
    guard let refusedAt else { return true }
    let rested = clock().timeIntervalSince(refusedAt)
    // Less than nothing: the phone's clock was set back.
    return rested < 0 || rested >= Self.rest
  }

  /// The connection is about to open, and a REGISTER goes with it: the app came
  /// back to the front, a background renewal, a push.
  public func connecting() {
    if fallBack() { return }
    if state == .refused, hasRested { tryAgain() }
  }

  /// liblinphone's state change for the live account, with the SIP code of a
  /// failure, and whether another try may help (`EngineRegistration.canRetry`).
  /// True when it is dealt with here and nobody else should act on it.
  public func changed(_ registration: LpRegistrationState, code: Int, canRetry: Bool) -> Bool {
    switch registration {
    case .ok:
      if isSettling { host?.log(state == .push ? "push works again" : "registered without push") }
      isSettling = false
      if state == .push { refusedAt = nil }
      return false
    case .failed:
      isSettling = false
      // Without the parameters a 555 makes no sense: then it is a failure like any other.
      guard code == Self.notSupported, state == .push else {
        // The account itself is refused: a try from here would be one more failed
        // sign-in. `EngineLink` decides when there is another.
        if !canRetry { stopRetrying() }
        return false
      }
      refusedAt = clock()
      host?.log("no push on the platform now (555): registering without it")
      start(.refused)
      isSettling = true
      planRetry()
      mustFallBack = true
      let mine = turn
      // Not from inside liblinphone's callback.
      _ = scheduler.after(0) { [weak self] in
        if let self, self.turn == mine { _ = self.fallBack() }
      }
      return true
    default: return false
    }
  }

  /// Before anybody has the account refreshed. True when the contact has just
  /// changed instead, which registers by itself: a refresh in the same instant as
  /// a 555 (a push for a call) would send the old contact once more.
  public func refreshing() -> Bool { fallBack() }

  private func fallBack() -> Bool {
    guard mustFallBack else { return false }
    mustFallBack = false
    host?.setContact(withPush: false)
    return true
  }

  /// The phone is registered while it asks for push again, so the app shouldn't
  /// show that it is connecting.
  public func hides(_ event: EngineRegistrationEvent, last: EngineRegistrationEvent?) -> Bool {
    isSettling && event.state == .progress && last?.state == .ok
  }

  /// How soon a background task should register again (`EngineRefresh`). After a
  /// 555 soon, as a closed app can't ring until push works. Nobody waits for one
  /// that never had push: it can't ring closed whatever it does.
  public func renewIn(expires: Int) -> TimeInterval {
    switch state {
    case .push: return EngineRefresh.gap(expires: expires)
    case .refused: return Self.retryAfter
    case .none: return EngineRefresh.longestGap
    }
  }

  private func start(_ new: State) {
    turn += 1
    stopRetrying()
    isSettling = false
    mustFallBack = false
    state = new
  }

  private func stopRetrying() {
    cancelRetry?()
    cancelRetry = nil
  }

  /// The contact without push is refreshed by liblinphone as it is, for as long
  /// as the app stays open, so waiting for the next refresh would never ask again.
  private func planRetry() {
    cancelRetry = scheduler.after(Self.retryAfter) { [weak self] in
      guard let self, self.state == .refused else { return }
      if self.host?.hasLiveCall == true { self.planRetry() } else { self.tryAgain() }
    }
  }

  private func tryAgain() {
    start(.push)
    isSettling = true
    host?.log("trying with push again")
    host?.setContact(withPush: true)
  }
}
