import Foundation

/// Pure mappings from liblinphone's values to the CallEngine contract, with the
/// same results as the Kotlin `Mapping`.
public enum Mapping {

  /// Nil means "no change to the snapshot's state" (early updates).
  public static func callState(_ state: LpCallState) -> VpCallState? {
    switch state {
    case .incomingReceived, .pushIncomingReceived, .incomingEarlyMedia: return .incoming
    case .outgoingInit, .outgoingProgress: return .dialling
    case .outgoingRinging, .outgoingEarlyMedia: return .ringing
    case .connected, .streamsRunning, .updating, .updatedByRemote, .resuming: return .connected
    case .pausing, .paused: return .heldByMe
    case .pausedByRemote: return .heldByRemote
    case .error, .end, .released: return .ended
    // A REFER came in. We never follow one (EngineCalls), and in liblinphone it
    // is an event more than a state: the call goes on as it was.
    case .referred: return nil
    case .idle, .earlyUpdating, .earlyUpdatedByRemote, .unknown: return nil
    }
  }

  /// What this device asked for, so the end reason says so.
  public enum LocalIntent: Sendable, CaseIterable {
    case hangUp
    case decline
    case toVoicemail
    /// Ended by the engine: its media was not SRTP (APP13).
    case insecureMedia
    /// Ended by the engine: the far end sent our call somewhere else.
    case redirected
  }

  public struct EndFacts: Equatable, Sendable {
    public var incoming: Bool
    public var wasConnected: Bool
    public var localIntent: LocalIntent?
    public var finalState: LpCallState
    public var logStatus: LpCallStatus
    public var reason: LpReason
    /// `ErrorInfo.proto`: "SIP", or the Reason header's protocol.
    public var proto: String?
    /// SIP status of the failure or the Reason header's cause.
    public var protocolCode: Int

    public init(
      incoming: Bool,
      wasConnected: Bool,
      localIntent: LocalIntent? = nil,
      finalState: LpCallState,
      logStatus: LpCallStatus = .unknown,
      reason: LpReason = .none,
      proto: String? = nil,
      protocolCode: Int = 0
    ) {
      self.incoming = incoming
      self.wasConnected = wasConnected
      self.localIntent = localIntent
      self.finalState = finalState
      self.logStatus = logStatus
      self.reason = reason
      self.proto = proto
      self.protocolCode = protocolCode
    }
  }

  public static func endReason(_ f: EndFacts) -> VpEndReason {
    switch f.localIntent {
    case .decline: return .declined
    case .toVoicemail: return .toVoicemail
    case .hangUp: return .local
    case .insecureMedia, .redirected: return .failed
    case nil: break
    }
    let code = f.protocolCode
    // 488 Not Acceptable Here: an offer without SRTP refused here, or our
    // SRTP-only offer refused by the far end (APP13). Never "remote".
    if f.reason == .notAcceptable || code == 488 { return .failed }
    // CANCEL with Reason: SIP;cause=200;text="Call completed elsewhere".
    if f.incoming, !f.wasConnected,
      f.logStatus == .acceptedElsewhere || (f.proto?.lowercased() == "sip" && code == 200)
    {
      return .answeredElsewhere
    }
    if f.logStatus == .declinedElsewhere { return .declined }
    if f.reason == .busy || code == 486 || code == 600 { return .busy }
    if f.reason == .declined || code == 603 { return .declined }
    if !f.incoming, !f.wasConnected, f.reason == .notAnswered || code == 480 || code == 408 {
      return .noAnswer
    }
    if f.reason == .ioError || f.reason == .noResponse || code == 503 {
      return f.wasConnected ? .networkLost : .failed
    }
    if f.finalState == .error { return .failed }
    return .remote
  }

  /// Nil while refreshing: still registered, so there is nothing to report.
  public static func registrationState(_ state: LpRegistrationState) -> VpRegistrationState? {
    switch state {
    case .none: return VpRegistrationState.none
    case .progress: return .progress
    case .ok: return .ok
    case .cleared: return .cleared
    case .failed: return .failed
    case .refreshing, .unknown: return nil
    }
  }

  public static func registrationFailure(code: Int, reason: LpReason, phrase: String?) -> VpRegistrationFailure {
    // About push, never about the account, whatever reason liblinphone gives it.
    if code == EnginePushContact.notSupported { return .unknown }
    let p = phrase?.lowercased() ?? ""
    if code == 401 || code == 407 || reason == .unauthorized { return .badCredentials }
    if code == 403 || reason == .forbidden { return .forbidden }
    if p.contains("tls") || p.contains("certificate") || p.contains("handshake") { return .tls }
    if code == 408 || code == 504 || reason == .noResponse || reason == .serverTimeout { return .timeout }
    if code == 503 || reason == .ioError { return .network }
    return .unknown
  }

  /// Opus first, then G.722, PCMA, PCMU (decision 135); telephone-event for RFC 4733.
  public static let preferredCodecs = ["opus", "G722", "PCMA", "PCMU"]

  /// Given the payload types' mime types in liblinphone's order, returns the
  /// new order as indices into `mimeTypes`, each with whether it is enabled:
  /// the preferred codecs, then telephone-event, then everything else disabled.
  public static func codecPlan(_ mimeTypes: [String]) -> [(index: Int, enabled: Bool)] {
    let have = mimeTypes.map { $0.lowercased() }
    let on = (preferredCodecs + ["telephone-event"]).flatMap { want in
      have.indices.filter { have[$0] == want.lowercased() }
    }
    return on.map { ($0, true) } + have.indices.filter { !on.contains($0) }.map { ($0, false) }
  }

  public static func isHd(mimeType: String?) -> Bool {
    ["opus", "g722"].contains(mimeType?.lowercased())
  }

  public static func audioRoute(_ kind: LpAudioDeviceKind) -> VpAudioRoute? {
    switch kind {
    case .earpiece: return .earpiece
    case .speaker: return .speaker
    case .bluetooth, .bluetoothA2DP, .hearingAid: return .bluetooth
    case .headset, .headphones, .genericUsb: return .wiredHeadset
    case .unknown, .microphone, .telephony, .auxLine, .hdmi: return nil
    }
  }

  /// The route from the audio session's port. AirPods are Bluetooth ports and
  /// CarPlay is the car port; a car on plain Bluetooth hands-free is
  /// `.bluetooth`, as iOS can't tell it from a headset.
  public static func audioRoute(port: VpAudioPort) -> VpAudioRoute? {
    switch port {
    case .builtInReceiver: return .earpiece
    case .builtInSpeaker: return .speaker
    case .bluetoothHFP, .bluetoothA2DP, .bluetoothLE: return .bluetooth
    case .headphones, .headsetMic, .usbAudio: return .wiredHeadset
    case .carAudio: return .car
    case .builtInMic, .lineIn, .lineOut, .airPlay, .hdmi, .unknown: return nil
    }
  }

  /// liblinphone device kinds to try for a route, best first.
  public static func deviceKinds(for route: VpAudioRoute) -> [LpAudioDeviceKind] {
    switch route {
    case .earpiece: return [.earpiece]
    case .speaker: return [.speaker]
    case .bluetooth: return [.bluetooth, .hearingAid, .bluetoothA2DP]
    case .wiredHeadset: return [.headset, .headphones, .genericUsb]
    // Only the audio session can route to CarPlay; liblinphone has no kind for it.
    case .car: return []
    }
  }
}
