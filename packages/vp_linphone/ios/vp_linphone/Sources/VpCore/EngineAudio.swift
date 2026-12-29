import Foundation

public struct EngineAudioState: Equatable, Sendable {
  public let route: VpAudioRoute
  public let available: [VpAudioRoute]
  public init(route: VpAudioRoute, available: [VpAudioRoute]) {
    self.route = route
    self.available = available
  }
}

/// The phone's audio session, as a call sets it up. The app shares one session
/// with its player and recorder.
@MainActor public protocol EngineAudioSession: AnyObject {
  /// Play and record, for a voice chat, Bluetooth allowed.
  func useCallCategory() throws
  func setPreferredSampleRate(_ rate: Double) throws
  /// No microphone of our choosing: iOS picks the one that goes with the output.
  func clearPreferredInput() throws
}

/// Audio routes from the audio session's ports. liblinphone doesn't say which of
/// its devices is a car or USB, and has none for headphones without a microphone,
/// so the session is the truth and liblinphone follows it.
public enum EngineAudio {
  /// What liblinphone's own set-up asks for.
  public static let callSampleRate = 48_000.0

  /// Takes back what a greeting's recording (16 kHz, perhaps a microphone) or
  /// playback (its own category and mode) left on the session. liblinphone does
  /// part of it, and skips it when only the mode and category look right.
  ///
  /// Not while CallKit has the session active: a call is using it. The number of
  /// input channels stays as it is: a recording asks for one, as a call does, and
  /// iOS has no way to ask for none.
  ///
  /// Returns the steps iOS refused, for the log. A refusal never stops the
  /// others, or the call.
  @MainActor public static func prepareForCall(_ session: any EngineAudioSession, active: Bool) -> [String] {
    if active { return [] }
    let steps: [(String, () throws -> Void)] = [
      ("category", { try session.useCallCategory() }),
      ("sample rate", { try session.setPreferredSampleRate(callSampleRate) }),
      ("input", { try session.clearPreferredInput() }),
    ]
    return steps.compactMap { name, step in (try? step()) == nil ? name : nil }
  }

  /// `outputs` is the current route's, `inputs` the session's available ones.
  /// `active`: CallKit has given us the session. Until then iOS reports the
  /// speaker, which is not where the call will be heard.
  public static func state(
    outputs: [VpAudioPort], inputs: [VpAudioPort], hasReceiver: Bool, active: Bool
  ) -> EngineAudioState {
    let all = outputs + inputs
    let found = Set(all.compactMap(Mapping.audioRoute(port:)))
    var available: Set<VpAudioRoute> = [.speaker]
    for route in [VpAudioRoute.bluetooth, .wiredHeadset, .car] where found.contains(route) {
      available.insert(route)
    }
    // With something in the socket iOS never uses the receiver.
    if hasReceiver && !available.contains(.wiredHeadset) { available.insert(.earpiece) }

    let quiet: VpAudioRoute = available.contains(.earpiece) ? .earpiece : .speaker
    var current = outputs.lazy.compactMap(Mapping.audioRoute(port:)).first ?? quiet
    if current == .speaker && !active { current = available.contains(.wiredHeadset) ? .wiredHeadset : quiet }
    if !available.contains(current) { current = quiet }
    return EngineAudioState(route: current, available: VpAudioRoute.allCases.filter(available.contains))
  }

  /// Which of `inputs` to prefer for a route, best first; the output follows
  /// the input. Nil when no port does it: headphones without a microphone play
  /// by themselves once the speaker override is off.
  public static func input(for route: VpAudioRoute, among inputs: [VpAudioPort]) -> Int? {
    let wanted: [VpAudioPort]
    switch route {
    case .earpiece, .speaker: wanted = [.builtInMic]
    case .bluetooth: wanted = [.bluetoothHFP, .bluetoothLE]
    case .wiredHeadset: wanted = [.headsetMic, .usbAudio]
    case .car: wanted = [.carAudio]
    }
    return wanted.lazy.compactMap { inputs.firstIndex(of: $0) }.first
  }

