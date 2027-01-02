import Flutter
import Foundation
import UIKit
import VpCore

/// The Flutter side of the engine: the Pigeon host API delegates to
/// `LinphoneEngine`, and engine events go back through `VpLinphoneEventsApi`.
///
/// The app delegate has a part as well, because a push may start the app with no
/// scene and so no Flutter engine and no plugin: it calls `startAtLaunch` and
/// `startAlerts`.
public final class VpLinphonePlugin: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private let messenger: FlutterBinaryMessenger
  private let events: VpLinphoneEventsApi

  private init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    events = VpLinphoneEventsApi(binaryMessenger: messenger)
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = VpLinphonePlugin(messenger: registrar.messenger())
    MainActor.assumeIsolated {
      startAtLaunch()
      LinphoneEngine.shared.addListener(plugin)
      PushChannel.shared.attach(plugin.messenger, for: plugin)
      MicrophoneChannel.shared.attach(plugin.messenger, for: plugin)
      AlertReceiver.shared.plugin = plugin
    }
    VpLinphoneHostApiSetup.setUp(binaryMessenger: plugin.messenger, api: plugin)
    registrar.addSceneDelegate(plugin)
    registrar.publish(plugin)
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    VpLinphoneHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
    MainActor.assumeIsolated {
      LinphoneEngine.shared.removeListener(self)
      PushChannel.shared.detach(self)
      MicrophoneChannel.shared.detach(self)
    }
  }

  // MARK: The app's launch, sign-out and activities

  /// Sets up CallKit and PushKit. Call it in
  /// `application(_:didFinishLaunchingWithOptions:)`, before that returns, on
  /// every launch: a push that finds nobody listening is one iOS counts against
  /// us. Safe to call again.
  @MainActor public static func startAtLaunch() {
    let engine = LinphoneEngine.shared
    if engine.reporting != nil { return }
    let system = VpCallSystem.shared
    // Before `start`, which may bring a waiting push or the token at once.
    system.token.receiver = PushChannel.shared
    engine.reporting = system.start(control: engine, isSignedIn: { engine.hasStoredAccount })
    system.intents?.receiver = SystemCallReceiver.shared
    // iOS takes its handler only before the launch is over.
    engine.startBackgroundRefresh()
  }

  /// Ordinary notifications. Call it in the same method, after `super` and
  /// before returning (`AlertNotifications.start` says why).
  @MainActor public static func startAlerts() {
    let alerts = AlertNotifications.shared
    alerts.token.receiver = PushChannel.shared
    alerts.start(receiver: AlertReceiver.shared)
  }

  /// Every sign-out, once the engine has forgotten the account: no count on the
  /// icon, no old notices. The phone goes on asking for VoIP pushes (IOS-23).
  @MainActor static func signedOut() {
    PushKitReceiver.shared?.signedOut()
    AlertReceiver.shared.opening.clear()
    AlertNotifications.shared.signedOut()
    PushChannel.shared.heldAnswers.clear()
  }

  /// The app is about to open the phone's dialler for `number`. For an emergency
  /// number, a call of ours still waiting to go out is dropped. Returns at once
  /// and can't fail: open the dialler whatever happens here.
  @MainActor public static func willOpenDialler(for number: String) {
    EngineDialler.clearTheWay(for: number, scheduler: EngineScheduler()) {
      VpCallSystem.shared.intents?.cancelWaiting()
      LinphoneEngine.shared.cancelWaitingCall()
    }
  }

  /// A call the phone asks for, for example from a contact's card. False when the activity is
  /// something else, so Flutter offers it to the others (sign-in links).
  public func scene(_ scene: UIScene, continue userActivity: NSUserActivity) -> Bool {
    MainActor.assumeIsolated { VpCallSystem.shared.intents?.handle(userActivity) ?? false }
  }

  /// The same when the call started the app.
  public func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    MainActor.assumeIsolated {
      connectionOptions?.userActivities.contains { VpCallSystem.shared.intents?.handle($0) ?? false } ?? false
    }
  }
}

// MARK: - Events to Dart

