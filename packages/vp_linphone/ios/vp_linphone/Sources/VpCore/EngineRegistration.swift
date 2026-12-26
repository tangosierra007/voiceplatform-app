import Foundation

/// A registration event for the app.
public struct EngineRegistrationEvent: Equatable, Sendable {
  public let state: VpRegistrationState
  public let failure: VpRegistrationFailure?
  public let sipCode: Int?

  public init(_ state: VpRegistrationState, failure: VpRegistrationFailure? = nil, sipCode: Int? = nil) {
    self.state = state
    self.failure = failure
    self.sipCode = sipCode
  }

  public static let ok = EngineRegistrationEvent(.ok, sipCode: 200)
  public static let offline = EngineRegistrationEvent(.failed, failure: .network)
}

/// What the app is told about the registration. The same as Android, but for
/// the connection this side closes itself in the background (`EngineLink`):
/// the edge still has the push contact, so the phone can be reached and
/// nothing has failed.
public enum EngineRegistration {

  /// For liblinphone's state change; nil when there is nothing to tell.
  public static func event(
    _ state: LpRegistrationState, code: Int, reason: LpReason, phrase: String?, linkOpen: Bool
  ) -> EngineRegistrationEvent? {
    // Closing the connection sets the account to None.
    if state == .none && !linkOpen { return nil }
    guard let mapped = Mapping.registrationState(state) else { return nil }
    switch mapped {
    case .ok: return .ok
    case .failed:
      var failure = Mapping.registrationFailure(code: code, reason: reason, phrase: phrase)
      if failure == .unknown, isRefusal(code) { failure = .forbidden }
      return EngineRegistrationEvent(.failed, failure: failure, sipCode: code > 0 ? code : nil)
    case .none, .progress, .cleared: return EngineRegistrationEvent(mapped)
    }
  }

  /// The state now: for a Flutter engine that attaches late, and when the
  /// network goes or comes back. With an account and no network it is a
  /// network failure (FU47): liblinphone itself reports none.
  /// `last` is the last event the app was told.
  public static func current(
    hasAccount: Bool, state: LpRegistrationState, reachable: Bool, linkOpen: Bool, last: EngineRegistrationEvent?
  ) -> EngineRegistrationEvent {
    guard hasAccount else { return EngineRegistrationEvent(.none) }
    if !linkOpen { return last ?? EngineRegistrationEvent(.progress) }
    if !reachable { return .offline }
    switch state {
    case .ok, .refreshing: return .ok
    // With the network there, liblinphone registers on its next turn.
    case .progress, .none: return EngineRegistrationEvent(.progress)
    case .failed: return EngineRegistrationEvent(.failed, failure: .unknown)
    case .cleared: return EngineRegistrationEvent(.cleared)
    case .unknown: return EngineRegistrationEvent(.none)
    }
  }

  /// Whether an account being replaced should un-REGISTER. Only one at another
  /// address, whose calls would go on ringing here.
  ///
  /// Never at the same address. The two share one contact (one connection, one
  /// `+sip.instance`), so the new REGISTER takes the old one's place by itself,
  /// and an un-REGISTER could only do harm: liblinphone sends it when it gets
  /// round to it, and one that arrives after the new REGISTER leaves the phone
  /// signed in and unreachable. Nor would it work after a refused password: it
  /// needs one the platform takes. The platform drops a device's contacts itself
  /// when it makes a new password.
  public static func mustLeave(old: String?, new: String) -> Bool {
    guard let old else { return false }
    return old.lowercased() != new.lowercased()
  }

  /// Whether a call may wait for the registration: somebody is signed in, and
  /// the last word on the account wasn't a refusal.
  public static func mayCome(signedIn: Bool, last: EngineRegistrationEvent?) -> Bool {
    signedIn && (last?.state != .failed || canRetry(last?.failure))
  }

  /// The platform's own no to this account, such as 404 for one that has gone:
  /// the same REGISTER gets the same answer. Not the codes that say "not now".
  private static func isRefusal(_ code: Int) -> Bool {
    (400..<500).contains(code) && ![408, 423, 429, 480, 491].contains(code) || (600..<700).contains(code)
  }

  /// A failure worth another try soon: nobody refused the account.
  public static func canRetry(_ failure: VpRegistrationFailure?) -> Bool {
    switch failure {
    case .network, .timeout, .tls, .unknown: return true
    case .badCredentials, .forbidden, nil: return false
    }
  }
}
