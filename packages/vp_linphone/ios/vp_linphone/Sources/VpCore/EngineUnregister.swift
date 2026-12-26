import Foundation

/// The wait for the platform's answer to a sign-out's un-REGISTER. Whatever the
/// answer, the account then goes, and everybody who waited is told once.
@MainActor public final class EngineUnregister {
  /// No longer than this for the answer: a sign-out works with no network too.
  public nonisolated static let limit: TimeInterval = 5

  private let scheduler: any VpScheduling
  private let forget: () -> Void
  private var waiters: [() -> Void] = []
  private var cancelLimit: (() -> Void)?
  private var isSent = false
  /// So that nothing planned for an earlier sign-out ends this one.
  private var turn = 0

  /// `forget` drops the account. It comes before those who wait are told.
  public init(scheduler: any VpScheduling, forget: @escaping () -> Void) {
    self.scheduler = scheduler
    self.forget = forget
  }

  public var isWaiting: Bool { !waiters.isEmpty }

  /// True for the first one, which has to send the un-REGISTER.
  public func wait(_ done: @escaping () -> Void) -> Bool {
    waiters.append(done)
    if waiters.count > 1 { return false }
    turn += 1
    isSent = false
    cancelLimit = scheduler.after(Self.limit) { [weak self] in self?.finish() }
    return true
  }

  /// liblinphone has been told to un-REGISTER.
  public func sent() { isSent = isWaiting }

  /// liblinphone's state change for the account that is leaving.
  ///
  /// A refusal by 401 is Failed, but one by 403, 404 or a server's fault is None
  /// (`register_failure` in callbacks.c). None also stands for a closed
  /// connection, so it only counts once the un-REGISTER is on its way.
  public func changed(_ state: LpRegistrationState) {
    guard isWaiting, state == .cleared || state == .failed || (state == .none && isSent) else { return }
    let mine = turn
    // Not from inside liblinphone's own callback.
    _ = scheduler.after(0) { [weak self] in
      if let self, self.turn == mine { self.finish() }
    }
  }

  /// Answered, out of time, or the engine stops. Nothing when nobody waits.
  public func finish() {
    cancelLimit?()
    cancelLimit = nil
    if waiters.isEmpty { return }
    let told = waiters
    waiters = []
    isSent = false
    forget()
    told.forEach { $0() }
  }
}