  /// One of liblinphone's audio devices.
  public struct Device: Equatable, Sendable {
    public let name: String
    public let kind: LpAudioDeviceKind
    /// Its "default" one, which leaves the route to iOS. Its kind is whatever
    /// iOS uses at the moment.
    public let followsSystem: Bool
    public init(name: String, kind: LpAudioDeviceKind, followsSystem: Bool) {
      self.name = name
      self.kind = kind
      self.followsSystem = followsSystem
    }
  }

  /// Which of liblinphone's devices is the route, as an index. It has one for
  /// each of the session's inputs, named after the port in square brackets, and
  /// one for the speaker (au_detect in msiounit.mm). A car, USB and Bluetooth LE
  /// have no kind there, so the name decides.
  ///
  /// It must always get one: it sets the route again from its own device at
  /// every stream start, so with the old one a hold and resume would move the
  /// sound back. When none matches, the default one.
  public static func device(
    for route: VpAudioRoute, inputs: [(port: VpAudioPort, name: String)], among devices: [Device]
  ) -> Int? {
    let own = devices.indices.filter { !devices[$0].followsSystem }
    func ofKind(_ kind: LpAudioDeviceKind) -> Int? { own.first { devices[$0].kind == kind } }
    var found: Int?
    if route != .speaker {
      let ports = inputs.map(\.port)
      // Headphones without a microphone go with the built-in one: with something
      // in the socket, iOS plays there and not at the ear.
      let input = input(for: route, among: ports) ?? (route == .wiredHeadset ? ports.firstIndex(of: .builtInMic) : nil)
      if let input { found = own.first { devices[$0].name == "[\(inputs[input].name)]" } }
    }
    // On iOS it lists the built-in microphone and no earpiece.
    let kinds = Mapping.deviceKinds(for: route) + (route == .earpiece ? [.microphone] : [])
    return found ?? kinds.lazy.compactMap(ofKind).first ?? devices.firstIndex(where: \.followsSystem)
  }
}

/// The sound around a merge, for which liblinphone opens its card anew.
public struct EngineSound: Equatable, Sendable {
  /// It comes from the phone's own speaker.
  public var onSpeaker: Bool
  /// What is connected besides the phone's own parts (`device`).
  public var devices: Set<String>
  public init(onSpeaker: Bool, devices: Set<String> = []) {
    self.onSpeaker = onSpeaker
    self.devices = devices
  }

  /// Whether the speaker the person had on is to be put back after the merge. Not
  /// when a headset or a car has connected meanwhile: iOS has moved the sound there,
  /// and a room would hear the call. Nor without the session: nil, before or after.
  public static func putsSpeakerBack(before: EngineSound?, after: EngineSound?) -> Bool {
    guard let before, let after, before.onSpeaker else { return false }
    return after.devices.isSubset(of: before.devices)
  }

  /// One and the same for a headset's microphone and its earphones, whose ports have
  /// names of their own. Bluetooth has one name for both, and there may be several.
  /// Nil for the phone's own. A name can be a person's: never for the log.
  public static func device(port: VpAudioPort, name: String) -> String? {
    if [.builtInMic, .builtInReceiver, .builtInSpeaker].contains(port) { return nil }
    guard let route = Mapping.audioRoute(port: port) else { return "\(port)" }
    return route == .bluetooth ? "bluetooth \(name)" : route.rawValue
  }
}

/// The device of a merge we have left, as a conference forgets its own.
public struct EngineMergeRoute: Sendable {
  private var device: String?
  public init() {}
  public mutating func left(_ device: String?) { self.device = device }
  /// The person has chosen a route since, and that is the one that counts.
  public mutating func chosen() { device = nil }
  /// Once, for the way back in.
  public mutating func back() -> String? {
    defer { device = nil }
    return device
  }
}
