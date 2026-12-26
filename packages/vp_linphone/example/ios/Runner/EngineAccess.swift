#if DEBUG
import AVFAudio
import Flutter
import Foundation
import VpCore
import linphonesw

@testable import vp_linphone

/// The one place in the tests that looks inside the plugin. If the engine renames
/// something, only this file has to follow. The Dart suites make their calls
/// through the contract and only read here; the native tests start and stop it.
///
/// `@testable` works here because a debug build compiles packages for testing;
/// the whole file is left out of any other build.
@MainActor enum EngineAccess {
  static let channelName = "vp_linphone_example/native"
  private static var channel: FlutterMethodChannel?

  private static var engine: LinphoneEngine { .shared }

  /// As CallKit sees it.
  static var control: any VpCallControlling { engine }
  static var hasCallKit: Bool { engine.reporting != nil }
  static func start() throws { try engine.start() }
  static func stop() { engine.stop() }

  /// The same coordinator as the app's, on `SimulatedCallKit`. The engine keeps it.
  static func useSimulatedCallKit() {
    guard engine.reporting == nil else { return }
    let kit = SimulatedCallKit()
    let coordinator = CallCoordinator(
      kit: kit, scheduler: EngineScheduler(),
      emergencyNumber: { EmergencyNumbers.emergencyNumber(in: $0) },
      isSignedIn: { engine.hasStoredAccount })
    coordinator.control = engine
    kit.coordinator = coordinator
    engine.reporting = coordinator
  }

  /// The running liblinphone Core, or nil. It is private in the engine, which is
  /// right for the app, so it is read by reflection.
  static var core: Core? { Mirror(reflecting: engine).descendant("core") as? Core }

  /// False when the engine has no property of that name any more.
  static var knowsTheCore: Bool { Mirror(reflecting: engine).children.contains { $0.label == "core" } }

  /// The engine's call ids and CallKit's. Private in the coordinator, so read as
  /// the Core is; CallCoordinatorNamesTests has the same names.
  static var callKitIds: [String: UUID] {
    guard let reporting = engine.reporting, let calls = Mirror(reflecting: reporting).descendant("calls") else { return [:] }
    var ids: [String: UUID] = [:]
    for entry in Mirror(reflecting: calls).children {
      let entry = Mirror(reflecting: entry.value)
      if let id = entry.descendant("callId") as? String, let uuid = entry.descendant("uuid") as? UUID { ids[id] = uuid }
    }
    return ids
  }

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      MainActor.assumeIsolated {
        switch call.method {
        case "facts": result(facts())
        case "calls": result(calls())
        case "toneForMicrophone": result(toneForMicrophone())
        case "callKitHolds": result(CallKitActions.onHold())
        case "callKitRequest":
          let asked = call.arguments as? [String: Any]
          CallKitActions.request(asked?["what"] as? String ?? "", asked?["calls"] as? [String] ?? []) { why in
            result(why.map { FlutterError(code: $0, message: nil, details: nil) })
          }
        case "askMicrophone":
          AVAudioApplication.requestRecordPermission { granted in DispatchQueue.main.async { result(granted) } }
        default: result(FlutterMethodNotImplemented)
        }
      }
    }
    self.channel = channel
  }

  /// Never the account itself, only whether there is one.
  private static func facts() -> [String: Any] {
    let simulator: Bool
    #if targetEnvironment(simulator)
    simulator = true
    #else
    simulator = false
    #endif
    return [
      "simulator": simulator,
      "microphone": AVAudioApplication.shared.recordPermission == .granted,
      "accountStored": engine.hasStoredAccount,
      "coreFound": knowsTheCore,
      "home": NSHomeDirectory(),
    ]
  }

  /// In the simulator a 440 Hz tone is sent, not the microphone: a Mac may have
  /// none (the simulator says it has one all the same), and then the engine sends
  /// no RTP at all. Sound to the speaker is decoded as usual but not played, so
  /// real audio hardware is left for a phone. True when it did that.
  private static func toneForMicrophone() -> Bool {
    #if targetEnvironment(simulator)
    guard let core else { return false }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("tone.wav")
    guard (try? toneWav(hertz: 440, seconds: 120).write(to: file)) != nil else { return false }
    core.useFiles = true
    core.playFile = file.path
    return true
    #else
    return false
    #endif
  }

  /// 16 kHz, 16 bit, one channel. Whole hertz, so every second is the same.
  private static func toneWav(hertz: Int, seconds: Int) -> Data {
    let rate = 16_000
    var wav = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
    let bytes = UInt32(2 * rate * seconds)
    wav.append(Data("RIFF".utf8)); put(36 + bytes); wav.append(Data("WAVEfmt ".utf8)); put(UInt32(16))
    put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(2 * rate)); put(UInt16(2)); put(UInt16(16))
    wav.append(Data("data".utf8)); put(bytes)
    let start = wav.count
    for i in 0..<rate { put(Int16(2000 * sin(2 * .pi * Double(hertz * i) / Double(rate)))) }
    let second = wav[start...]
    for _ in 1..<seconds { wav.append(second) }
    return wav
  }

  /// liblinphone's own counters for every live call.
  private static func calls() -> [[String: Any]] {
    (core?.calls ?? []).map { call in
      let stats = call.audioStats
      let codec = call.currentParams?.usedAudioPayloadType
      return [
        "sent": Int(stats?.rtpPacketSent ?? 0),
        "received": Int(stats?.rtpPacketRecv ?? 0),
        "discarded": Int(stats?.rtpDiscarded ?? 0),
        "playVolume": Double(call.playVolume),
        "codec": codec?.mimeType ?? "",
        "clockRate": codec?.clockRate ?? 0,
        "srtp": call.currentParams?.mediaEncryption == .SRTP,
        "suite": stats.map { "\($0.srtpSuite)" } ?? "",
      ]
    }
  }
}
#endif
