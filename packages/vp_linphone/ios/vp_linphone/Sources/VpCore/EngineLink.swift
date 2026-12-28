import Foundation

/// The engine as `EngineLink` sees it.
@MainActor public protocol EngineLinkHost: AnyObject {
  var hasAccount: Bool { get }
  /// The account's state; `none` without one.
  var registrationState: LpRegistrationState { get }
  var isUnregistering: Bool { get }
  var hasLiveCall: Bool { get }

  /// Starts the Core if it isn't up and registers the stored account. False
  /// when there is none to register.
  func bringUp() -> Bool

  /// liblinphone reconnects and registers again by itself.
  func openLink()
  /// Every SIP connection is closed. The binding stays at the edge, with its
  /// push parameters: closing sends nothing.
  func closeLink()
  func refreshRegistration()
  /// liblinphone sends no more REGISTERs of its own for the account. Nothing is
  /// sent, and its state stays.
  func pauseRegistration()
  /// From now on a change of network registers nothing either, and nothing is
  /// sent now. Only while the network is down: liblinphone un-REGISTERs an
  /// account that has failed (`Account::unregister`), with the refused password.
  func stopRegistering()
  /// The opposite. With the connection open it registers by itself.
  func resumeRegistering()

  /// When the stored account was refused; nil when it wasn't. It is there after
  /// iOS has ended the app.
  var keptRefusal: Date? { get }
  func keepRefusal(_ at: Date?)
  /// No INVITE can come for the push that CallKit is showing a call for.
  func pushCannotConnect()

  /// Hold (or give back) iOS's background time.
  func keepAwake(_ on: Bool)
  func log(_ message: String)
}

/// When the engine keeps its connection to the edge open, on a phone that
/// suspends the app. Android has a foreground service for this; iOS has none.
///
/// - In the background with no call, the connection is closed on purpose after
///   `closeAfter`. A suspended app's TLS connection dies unseen: the edge would
///   go on sending to it, and the next request on it would hang. Closed, the
///   edge has the push contact only, and a push wakes us.
/// - Back in front, it opens and registers again.
/// - A VoIP push gets a fresh connection, unless the app is in front or a call
///   is up. No INVITE within `inviteWithin`: closed again.
/// - With a call up the connection is never closed or replaced here.
/// - A registration that fails with a call up, or with the app in front, is
///   tried again soon. liblinphone alone waits 45 to 75 s after its second try,
///   and a call with no sound for 30 s ends. After a change of network the sound
///   may come back only with a registration.
/// - A refused account isn't tried again (IOS-62). liblinphone alone would
///   send it about once a minute.
///
/// The Core itself stays up through all of it.
@MainActor public final class EngineLink {
  /// Long enough for a quick look at another app and for a request on its way.
  public static let closeAfter: TimeInterval = 5
  /// A REGISTER or un-REGISTER still running may hold the closing this long.
  public static let busyLimit: TimeInterval = 20
  /// iOS gives about 30 s in the background; the last few are for closing.
  public static let inviteWithin: TimeInterval = 25
  /// A background task has about 30 s too; what is left is for finishing.
  public static let renewWithin: TimeInterval = 20
  public static let retryAfter: TimeInterval = 1
  /// Within a wake; outside one, for each change of network.
  public static let maxRetries = 3
  /// A push may try a refused account once more after this (IOS-62).
  public static let refusalRest: TimeInterval = 600

  public private(set) var isOpen = true
  public private(set) var inFront: Bool
  public var wakeInProgress: Bool { wake != nil }

  private final class Wake {
    var retries = 0
    var cancelIdle: (() -> Void)?
    /// An INVITE is expected, so a registration doesn't end the wake.
    var forPush: Bool
    /// A background task waiting to hear whether the phone registered.
    var renewal: ((Bool) -> Void)?
    init(forPush: Bool) { self.forPush = forPush }
  }

  private struct Closing {
    let since: Date
    var due: Date
    var cancel: () -> Void
  }

