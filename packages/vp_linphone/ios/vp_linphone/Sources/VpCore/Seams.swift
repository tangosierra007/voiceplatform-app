import Foundation

// The seams between the iOS engine, CallKit, PushKit and the pure helpers.
// Plain types only: no Flutter, liblinphone or CallKit type crosses them, so
// every rule behind them can be tested with fakes on Linux.
// Everything here runs on the main actor's queue, like the Kotlin side's main
// looper; implementations never call back from another thread.

public enum VpCallState: String, Sendable {
  case dialling, ringing, incoming, connected, heldByMe, heldByRemote, transferring, ended
}

public enum VpEndReason: String, Sendable {
  case local, remote, declined, busy, noAnswer, answeredElsewhere, toVoicemail, networkLost, failed
}

public enum VpAudioRoute: String, Sendable, CaseIterable {
  case earpiece, speaker, bluetooth, wiredHeadset, car
}

/// Same codes as the Kotlin side; the Dart engine maps them to CallEngineError.
public enum VpEngineError: Error, Equatable, Sendable {
  case emergencyUseDialler
  case notRegistered
  case microphoneDenied
  case noSuchCall(String)
  case invalidState(String)

  public var code: String {
    switch self {
    case .emergencyUseDialler: return "emergency_use_dialler"
    case .notRegistered: return "not_registered"
    case .microphoneDenied: return "microphone_denied"
    case .noSuchCall: return "no_such_call"
    case .invalidState: return "invalid_state"
    }
  }
}

/// What the system's call screen shows. Never more than AppIncoming shows (APP5).
public struct VpCallerDisplay: Equatable, Sendable {
  public let number: String
  public let name: String?
  /// The line called, for a user with more than one. It is in `name` already,
  /// checked (`EngineCallerLine`), also for a caller with no name or number.
  public let line: String?
  public init(number: String, name: String?, line: String? = nil) {
    self.number = number
    self.name = name
    self.line = line
  }
}

/// The engine as CallKit sees it. `callId` is the engine's own id
/// (CallSnapshot.id); the CallKit side owns the UUID mapping.
@MainActor public protocol VpCallControlling: AnyObject {
  /// Checks the call, reports `outgoingStarted` and gives its id. Nothing is sent
  /// before `startCall`.
  func placeCall(number: String, callerId: String?) throws -> String
  /// CallKit has accepted the call: send its INVITE. Throws when nothing was
  /// sent; the engine has then ended the call itself.
  func startCall(callId: String) throws
  /// CallKit won't have the call: it ends as one that didn't start.
  func startRefused(callId: String)
  /// `done` comes once: nil when the INVITE is out or the user has ended the call,
  /// otherwise why it never went out.
  func whenSent(callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void)
  func answer(callId: String) throws
  func decline(callId: String) throws
  func hangUp(callId: String) throws
  /// iOS has stopped ringing for this call, and nobody has answered: it is over here,
  /// as missed, and nothing is sent. Throws when it is being answered.
  func rangOut(callId: String) throws
  func setHeld(callId: String, held: Bool) throws
  /// On hold, and shown so, until somebody resumes it. Also when its far end won't take
  /// the hold: nobody hears anybody then.
  func keepOnHold(callId: String) throws
  func setMuted(_ muted: Bool)
  func sendDtmf(callId: String, digits: String) throws

  /// CallKit owns the audio session: the engine opens audio only between
  /// these two.
  func audioSessionActivated()
  func audioSessionDeactivated()

  /// A VoIP push arrived: bring the Core up and refresh the registration so
  /// the held INVITE is delivered. Safe when it is already up.
  func wakeForPush(pushId: String?)

  /// A call that isn't over, one whose INVITE isn't out yet included.
  var hasLiveCall: Bool { get }
}

/// CallKit as the engine sees it.
@MainActor public protocol VpCallReporting: AnyObject {
  /// An INVITE arrived. Joins the call a VoIP push already reported, or
  /// reports a new one when there was no push (app in the foreground).
  func incomingInvite(callId: String, caller: VpCallerDisplay)
  /// `pushId`: which push was sent for this INVITE, when it says (X-VP-Push-Id).
  func incomingInvite(callId: String, caller: VpCallerDisplay, pushId: String?)
  /// The phone has registered, so an INVITE held for a push comes now.
  func registered()
  /// The user wants this call. CallKit is asked, and the answer comes as
  /// `startCall` or `startRefused`.
  func outgoingStarted(callId: String, number: String)
  func outgoingConnecting(callId: String)
  func connected(callId: String)
  func updated(callId: String, caller: VpCallerDisplay)
  func held(callId: String, held: Bool)
  /// Somebody resumes this call. Said before anything comes of it.
  func resuming(callId: String)
  func ended(callId: String, reason: VpEndReason)
  /// A merge that was said to be under way, or that CallKit asked for, came to
  /// nothing: the two calls are as they were.
  func mergeFailed(callIdA: String, callIdB: String)
  /// A held call was merged, and its far end refused to come back for it.
  func stayedOnHold(callId: String)
  /// A call the user can see or has answered, one still waiting for its INVITE
  /// included.
  var hasCalls: Bool { get }
}

extension VpCallReporting {
  public func incomingInvite(callId: String, caller: VpCallerDisplay, pushId: String?) {
    incomingInvite(callId: callId, caller: caller)
  }
  public func registered() {}
}

/// Time, faked in tests.
@MainActor public protocol VpScheduling: AnyObject {
  /// Runs `work` once after `seconds`; the returned closure cancels it.
  func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void
}