extension VpLinphonePlugin: EngineListener {
  /// Each event is a task on the main actor, and those start in order. No Dart
  /// listener (Flutter gone, or not up yet) is not an error.
  @MainActor private func send(_ event: @escaping @MainActor (VpLinphoneEventsApi) async throws -> Void) {
    let api = events
    Task { @MainActor in try? await event(api) }
  }

  @MainActor func onRegistration(_ event: EngineRegistrationEvent) {
    let msg = event.message
    send { try await $0.onRegistration(event: msg) }
  }

  @MainActor func onCall(_ call: EngineCallSnapshot) {
    let msg = call.message
    send { try await $0.onCall(call: msg) }
  }

  @MainActor func onAudio(_ audio: EngineAudioState) {
    let msg = AudioMsg(route: audio.route.message, available: audio.available.map(\.message))
    send { try await $0.onAudio(audio: msg) }
  }

  @MainActor func onInputLevel(_ dbm0: Double) {
    send { try await $0.onInputLevel(dbm0: dbm0) }
  }

  @MainActor func onCallQuality(_ q: EngineCallQuality) {
    let msg = QualityMsg(
      callId: q.callId, quality: q.quality, jitterMs: q.jitterMs, localLossPercent: q.localLossPercent,
      remoteLossPercent: q.remoteLossPercent, roundTripMs: q.roundTripMs)
    send { try await $0.onCallQuality(quality: msg) }
  }

  @MainActor func onNotice(_ notice: EngineNotice) {
    let msg = notice.message
    send { try await $0.onPush(push: msg) }
  }

  @MainActor func onUiRequest(_ request: EngineUiRequest) {
    let msg = request.message
    send {
      try await $0.onUiRequest(request: msg)
      // Only now: until Dart has it, takeUiRequest() must still find it.
      LinphoneEngine.shared.inbox.delivered(request)
    }
  }

  @MainActor func onMicrophoneNeeded() { MicrophoneChannel.shared.needed() }
  @MainActor func onCommandFailed(callId: String, _ command: EngineCommand, reason: String?) {
    MicrophoneChannel.shared.failed(command, callId: callId, reason: reason)
  }

  /// A tapped notice. Not a call, so not one of the engine's requests.
  @MainActor func open(_ destination: AlertDestination) {
    let msg = destination.message
    send {
      try await $0.onUiRequest(request: msg)
      AlertReceiver.shared.opening.delivered(destination)
    }
  }
}

// MARK: - Commands from Dart

/// Flutter calls these on the main thread. Pigeon's protocol doesn't say so,
/// hence `onEngine`.
extension VpLinphonePlugin: VpLinphoneHostApi {
  private func onEngine<T: Sendable>(_ body: @MainActor (LinphoneEngine) throws -> T) throws -> T {
    try MainActor.assumeIsolated {
      do {
        return try body(LinphoneEngine.shared)
      } catch let error as VpEngineError {
        throw VpFlutterError(code: error.code, message: error.message, details: nil)
      }
    }
  }

  func start() async throws {
    try await MainActor.run { try onEngine { try $0.start() } }
  }

  func stop() async throws {
    await MainActor.run { LinphoneEngine.shared.stop() }
  }

  func register(
    authUsername: String, password: String, domain: String, outboundProxy: String, displayName: String,
    expiresSeconds: Int64, instanceId: String, pushProvider: String?, pushPrid: String?, pushParam: String?
  ) throws {
    // Kept as served, for push: a token may come later, or push after a 555.
    let record = EngineAccountRecord(
      authUsername: authUsername, password: password, domain: domain, outboundProxy: outboundProxy,
      displayName: displayName, expiresSeconds: AccountPlan.expires(expiresSeconds, withPush: true),
      instanceId: instanceId,
      pushProvider: pushProvider, pushPrid: pushPrid, pushParam: pushParam)
    try onEngine {
      // Even if the register fails: somebody is signed in, and needs a token.
      PushKitReceiver.shared?.signedIn()
      try $0.register(record)
    }
  }

