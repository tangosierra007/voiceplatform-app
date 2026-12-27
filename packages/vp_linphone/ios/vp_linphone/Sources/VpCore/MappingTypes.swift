import Foundation

// Mirrors of the liblinphone enums the engine reads, so every decision on them
// is testable without liblinphone. Same names (lower camel case) and the same
// raw values as LinphoneWrapper.swift; MappingTypesTests checks both against
// that file, so an SDK upgrade that moves a value fails a test.
//
// The engine converts with `LpCallState(linphone: state.rawValue)`. A value
// this build doesn't know becomes `.unknown`. An absent one is `.unknown` too:
// nothing here is optional, so `.none` always means liblinphone's own None.

public protocol LpMirror: RawRepresentable, CaseIterable, Equatable, Sendable where RawValue == Int {
  static var unknown: Self { get }
}

extension LpMirror {
  public init(linphone raw: Int?) {
    self = raw.flatMap(Self.init(rawValue:)) ?? .unknown
  }
}

/// `Call.State`.
public enum LpCallState: Int, LpMirror {
  case idle = 0
  case incomingReceived = 1
  case pushIncomingReceived = 2
  case outgoingInit = 3
  case outgoingProgress = 4
  case outgoingRinging = 5
  case outgoingEarlyMedia = 6
  case connected = 7
  case streamsRunning = 8
  case pausing = 9
  case paused = 10
  case resuming = 11
  case referred = 12
  case error = 13
  case end = 14
  case pausedByRemote = 15
  case updatedByRemote = 16
  case incomingEarlyMedia = 17
  case updating = 18
  case released = 19
  case earlyUpdatedByRemote = 20
  case earlyUpdating = 21
  case unknown = -1
}

/// `Call.Dir`.
public enum LpCallDirection: Int, LpMirror {
  case outgoing = 0
  case incoming = 1
  case unknown = -1
}

/// `Call.Status`, the call log's status.
public enum LpCallStatus: Int, LpMirror {
  case success = 0
  case aborted = 1
  case missed = 2
  case declined = 3
  case earlyAborted = 4
  case acceptedElsewhere = 5
  case declinedElsewhere = 6
  case unknown = -1
}

/// `Reason`. liblinphone has its own Unknown, so that is the unknown here.
public enum LpReason: Int, LpMirror {
  case none = 0
  case noResponse = 1
  case forbidden = 2
  case declined = 3
  case notFound = 4
  case notAnswered = 5
  case busy = 6
  case unsupportedContent = 7
  case badEvent = 8
  case ioError = 9
  case doNotDisturb = 10
  case unauthorized = 11
  case notAcceptable = 12
  case noMatch = 13
  case movedPermanently = 14
  case gone = 15
  case temporarilyUnavailable = 16
  case addressIncomplete = 17
  case notImplemented = 18
  case badGateway = 19
  case sessionIntervalTooSmall = 20
  case serverTimeout = 21
  case unknown = 22
  case transferred = 23
  case conditionalRequestFailed = 24
  case sasCheckRequired = 25
}

/// `RegistrationState`.
public enum LpRegistrationState: Int, LpMirror {
  case none = 0
  case progress = 1
  case ok = 2
  case cleared = 3
  case failed = 4
  case refreshing = 5
  case unknown = -1
}

/// `AudioDevice.Kind`. liblinphone has its own Unknown here too.
public enum LpAudioDeviceKind: Int, LpMirror {
  case unknown = 0
  case microphone = 1
  case earpiece = 2
  case speaker = 3
  case bluetooth = 4
  case bluetoothA2DP = 5
  case telephony = 6
  case auxLine = 7
  case genericUsb = 8
  case headset = 9
  case headphones = 10
  case hearingAid = 11
  case hdmi = 12
}

/// `MediaEncryption`.
public enum LpMediaEncryption: Int, LpMirror {
  case none = 0
  case srtp = 1
  case zrtp = 2
  case dtls = 3
  case unknown = -1
}

/// `AVAudioSession.Port`. liblinphone has no kind for CarPlay, and its iOS
/// build never looks at the car, headphones, USB or Bluetooth LE ports, so the
/// engine reads the route from the audio session and converts it to this.
public enum VpAudioPort: Sendable, CaseIterable {
  case builtInReceiver, builtInSpeaker, builtInMic
  case headphones, headsetMic, usbAudio, lineIn, lineOut
  case bluetoothHFP, bluetoothA2DP, bluetoothLE
  case carAudio, airPlay, hdmi
  case unknown
}

/// Same values as the contract's RegistrationState.
public enum VpRegistrationState: String, Sendable {
  case none, progress, ok, cleared, failed
}

/// Same values as the contract's registration failures.
public enum VpRegistrationFailure: String, Sendable {
  case badCredentials, forbidden, network, tls, timeout, unknown
}