  private weak var host: (any EngineLinkHost)?
  private let scheduler: any VpScheduling
  private let clock: () -> Date
  private var running = false
  private var wake: Wake?
  private var closing: Closing?
  private var awake = false
  /// iOS took its background time back: not asked for again until the app
  /// comes to the front or a push gives new time.
  private var timeIsUp = false
  /// Tries of ours since the network last changed. Not counted anew after a
  /// success: a server that takes and drops us in turn would never run out.
  private var retries = 0
  private var retryPending = false
  /// The account was refused then, and no other one has been given since.
  private var refusedAt: Date?
  /// The host keeps the time of a refusal, which a success clears.
  private var hasKept = false
  /// The account stays with liblinphone and registers nothing, on any network.
  public private(set) var isStopped = false
  public var isRefused: Bool { refusedAt != nil }

  public init(
    host: any EngineLinkHost, scheduler: any VpScheduling, inFront: Bool, clock: @escaping () -> Date = { Date() }
  ) {
    self.host = host
    self.scheduler = scheduler
    self.inFront = inFront
    self.clock = clock
  }

  // MARK: The Core

  /// A new Core starts with its connection allowed.
  public func engineStarted() {
    running = true
    isOpen = true
    planClosing()
    updateAwake()
  }

  public func engineStopped() {
    running = false
    isOpen = true
    isStopped = false
    cancelClosing()
    endWake()
    updateAwake()
  }

  // MARK: The app

  public func enteredBackground() {
    inFront = false
    planClosing()
    updateAwake()
  }

  public func enteredForeground() {
    inFront = true
    timeIsUp = false
    // The timer is well overdue: the app was suspended before it could close,
    // so the connection can't be trusted.
    let suspendedOpen = closing.map { clock().timeIntervalSince($0.due) > 2 } ?? false
    cancelClosing()
    if running {
      if !isOpen {
        // Refused: the app comes with new credentials.
        if refusedAt == nil { open() }
      } else if suspendedOpen, !hasLiveCall {
        reconnect("suspended with the connection open")
      }
    }
    updateAwake()
  }

  /// iOS is about to suspend the app.
  public func timeExpired() {
    timeIsUp = true
    if running, isOpen, !inFront, !hasLiveCall { close("background time is up") }
    endWake()
    cancelClosing()
    updateAwake()
  }

  // MARK: Calls and registration

  /// Something needs the connection now (a REGISTER, a call from Siri or a car).
  public func use() {
    guard running, refusedAt == nil else { return }
    if !isOpen { open() }
    planClosing()
    updateAwake()
  }

  /// The app has a new password, or another account. Before it registers.
  /// It is kept as a new one, with no refusal.
  public func accountGiven() {
    refusedAt = nil
    hasKept = false
    isStopped = false
  }

  /// What liblinphone sees of the network. It registers by itself when it's up,
  /// so a refused account whose call keeps the connection open is stopped first.
  public func networkChanged(_ up: Bool) {
    if up {
      retries = 0
    } else if running, isOpen, isRefused, !isStopped {
      isStopped = true
      host?.stopRegistering()
    }
  }

  /// A refused account has rested, or there is none. With no account in the Core
  /// the stored one is next, perhaps refused before iOS ended the app.
  private func mayRegister() -> Bool {
    var last = refusedAt
    if last == nil, let host, !host.hasAccount {
      last = host.keptRefusal
      hasKept = last != nil
    }
    guard let last else { return true }
    let rested = clock().timeIntervalSince(last)
    // Less than nothing: the phone's clock was set back.
    return rested < 0 || rested >= Self.refusalRest
  }

  /// A VoIP push: an INVITE is waiting at the edge for our REGISTER.
  public func push() {
    timeIsUp = false
    guard mayRegister() else {
      host?.log("push wake: the account was refused a short time ago")
      host?.pushCannotConnect()
      return
    }
    if let w = wake {
      // Another caller, whose INVITE needs the registration as much as the first.
      w.forPush = true
      w.retries = 0
      startIdleTimer()
      switch host?.registrationState {
      case .ok: host?.refreshRegistration()
      case .failed:
        if hasLiveCall { host?.refreshRegistration() } else { reconnect("push after a failed try") }
      // A REGISTER on its way: a new connection now would throw it away.
      default: break
      }
      updateAwake()
      return
    }
    start(Wake(forPush: true), "push wake")
  }

