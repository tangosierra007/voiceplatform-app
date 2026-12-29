import AVFAudio
import UIKit
import VpCore
import linphonesw

/// The audio session's routes for the engine. CallKit owns the session: this
/// reads it, and moves the sound only while CallKit has it active. A route asked
/// for before that is applied when it is.
@MainActor final class AudioRoutes {
  /// Something changed: a headset, a car, the system's own route button.
  var onChange: (() -> Void)?
  /// The call log.
  var log: ((String) -> Void)?

  private(set) var isActive = false
  /// iOS has given the sound to something else for now. It doesn't always say when
  /// that is over, but it does open the session again.
  private(set) var isInterrupted = false
  private var asked: VpAudioRoute?
  /// The last move, to say how long iOS took over it.
  private var movedAt: TimeInterval?
  private var observers: [NSObjectProtocol] = []
  private var session: AVAudioSession { AVAudioSession.sharedInstance() }

  init() {
    // iOS posts these on a thread of its own.
    observe(AVAudioSession.routeChangeNotification) { me, info in
      me.routeChanged(
        reason: info?[AVAudioSessionRouteChangeReasonKey] as? UInt,
        from: info?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)
    }
    observe(AVAudioSession.interruptionNotification) { me, info in
      me.isInterrupted = info?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
      let words = EngineAudioWords.interruption(
        type: info?[AVAudioSessionInterruptionTypeKey] as? UInt,
        reason: info?[AVAudioSessionInterruptionReasonKey] as? UInt)
      me.log?("audio session interruption \(words)")
    }
    observe(AVAudioSession.mediaServicesWereResetNotification) { me, _ in
      me.log?("iOS restarted its audio services")
    }
  }