  func unregister() async throws {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      Task { @MainActor in
        LinphoneEngine.shared.unregister { done.resume() }
        Self.signedOut()
      }
    }
  }

  func updatePush(provider: String, prid: String, param: String) throws {
    try onEngine { try $0.updatePush(provider: provider, prid: prid, param: param) }
  }

  func call(number: String, callerId: String?) throws -> String {
    try onEngine { try $0.call(number: number, callerId: callerId) }
  }

  /// Answered here and not through CallKit first: CallKit is asked to answer as
  /// soon as the call connects, and gives the engine the sound then.
  func answer(callId: String) throws { try onEngine { try $0.answerFromApp(callId: callId) } }
  func decline(callId: String) throws { try onEngine { try $0.decline(callId: callId) } }
  func toVoicemail(callId: String, voicemailUser: String) throws {
    try onEngine { try $0.toVoicemail(callId: callId, voicemailUser: voicemailUser) }
  }
  func hangup(callId: String) throws { try onEngine { try $0.hangUp(callId: callId) } }
  func hold(callId: String) throws { try onEngine { try $0.hold(callId: callId) } }
  func resume(callId: String) throws { try onEngine { try $0.resume(callId: callId) } }
  func setMuted(muted: Bool) throws { try onEngine { try $0.setMutedFromApp(muted) } }
  func sendDtmf(callId: String, digits: String) throws {
    try onEngine { try $0.sendDtmf(callId: callId, digits: digits) }
  }
  func transferBlind(callId: String, target: String) throws {
    try onEngine { try $0.transferBlind(callId: callId, target: target) }
  }
  func transferAttended(callId: String, consultCallId: String) throws {
    try onEngine { try $0.transferAttended(callId: callId, consultCallId: consultCallId) }
  }
  func merge(callIdA: String, callIdB: String) throws {
    try onEngine { try $0.merge(callIdA: callIdA, callIdB: callIdB) }
  }
  func setAudioRoute(route: AudioRouteMsg) throws { try onEngine { try $0.setAudioRoute(route.route) } }

  /// Plain text: Dart scrubs it again and gzips it. A log can be megabytes, so
  /// not on the main thread. A phone that can't ring says so on the last line,
  /// also when it has logged no call: Dart cuts a long log at the start.
  func exportLastCallLog() async throws -> FlutterStandardTypedData {
    let (log, note) = await MainActor.run {
      (LinphoneEngine.shared.callLog, PushKitReceiver.shared?.supportNote())
    }
    let read = try? await Task.detached { try log.exportText() }.value
    guard var text = read else {
      throw VpFlutterError(code: "invalid_state", message: "Call log not readable", details: nil)
    }
    if let note { text.append(contentsOf: "\(note)\n".utf8) }
    return FlutterStandardTypedData(bytes: text)
  }

  func syncState() throws { try onEngine { $0.syncState() } }
  func takePendingPushes() throws -> [PushMsg] { try onEngine { $0.inbox.takeNotices().map(\.message) } }

  /// A call comes before a tapped notice. That one follows as an event, after
  /// this answer: Dart asks only once, and opens its tab after the call.
  func takeUiRequest() throws -> UiRequestMsg? {
    try onEngine {
      let opening = AlertReceiver.shared.opening
      guard let call = $0.inbox.takeUiRequest() else { return opening.take()?.message }
      if let tapped = opening.wanted { open(tapped) }
      return call.message
    }
  }

  /// True once PushKit's new token is in the SIP contact and not yet at the API.
  func pushTokenUnsent() throws -> Bool { try onEngine { $0.pushTokenUnsent } }
  func markPushTokenSent() throws { try onEngine { $0.markPushTokenSent() } }

  /// Android registers with the account it kept, for up to 7 days (Q356-1). An
  /// iPhone keeps one for push wakes only and fetches a new one at each start,
  /// so to the app there is none.
  func keptAccountIssuedAt() throws -> Int64? { nil }
  func registerKept(pushProvider: String?, pushPrid: String?, pushParam: String?) throws -> Bool { false }
  func forgetKeptAccount() throws {
    guard try onEngine({ $0.forgetStoredAccount() }) else {
      throw VpFlutterError(code: "keychain", message: "The stored account could not be removed", details: nil)
    }
  }

  /// Protected data goes away when the phone is locked: a permission prompt
  /// would wait behind the lock screen. Without a passcode it never does.
  func isKeyguardLocked() throws -> Bool { try onEngine { _ in !UIApplication.shared.isProtectedDataAvailable } }

  // Android only. iOS has no battery exemption to ask for, and CallKit always
  // has the lock screen, so the app shows neither card. Nor does it go behind
  // another app after a call.

  func batteryStatus() throws -> BatteryMsg {
    BatteryMsg(ignoringOptimizations: true, lateWakesLastWeek: 0, manufacturer: "Apple")
  }
  func openBatteryOptimizationSettings() throws {}
  func canUseFullScreenIntent() throws -> Bool { true }
  func openFullScreenIntentSettings() throws {}

  /// iOS itself goes back to the lock screen after a call answered there, and
  /// has no way for an app to put itself behind another.
  func moveToBackAfterCall() throws -> Bool { false }
}

