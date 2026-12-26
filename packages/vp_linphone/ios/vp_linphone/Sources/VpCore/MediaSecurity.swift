import Foundation

/// APP13: every app call's audio is SRTP with SDES keys (RFC 4568), never
/// optional. A call whose media is anything else is ended. The same policy as
/// MediaSecurity.kt; plain types, so it is tested without liblinphone.
public enum MediaSecurity {
  /// The states in which audio can flow, so the call's current encryption must
  /// be SRTP: running media (an answer, a resume, every accepted re-INVITE), a
  /// 183 with SDP, a remote hold, where music may play, and our own hold.
  ///
  /// Paused is our own hold, and liblinphone does send in it: the streams are
  /// send-only, with its default hold music on them (media-session.cpp,
  /// `accepted()` and `forceStreamsDirAccordingToState()`; audio-stream.cpp,
  /// `render()`). They are updated before the state is set, so it is judged in
  /// the callback. With both ends on hold they are inactive, and liblinphone
  /// still reports what was negotiated, so a good call is not ended.
  ///
  /// Not liblinphone's Connected: the streams have not started there and SDES
  /// still reads None, so checking it would end every call. One of these
  /// always follows before any audio.
  public enum CheckedState: String, Sendable, CaseIterable {
    case streamsRunning, outgoingEarlyMedia, pausedByRemote, paused

    /// Nil for a state that isn't checked.
    public init?(_ state: LpCallState) {
      switch state {
      case .streamsRunning: self = .streamsRunning
      case .outgoingEarlyMedia: self = .outgoingEarlyMedia
      case .pausedByRemote: self = .pausedByRemote
      case .paused: self = .paused
      default: return nil
      }
    }

    /// liblinphone sets OutgoingEarlyMedia before it starts the streams, so in
    /// the state callback a good call still reads None. That state is judged
    /// once the callback has returned; the others in the callback.
    var isJudgedAfterStreamsStart: Bool { self == .outgoingEarlyMedia }
  }

  /// `srtp` is liblinphone's SRTP, which is SDES only: DTLS-SRTP is `dtls`.
  /// `unknown` is no answer from liblinphone, or a value this app doesn't know.
  public enum Encryption: String, Sendable, CaseIterable {
    case none, srtp, zrtp, dtls, unknown
  }

  public enum Verdict: String, Sendable {
    case fine
    /// Media was negotiated without SRTP: end the call (end reason `failed`).
    case end
  }

  public static func verdict(state: CheckedState, encryption: Encryption) -> Verdict {
    encryption == .srtp ? .fine : .end
  }

  /// True when a Core is set up as it must be; calls are refused otherwise.
  public static func coreCompliant(encryption: Encryption, mandatory: Bool) -> Bool {
    encryption == .srtp && mandatory
  }

  /// How ending an insecure call went.
  public enum Ending: String, Sendable {
    /// liblinphone accepted ending the call.
    case terminated
    /// It refused, but the call had ended meanwhile: nothing to escalate.
    case alreadyEnded
    /// It refused, so every call on the Core was ended.
    case allTerminated
    /// It refused both.
    case failed
  }

  /// How long after an attempt the call is looked at again. While it is still
  /// up, whatever liblinphone answered, it is ended again.
  public static let retryAfter: TimeInterval = 1

  /// One call's check, from its first state to its end: make one per call and
  /// give it every checked state, also after it has asked for the end.
  @MainActor public final class Enforcer {
    // Weak: the engine's own table of calls keeps the call while it is up.
    private weak var call: (any VpSecuredCall)?
    private let scheduler: any VpScheduling
    /// At most one retry is pending per call, however many states ask for one.
    public private(set) var retryPending = false

    public init(call: any VpSecuredCall, scheduler: any VpScheduling) {
      self.call = call
      self.scheduler = scheduler
    }

    /// The call entered `state`. True when it is being ended now, so `state`
    /// is not to be shown.
    public func entered(_ state: CheckedState) -> Bool {
      guard state.isJudgedAfterStreamsStart else { return judge(state) }
      _ = scheduler.after(0) {
        // The state now: early media still, or a later one. Nothing to judge
        // if the call has ended or is in a state without audio.
        guard let call = self.call, !call.hasEnded, let now = call.checkedState else { return }
        _ = self.judge(now)
      }
      return false
    }

    private func judge(_ state: CheckedState) -> Bool {
      guard let call, verdict(state: state, encryption: call.encryption) == .end else { return false }
      call.markInsecure()
      end(call)
      return true
    }

    private func end(_ call: any VpSecuredCall) {
      let ending = attempt(call)
      if ending != .alreadyEnded && !call.hasEnded {
        // Refused, or accepted with the call still there: until it has ended.
        let first = scheduleRetry()
        if ending == .failed && !first { return }
      }
      call.insecureEnding(ending)
    }

    private func attempt(_ call: any VpSecuredCall) -> Ending {
      if call.terminate() { return .terminated }
      if call.hasEnded { return .alreadyEnded }
      // Better every call down than one left up with plain media.
      call.markAllInsecure()
      return call.terminateAll() ? .allTerminated : .failed
    }

    /// False when one is pending already.
    private func scheduleRetry() -> Bool {
      if retryPending { return false }
      retryPending = true
      _ = scheduler.after(retryAfter) {
        self.retryPending = false
        guard let call = self.call, !call.hasEnded else { return }
        self.end(call)
      }
      return true
    }
  }
}

/// A live call as `MediaSecurity.Enforcer` sees it.
@MainActor public protocol VpSecuredCall: AnyObject {
  /// The call's state now if audio can flow in it, else nil. Read from
  /// liblinphone, not remembered.
  var checkedState: MediaSecurity.CheckedState? { get }

  /// The current params' encryption; `unknown` when there are none.
  var encryption: MediaSecurity.Encryption { get }

  /// liblinphone has it in End, Error or Released, or the engine no longer
  /// tracks it.
  var hasEnded: Bool { get }

  /// Its end reason is `failed` from now on.
  func markInsecure()

  /// The same for every call still up: all of them are about to be ended.
  func markAllInsecure()

  /// Ends this call; false when liblinphone refuses.
  func terminate() -> Bool

  /// Ends every call on the Core; false when liblinphone refuses.
  func terminateAll() -> Bool

  /// For the log. `failed` comes once for each retry, not for each refusal.
  func insecureEnding(_ ending: MediaSecurity.Ending)
}