  private func observe(
    _ name: Notification.Name, _ body: @escaping @MainActor (AudioRoutes, [AnyHashable: Any]?) -> Void
  ) {
    observers.append(
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        let info = note.userInfo
        MainActor.assumeIsolated {
          if let self { body(self, info) }
        }
      })
  }

  private func routeChanged(reason: UInt?, from: AVAudioSessionRouteDescription?) {
    let since = EngineAudioWords.sinceMove(movedAt.map { Self.now - $0 })
    log?("audio route changed (\(EngineAudioWords.routeChange(reason))): \(Self.words(from)) -> "
      + "\(Self.words(session.currentRoute))\(since)")
    onChange?()
  }

  var state: EngineAudioState {
    EngineAudio.state(
      outputs: session.currentRoute.outputs.map { Self.port($0.portType) },
      inputs: (session.availableInputs ?? []).map { Self.port($0.portType) },
      // By the model: the idiom says phone for an iPhone app on an iPad (IOS-27),
      // and an iPad has nothing to hold to the ear.
      hasReceiver: !UIDevice.current.model.hasPrefix("iPad"),
      active: isActive)
  }

  /// Before CallKit has the session open iOS reports the speaker, which nobody chose.
  var sound: EngineSound? {
    guard isActive, !isInterrupted else { return nil }
    let route = session.currentRoute
    let ports = route.outputs + route.inputs + (session.availableInputs ?? [])
    return EngineSound(
      onSpeaker: state.route == .speaker,
      devices: Set(ports.compactMap { EngineSound.device(port: Self.port($0.portType), name: $0.portName) }))
  }

  /// Before each call: returns what iOS refused.
  func prepareForCall() -> [String] { EngineAudio.prepareForCall(CallSession(), active: isActive) }

  private final class CallSession: EngineAudioSession {
    private let session = AVAudioSession.sharedInstance()
    /// The same as liblinphone's (configure_audio_session in msiounit.mm).
    func useCallCategory() throws {
      try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .allowBluetoothA2DP])
    }
    func setPreferredSampleRate(_ rate: Double) throws { try session.setPreferredSampleRate(rate) }
    func clearPreferredInput() throws { try session.setPreferredInput(nil) }
  }

  /// CallKit has given us the session. Called before liblinphone hears of it: it
  /// then starts the sound unit on a thread of its own, and a move after that
  /// would stop the sound it has just started.
  func activated(core: Core?) {
    isActive = true
    isInterrupted = false
    log?("audio session: \(Self.words(session.currentRoute)), \(Int(session.sampleRate)) Hz, "
      + "buffer \(EngineAudioWords.milliseconds(session.ioBufferDuration)) ms")
    if let route = asked {
      asked = nil
      try? move(to: route, core: core)
    }
    onChange?()
  }

  func deactivated() {
    isActive = false
    isInterrupted = false
    asked = nil
    movedAt = nil
    onChange?()
  }

  func forgetAsked() { asked = nil }

  func set(_ route: VpAudioRoute, core: Core) throws {
    guard state.available.contains(route) else { throw VpEngineError.invalidState("Audio route not available") }
    if !isActive { asked = route }
    try move(to: route, core: core)
  }

  private func move(to route: VpAudioRoute, core: Core?) throws {
    let start = Self.now
    let from = state.route
    log?("audio route asked: \(route.rawValue), from \(from.rawValue)\(isActive ? "" : ", no session yet")")
    if isActive { movedAt = start }
    do {
      for step in EngineAudioMoves.steps(from: from, to: route, active: isActive) {
        switch step {
        case .speakerOn: try session.overrideOutputAudioPort(.speaker)
        // liblinphone never takes the override off.
        case .speakerOff: try session.overrideOutputAudioPort(.none)
        case .engine: tell(core, route)
        case .input: try preferInput(for: route)
        }
      }
    } catch {
      log?("audio route refused by iOS: \(route.rawValue), error \((error as NSError).code)")
      throw VpEngineError.invalidState("Audio route could not be changed")
    }
    if isActive {
      log?("audio route done: \(Self.words(session.currentRoute)), took \(EngineAudioWords.milliseconds(Self.now - start)) ms")
    }
  }

  /// liblinphone must know: it sets the session again from its own device each
  /// time a stream starts, so a resume would undo a route it doesn't know of. Its
  /// short list leaves out the devices it has no kind for, a car among them.
  private func tell(_ core: Core?, _ route: VpAudioRoute) {
    guard let core else { return }
    let devices = core.extendedAudioDevices
    let inputs = (session.availableInputs ?? []).map { (port: Self.port($0.portType), name: $0.portName) }
    guard let index = EngineAudio.device(for: route, inputs: inputs, among: devices.map(Self.device)) else { return }
    core.outputAudioDevice = devices[index]
    if route != .speaker { core.inputAudioDevice = devices[index] }
  }

  /// liblinphone has set it already, when it has a device for the route.
  private func preferInput(for route: VpAudioRoute) throws {
    let inputs = session.availableInputs ?? []
    let wanted = EngineAudio.input(for: route, among: inputs.map { Self.port($0.portType) }).map { inputs[$0] }
    if session.preferredInput?.uid != wanted?.uid { try session.setPreferredInput(wanted) }
  }

  private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private static func words(_ route: AVAudioSessionRouteDescription?) -> String {
    EngineAudioWords.ports((route?.outputs ?? []).map { port($0.portType) })
  }

  private static func device(_ device: AudioDevice) -> EngineAudio.Device {
    EngineAudio.Device(
      name: device.deviceName, kind: LpAudioDeviceKind(linphone: device.type.rawValue),
      followsSystem: device.followsSystemRoutingPolicy)
  }

  private static func port(_ type: AVAudioSession.Port) -> VpAudioPort {
    switch type {
    case .builtInReceiver: return .builtInReceiver
    case .builtInSpeaker: return .builtInSpeaker
    case .builtInMic: return .builtInMic
    case .headphones: return .headphones
    case .headsetMic: return .headsetMic
    case .usbAudio: return .usbAudio
    case .lineIn: return .lineIn
    case .lineOut: return .lineOut
    case .bluetoothHFP: return .bluetoothHFP
    case .bluetoothA2DP: return .bluetoothA2DP
    case .bluetoothLE: return .bluetoothLE
    case .carAudio: return .carAudio
    case .airPlay: return .airPlay
    case .HDMI: return .hdmi
    default: return .unknown
    }
  }
}