// MARK: - CallKit

/// The coordinator has these already.
extension CallCoordinator: EngineCallKitHooks {}
extension LinphoneEngine: VpCallMerging {}

/// `voiceplatform/microphone`: a call answered on the system's screen was lost,
/// because the microphone is off for this app (IOS-15). iPhone only, so not in
/// the Pigeon API, which Android shares.
///
/// - Dart asks `takeMicrophoneRequest`, no arguments, at start and each time the
///   app comes to the front: true once, and only while the microphone is off.
/// - Swift calls `onMicrophoneNeeded`, no arguments, when it happens with
///   Flutter running. Dart then asks as above.
///
/// It also carries what else only the iPhone's engine has:
///
/// - Dart calls `refuseNewCalls` with a bool: the app must be updated, and only
///   the calls that are up may finish. `register` turns it off again.
/// - Dart calls `whenSent` with the id `call` gave it: the answer comes once the
///   INVITE is out, or as an error with `call`'s codes when CallKit refused.
/// - Dart asks `hasOtherCall`, no arguments: true with a call on the phone that
///   isn't ours.
/// - Swift calls `onCommandFailed` with `callId` and `command` (hold, resume,
///   transfer or merge): one that had begun has failed. With `reason`
///   (`EngineMergeRule`) it is a merge that was refused: on iOS's own screen, or
///   after it had waited.
@MainActor final class MicrophoneChannel {
  static let shared = MicrophoneChannel()
  private let channel = NewestOwner<FlutterMethodChannel>()

  func attach(_ messenger: FlutterBinaryMessenger, for owner: AnyObject) {
    let channel = FlutterMethodChannel(name: "voiceplatform/microphone", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      if call.method == "refuseNewCalls", let on = call.arguments as? Bool {
        MainActor.assumeIsolated { LinphoneEngine.shared.refuseNewCalls(on) }
        return result(nil)
      }
      if call.method == "whenSent", let id = call.arguments as? String {
        return MainActor.assumeIsolated {
          LinphoneEngine.shared.whenSent(callId: id) { error in
            let answer = error.map { FlutterError(code: $0.code, message: $0.message, details: nil) }
            // After the event that says the call has ended (`send`).
            Task { @MainActor in result(answer) }
          }
        }
      }
      if call.method == "hasOtherCall" {
        return result(MainActor.assumeIsolated { VpCallSystem.shared.hasOtherCall })
      }
      guard call.method == "takeMicrophoneRequest" else { return result(FlutterMethodNotImplemented) }
      result(MainActor.assumeIsolated { LinphoneEngine.shared.takeMicrophoneRequest() })
    }
    self.channel.attach(channel, for: owner)
  }

  func detach(_ owner: AnyObject) { channel.detach(owner)?.setMethodCallHandler(nil) }

  func needed() { channel.current?.invokeMethod("onMicrophoneNeeded", arguments: nil) }
  func failed(_ command: EngineCommand, callId: String, reason: String?) {
    var arguments = ["callId": callId, "command": command.rawValue]
    arguments["reason"] = reason
    channel.current?.invokeMethod("onCommandFailed", arguments: arguments)
  }
}

