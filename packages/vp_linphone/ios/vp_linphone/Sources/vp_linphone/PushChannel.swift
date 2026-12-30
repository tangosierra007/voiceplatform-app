import Flutter
import Foundation
import UIKit
import VpCore

/// `voiceplatform/push`: PushKit's token for calls, the ordinary APNs token,
/// what Dart asks about ordinary notifications (NOTIFICATIONS.md, section 8),
/// and how many lines the user has. The other end is push_tokens.dart. A token is never logged.
@MainActor final class PushChannel: PushCallTokenReceiving, AlertTokenReceiving {
  static let shared = PushChannel()

  private let channel = NewestOwner<FlutterMethodChannel>()
  let heldAnswers = HeldAnswerBox()
  private var alerts: AlertNotifications { .shared }

  func attach(_ messenger: FlutterBinaryMessenger, for owner: AnyObject) {
    let channel = FlutterMethodChannel(name: "voiceplatform/push", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      MainActor.assumeIsolated { PushChannel.shared.handle(call, result) }
    }
    self.channel.attach(channel, for: owner)
    heldAnswers.send = { [weak self] news, took in
      guard let channel = self?.channel.current else { return took(false) }
      channel.invokeMethod("onHeldAnswer", arguments: news.channelMap) { answer in
        // Nobody listening there yet is an answer too.
        let isTaken = !(answer is FlutterError) && (answer as? NSObject) != FlutterMethodNotImplemented
        MainActor.assumeIsolated { took(isTaken) }
      }
    }
  }

  func detach(_ owner: AnyObject) { channel.detach(owner)?.setMethodCallHandler(nil) }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    if call.method == "voipToken" {
      PushKitReceiver.shared?.tokenAsked()
      return result(voipMessage(VpCallSystem.shared.token.current))
    }
    if call.method == "hasPushedCall" { return result(VpCallSystem.shared.coordinator?.hasCalls ?? false) }
    if call.method == "takeHeldAnswers" { return result(heldAnswers.take().map(\.channelMap)) }
    if call.method == "endHeldAnswer" {
      (call.arguments as? String).map { VpCallSystem.shared.coordinator?.endHeldAnswer($0) }
      return result(nil)
    }
    if call.method == "registerStored" {
      let deviceId = (call.arguments as? [String: Any])?["deviceId"] as? String
      return result(deviceId.map { LinphoneEngine.shared.useStored(deviceId: $0) } ?? false)
    }
    if call.method == "inBackground" { return result(AppFront.isAway(AppPlace(UIApplication.shared.applicationState))) }
    let command: AlertCommand?
    do {
      command = try AlertCommand.parse(call.method, call.arguments)
    } catch {
      return result(FlutterError(code: "bad_arguments", message: call.method, details: nil))
    }
    switch command {
    case nil: result(FlutterMethodNotImplemented)
    case .token: result(alerts.token.current?.channelMap)
    case .status: Task { result(await alerts.status().rawValue) }
    case .step(let moment, let callUp): Task { result(await alerts.step(at: moment, callUp: callUp).rawValue) }
    case .ask: Task { result(await alerts.ask()) }
    case .openSettings:
      alerts.openSettings()
      result(nil)
    case .badge(let recents, let messages, let showsMessages):
      alerts.setBadge(recents: recents, messages: messages, showsMessages: showsMessages)
      result(nil)
    case .userLines(let count):
      LinphoneEngine.shared.userHasLines(count)
      result(nil)
    case .logLine(let line, let signingIn):
      let log = LinphoneEngine.shared.callLog
      if signingIn { log.appendSigningIn(line) } else { log.append(line) }
      result(nil)
    }
  }

  /// To the engine at once, and to Dart: with no token when iOS has withdrawn
  /// it. The SIP contact keeps the dead one until the next: it does no harm
  /// there, and an open app is still reached over its connection.
  func voipTokenChanged(_ token: String?) {
    if let token { LinphoneEngine.shared.voipTokenChanged(token) }
    channel.current?.invokeMethod("onVoipToken", arguments: voipMessage(token))
  }

  /// To Dart only: it is for the API, never for the SIP contact.
  func alertTokenChanged(_ token: AlertToken) {
    channel.current?.invokeMethod("onAlertToken", arguments: token.channelMap)
  }

  /// To Dart, so that a recording gives up the microphone before anyone can answer.
  func callComing() { channel.current?.invokeMethod("onCallComing", arguments: nil) }

  /// No `environment` when the build's profile can't be read: the platform then
  /// tries both of Apple's servers.
  private func voipMessage(_ token: String?) -> [String: String]? {
    guard let token else { return nil }
    var map = ["token": token]
    map["environment"] = AlertNotifications.environment?.rawValue
    return map
  }
}

/// Takes the ordinary notifications for the whole life of the app. iOS can
/// start it in the background for one, perhaps with no scene, no Flutter and so no
/// plugin: a phone signed out remotely must forget its account even then.
@MainActor final class AlertReceiver: AlertReceiving {
  static let shared = AlertReceiver()

  /// Where a tapped notice leads, while no Flutter is there to be told.
  let opening = AlertOpening()
  /// The plugin while there is a Flutter engine.
  weak var plugin: VpLinphonePlugin?

  var signedInInstance: String? { LinphoneEngine.shared.signedInInstance }

  /// The rest of a sign-out only when there was one: not for a repeat, and not
  /// for a late notice while somebody is just signing in.
  func alertArrived(_ notice: AlertNotice) {
    let ours = AlertRules.signsOut(notice, signedInInstance: signedInInstance)
    if LinphoneEngine.shared.deliver(EngineNotice(notice), signsOut: ours) { VpLinphonePlugin.signedOut() }
  }

  func alertOpened(_ destination: AlertDestination) {
    opening.keep(destination)
    plugin?.open(destination)
  }
}

extension EngineNotice {
  fileprivate init(_ notice: AlertNotice) {
    let type: EngineNoticeType
    switch notice.type {
    case .voicemail: type = .voicemail
    case .message: type = .message
    case .signedOut: type = .signedOut
    case .config: type = .config
    }
    self.init(type: type, pushId: notice.pushId, sentAt: notice.sentAt)
  }
}

extension AppPlace {
  fileprivate init(_ state: UIApplication.State) {
    switch state {
    case .active: self = .active
    case .inactive: self = .inactive
    case .background: self = .background
    // Dart asks again, and a return to the front doesn't wait for this.
    @unknown default: self = .background
    }
  }
}