  /// The app is open, and the platform's API gives no answer: the stored account
  /// registers, as for a push, so that calls go through meanwhile. Nothing is sent
  /// for one the Core has already. False when there is none, or the edge has ever
  /// refused it: with no word from the platform, only a new password helps, and the
  /// edge bans an address for refused ones. (A push may try again: `refusalRest`.)
  public func useStored() -> Bool {
    guard let host else { return false }
    if host.hasAccount { return refusedAt == nil }
    guard refusedAt == nil, host.keptRefusal == nil else {
      host.log("the stored account was refused: not used")
      return false
    }
    isStopped = false
    guard host.bringUp() else { return false }
    if !isOpen { open() }
    planClosing()
    updateAwake()
    return true
  }

  /// A background task renews the registration: a fresh connection, a REGISTER,
  /// and closed again. `done` comes once.
  public func renew(_ done: @escaping (Bool) -> Void) {
    timeIsUp = false
    // The connection is open and kept, so liblinphone renews by itself.
    if inFront || hasLiveCall { return done(host?.registrationState == .ok) }
    guard mayRegister() else { return done(false) }
    if let w = wake {
      // The push's own REGISTER does it.
      if host?.registrationState == .ok { return done(true) }
      w.renewal?(false)
      w.renewal = done
      return
    }
    let w = Wake(forPush: false)
    w.renewal = done
    start(w, "renewal")
  }

  private func start(_ w: Wake, _ why: String) {
    refusedAt = nil
    let wasStopped = isStopped
    isStopped = false
    cancelClosing()
    wake = w
    startIdleTimer()
    updateAwake()
    if !running || host?.hasAccount != true {
      guard host?.bringUp() == true else {
        host?.log("\(why): no account to register")
        endWake()
        planClosing()
        updateAwake()
        return
      }
      if !isOpen { open() }
    } else if !isOpen {
      if wasStopped { host?.resumeRegistering() }
      open()
    } else if wasStopped {
      host?.resumeRegistering()
    } else if inFront || hasLiveCall {
      host?.refreshRegistration()
    } else {
      reconnect(why)
    }
  }

  /// A call from the app waits for the registration. Without an account there is
  /// nothing to do: the app is about to give one, with a new password, and the
  /// stored one may be out of date already.
  public func callWaiting(canRetry: Bool) {
    guard running, refusedAt == nil, host?.hasAccount == true else { return }
    if !isOpen {
      open()
    } else if canRetry, !retryPending, host?.registrationState == .failed {
      host?.refreshRegistration()
    }
  }

  /// The INVITE is here: the call's own life takes over from the wake.
  public func callArrived() {
    endWake(registered: host?.registrationState == .ok)
    cancelClosing()
    updateAwake()
  }

  /// A call started or ended.
  public func callsChanged() {
    if hasLiveCall { cancelClosing() } else { planClosing() }
    updateAwake()
    if refusedAt != nil { rest() }
  }

  /// `canRetry`: no answer or no network. Trying a refused password again
  /// won't help.
  public func registrationChanged(_ state: LpRegistrationState, canRetry: Bool) {
    if state == .ok {
      refusedAt = nil
      if hasKept { host?.keepRefusal(nil) }
      hasKept = false
    }
    if state == .failed, !canRetry { refused() }
    guard let w = wake else {
      if state == .failed, canRetry { retrySoon() }
      return
    }
    if w.renewal != nil, state == .ok || (state == .failed && !(canRetry && w.retries < Self.maxRetries)) {
      // Not from inside liblinphone's callback: this closes the connection.
      _ = scheduler.after(0) { [weak self, weak w] in
        if let self, let w { self.renewed(w, state == .ok) }
      }
      return
    }
    guard state == .failed, canRetry, w.retries < Self.maxRetries else { return }
    w.retries += 1
    _ = scheduler.after(Self.retryAfter) { [weak self, weak w] in
      guard let self, let w, self.wake === w, self.isOpen, self.host?.registrationState == .failed else { return }
      // Another call is up, and its sound may be waiting for this too.
      if self.hasLiveCall { self.host?.refreshRegistration() } else { self.reconnect("try \(w.retries + 1)") }
    }
  }

  /// On the connection there is, or the one liblinphone makes: a call may be on it.
  private func retrySoon() {
    guard shouldRetry, !retryPending, retries < Self.maxRetries else { return }
    retries += 1
    retryPending = true
    _ = scheduler.after(Self.retryAfter) { [weak self] in
      guard let self else { return }
      self.retryPending = false
      // Registering already: the network changed, or liblinphone was quicker.
      guard self.shouldRetry, self.host?.registrationState == .failed else { return }
      self.host?.log("registration failed: try \(self.retries) of ours")
      self.host?.refreshRegistration()
    }
  }