// MARK: - VpCore to Pigeon

extension VpEngineError {
  fileprivate var message: String {
    switch self {
    case .emergencyUseDialler: return "Emergency numbers use the phone dialler"
    case .notRegistered: return "Not registered"
    case .microphoneDenied: return "Microphone permission not granted"
    case .noSuchCall(let id): return "No call \(id)"
    case .invalidState(let why): return why
    }
  }
}

extension EngineRegistrationEvent {
  fileprivate var message: RegistrationMsg {
    let state: RegStateMsg
    switch self.state {
    case .none: state = .none
    case .progress: state = .progress
    case .ok: state = .ok
    case .cleared: state = .cleared
    case .failed: state = .failed
    }
    return RegistrationMsg(state: state, failure: failure?.message, sipCode: sipCode.map(Int64.init))
  }
}

extension VpRegistrationFailure {
  fileprivate var message: RegFailureMsg {
    switch self {
    case .badCredentials: return .badCredentials
    case .forbidden: return .forbidden
    case .network: return .network
    case .tls: return .tls
    case .timeout: return .timeout
    case .unknown: return .unknown
    }
  }
}

extension EngineCallSnapshot {
  fileprivate var message: CallMsg {
    CallMsg(
      id: id, incoming: incoming, state: state.message, remoteNumber: number, remoteName: name,
      startedAtMs: Self.millis(startedAt), connectedAtMs: connectedAt.map(Self.millis), muted: muted,
      encrypted: encrypted, hdAudio: hdAudio, endReason: endReason?.message, headerCalled: called,
      headerAlsoRinging: alsoRinging, headerRepeat: repeatCount, headerLastAnswered: lastAnswered,
      headerCallerApplied: callerApplied, merged: merged)
  }

  private static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
}

extension VpCallState {
  fileprivate var message: CallStateMsg {
    switch self {
    case .dialling: return .dialling
    case .ringing: return .ringing
    case .incoming: return .incoming
    case .connected: return .connected
    case .heldByMe: return .heldByMe
    case .heldByRemote: return .heldByRemote
    case .transferring: return .transferring
    case .ended: return .ended
    }
  }
}

extension VpEndReason {
  fileprivate var message: EndReasonMsg {
    switch self {
    case .local: return .local
    case .remote: return .remote
    case .declined: return .declined
    case .busy: return .busy
    case .noAnswer: return .noAnswer
    case .answeredElsewhere: return .answeredElsewhere
    case .toVoicemail: return .toVoicemail
    case .networkLost: return .networkLost
    case .failed: return .failed
    }
  }
}

extension VpAudioRoute {
  fileprivate var message: AudioRouteMsg {
    switch self {
    case .earpiece: return .earpiece
    case .speaker: return .speaker
    case .bluetooth: return .bluetooth
    case .wiredHeadset: return .wiredHeadset
    case .car: return .car
    }
  }
}

extension AudioRouteMsg {
  fileprivate var route: VpAudioRoute {
    switch self {
    case .earpiece: return .earpiece
    case .speaker: return .speaker
    case .bluetooth: return .bluetooth
    case .wiredHeadset: return .wiredHeadset
    case .car: return .car
    }
  }
}

extension EngineNotice {
  fileprivate var message: PushMsg {
    let type: PushTypeMsg
    switch self.type {
    case .voicemail: type = .voicemail
    case .message: type = .message
    case .signedOut: type = .signedOut
    case .config: type = .config
    }
    return PushMsg(type: type, pushId: pushId, sentAt: sentAt)
  }
}

extension EngineUiRequest {
  fileprivate var message: UiRequestMsg { UiRequestMsg(kind: .showCall, callId: callId) }
}

extension AlertDestination {
  /// No call, so no call id.
  fileprivate var message: UiRequestMsg {
    switch self {
    case .voicemail: return UiRequestMsg(kind: .showVoicemail, callId: "")
    case .messages: return UiRequestMsg(kind: .showMessages, callId: "")
    }
  }
}