  private var shouldRetry: Bool {
    running && isOpen && wake == nil && refusedAt == nil && (inFront || hasLiveCall)
      && host?.hasAccount == true && host?.isUnregistering == false
  }

  private func refused() {
    // The sign-out's own un-REGISTER: over, whatever the answer.
    if host?.isUnregistering == true { return }
    refusedAt = clock()
    // At once: iOS may end the app.
    hasKept = true
    host?.keepRefusal(refusedAt)
    // Not from inside liblinphone's callback.
    _ = scheduler.after(0) { [weak self] in
      guard let self, self.refusedAt != nil else { return }
      self.host?.log("the account was refused: not tried again until there is a new password")
      self.rest()
      self.host?.pushCannotConnect()
    }
  }

  /// Closed, a change of network makes liblinphone register nothing. With a call
  /// up it stays open: liblinphone's own timer stops now, and the account itself
  /// when the network next goes (`networkChanged`).
  private func rest() {
    guard running else { return }
    host?.pauseRegistration()
    if isOpen, !hasLiveCall { close("the account was refused") }
  }

  private func renewed(_ w: Wake, _ registered: Bool) {
    guard wake === w, let done = w.renewal else { return }
    w.renewal = nil
    if !w.forPush {
      endWake()
      if running, isOpen, !inFront, !hasLiveCall { close(registered ? "renewed" : "not renewed") }
      updateAwake()
    }
    done(registered)
  }

  // MARK: -

  private var hasLiveCall: Bool { host?.hasLiveCall ?? false }

  private func open() {
    isOpen = true
    host?.log("connection opened")
    host?.openLink()
  }

  private func close(_ why: String) {
    // First, so what closing sets off is not taken for a lost network.
    isOpen = false
    host?.log("connection closed: \(why)")
    host?.closeLink()
  }

  private func reconnect(_ why: String) {
    close("reconnecting, \(why)")
    open()
  }

  private func planClosing() {
    cancelClosing()
    guard running, isOpen, !inFront, wake == nil, !hasLiveCall else { return }
    schedule(since: clock(), in: Self.closeAfter)
  }

  private func schedule(since: Date, in seconds: TimeInterval) {
    let cancel = scheduler.after(seconds) { [weak self] in self?.closeIfIdle() }
    closing = Closing(since: since, due: clock().addingTimeInterval(seconds), cancel: cancel)
  }

  private func closeIfIdle() {
    guard let planned = closing else { return }
    closing = nil
    guard running, isOpen, !inFront, wake == nil, !hasLiveCall else { return updateAwake() }
    if isBusy, clock().timeIntervalSince(planned.since) < Self.busyLimit {
      schedule(since: planned.since, in: 1)
      return
    }
    close("in the background")
    updateAwake()
  }

  private var isBusy: Bool {
    guard let host else { return false }
    return host.isUnregistering || host.registrationState == .progress || host.registrationState == .refreshing
  }

  private func cancelClosing() {
    closing?.cancel()
    closing = nil
  }

  private func startIdleTimer() {
    guard let w = wake else { return }
    w.cancelIdle?()
    w.cancelIdle = scheduler.after(w.forPush ? Self.inviteWithin : Self.renewWithin) { [weak self, weak w] in
      guard let self, let w, self.wake === w else { return }
      let why = w.forPush ? "no call came" : "not renewed in time"
      self.host?.log("wake over: \(why)")
      if self.running, self.isOpen, !self.inFront, !self.hasLiveCall { self.close(why) }
      self.endWake()
      self.updateAwake()
    }
  }

  private func endWake(registered: Bool = false) {
    let ended = wake
    wake = nil
    ended?.cancelIdle?()
    // Last: the background task may end with this.
    ended?.renewal?(registered)
  }

  private func updateAwake() {
    // A ringing or dialling call has no audio yet to keep the app running.
    let want = !inFront && !timeIsUp && (wake != nil || closing != nil || (running && hasLiveCall))
    guard want != awake else { return }
    awake = want
    host?.keepAwake(want)
  }
}
