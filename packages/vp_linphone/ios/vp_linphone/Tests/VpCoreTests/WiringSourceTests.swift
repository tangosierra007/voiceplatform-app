import XCTest

@testable import VpCore

/// The app target and the plugin can't be compiled on Linux, so what their
/// wiring must keep is checked in the source.
final class WiringSourceTests: XCTestCase {
  private func file(_ path: String) throws -> String {
    var root = URL(fileURLWithPath: #filePath)
    // <root>/packages/vp_linphone/ios/vp_linphone/Tests/VpCoreTests/<this file>
    for _ in 0..<7 { root.deleteLastPathComponent() }
    return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }
  private func plugin(_ name: String) throws -> String {
    try file("packages/vp_linphone/ios/vp_linphone/Sources/vp_linphone/\(name)")
  }

  private func core(_ name: String) throws -> String {
    try file("packages/vp_linphone/ios/vp_linphone/Sources/VpCore/\(name)")
  }

  /// CallKit and PushKit first; ordinary notifications after Flutter's own part.
  func testTheLaunchKeepsItsOrder() throws {
    let s = try file("ios/Runner/AppDelegate.swift")
    let calls = try XCTUnwrap(s.range(of: "VpLinphonePlugin.startAtLaunch()"))
    let flutter = try XCTUnwrap(s.range(of: "super.application(application, didFinishLaunchingWithOptions"))
    let alerts = try XCTUnwrap(s.range(of: "VpLinphonePlugin.startAlerts()"))
    XCTAssertLessThan(calls.lowerBound, flutter.lowerBound)
    XCTAssertLessThan(flutter.lowerBound, alerts.lowerBound)
  }

  /// Flutter stops at the first hook that takes a notification, and the plugin
  /// isn't there when iOS starts the app in the background.
  func testOnlyOneHookTakesNotifications() throws {
    XCTAssertFalse(try plugin("VpLinphonePlugin.swift").contains("didReceiveRemoteNotification"))
    XCTAssertTrue(try plugin("AlertNotifications.swift").contains("didReceiveRemoteNotification"))
  }

  func testEverySignOutClearsNotices() throws {
    let s = try plugin("VpLinphonePlugin.swift")
    XCTAssertTrue(s.contains("LinphoneEngine.shared.unregister { done.resume() }\n        Self.signedOut()"))
    XCTAssertTrue(s.contains("PushKitReceiver.shared?.signedOut()"))
    XCTAssertTrue(s.contains("AlertNotifications.shared.signedOut()"))
    XCTAssertTrue(try plugin("PushChannel.swift").contains("VpLinphonePlugin.signedOut()"))
  }

  /// Nothing goes to the caller, and liblinphone's beep in another call stops.
  func testACallThatRangOutGetsNoAnswer() throws {
    let s = try plugin("LinphoneEngine.swift")
    XCTAssertTrue(s.contains("func rangOut(callId: String) throws { try calls.ringOut(callId) }"))
    // The tone is off for that call before the beep there is stops.
    let hush = try body(of: "hush", in: try plugin("LinphoneEngine.swift"))
    try inOrder(["createCallParams(call: call)", "toneIndicationsEnabled = false", "call.params = params", "core.stopDtmf()"], in: hush)
  }

  /// Dart keeps its players and its recorder off the audio session for as long as an
  /// announced call may still come, answered already perhaps.
  @MainActor func testDartWaitsAsLongForACallAsWeDo() throws {
    let wait = Int(max(CallCoordinator.inviteTimeout, CallCoordinator.answeredInviteTimeout))
    XCTAssertTrue(
      try file("lib/features/recents/call_safe_audio.dart").contains("_comesWithin = Duration(seconds: \(wait));"))
  }

  private func body(of function: String, in s: String) throws -> String {
    let start = try XCTUnwrap(s.range(of: "func \(function)("), function)
    let end = try XCTUnwrap(s.range(of: "\n  }\n", range: start.upperBound..<s.endIndex))
    return String(s[start.lowerBound..<end.lowerBound])
  }
  private func inOrder(_ steps: [String], in s: String, line: UInt = #line) throws {
    var from = s.startIndex
    for step in steps {
      from = try XCTUnwrap(s.range(of: step, range: from..<s.endIndex), "missing or too early: \(step)", line: line).upperBound
    }
  }

  /// An answer whose call never comes has a log of its own, whether or not Dart listens.
  func testAHeldAnswerReachesTheCallLogAndTheApp() throws {
    try inOrder(
      ["coordinator.onHeldAnswer = {", "LinphoneEngine.shared.callLog.held($0)", "PushChannel.shared.heldAnswers.add($0)", "}"],
      in: plugin("CallKitProvider.swift"))
    let engine = try plugin("LinphoneEngine.swift")
    try inOrder(["onFirstCallStarted:", "callLog.callStarted()", "onLastCallEnded:", "callLog.callsEnded()"], in: engine)
  }

  /// What Dart's refresh waits for. Neither the scene's state nor Flutter's, but
  /// iOS's own for the app, as `AppFront` reads it. The engine's is another question.
  func testTheBackgroundIsWhatIOSSays() throws {
    let channel = try plugin("PushChannel.swift")
    XCTAssertTrue(
      try body(of: "handle", in: channel).contains(
        #"if call.method == "inBackground" { return result(AppFront.isAway(AppPlace(UIApplication.shared.applicationState))) }"#))
    for place in ["active", "inactive", "background"] {
      XCTAssertTrue(channel.contains("case .\(place): self = .\(place)\n"), place)
    }
    XCTAssertTrue(
      try plugin("LinphoneEngine.swift").contains("inFront: UIApplication.shared.applicationState != .background)"))
  }

  /// What becomes of an answer is in the call log the user can send.
  func testTheCoordinatorHasTheCallLog() throws {
    let provider = try plugin("CallKitProvider.swift")
    // Before the first push can come.
    try inOrder(["coordinator.log = { LinphoneEngine.shared.log($0) }", "pushes = PushKitReceiver("], in: provider)
    try inOrder(["coordinator.hasOtherCall = { [weak self] in self?.hasOtherCall ?? false }", "pushes = PushKitReceiver("], in: provider)
  }

  /// Nothing without the session, or while a mobile call has the sound; and it comes
  /// back the way a tap on Speaker does.
  func testAMergeKeepsTheSpeakerAsATapWould() throws {
    let engine = try plugin("LinphoneEngine.swift")
    XCTAssertTrue(engine.contains("var sound: EngineSound? { routes.sound }"))
    XCTAssertTrue(try plugin("AudioRoutes.swift").contains("guard isActive, !isInterrupted else { return nil }"))
    XCTAssertTrue(try body(of: "speakerAgain", in: engine).contains("try? routes.set(.speaker, core: core)"))
    // After iOS has taken it: a choice that was refused changes nothing.
    try inOrder(["try routes.set(route, core: core)", "mergeRoute.chosen()"], in: body(of: "setAudioRoute", in: engine))
    XCTAssertTrue(try body(of: "leaveMerge", in: engine).contains("mergeRoute.left("))
    XCTAssertTrue(try body(of: "rejoinMerge", in: engine).contains("mergeRoute.back()"))
  }

  /// liblinphone makes 603 of a terminate for a call that rings here, and that stops
  /// the user's other phones.
  func testNothingTerminatesACallThatRings() throws {
    let engine = try plugin("LinphoneEngine.swift")
    XCTAssertEqual(engine.components(separatedBy: "terminateAllCalls()").count - 1, 2)
    try inOrder(["refuseRinging(c)", "terminateAllCalls()", "c.stop()"], in: body(of: "stopCore", in: engine))
    try inOrder(["calls.refuseRinging()", "dropAccount()", "stop()"], in: body(of: "signOutFromPush", in: engine))
    try inOrder(["calls.refuseRinging()", "forgetLocalData()"], in: body(of: "unregister", in: engine))
    XCTAssertEqual(engine.components(separatedBy: ".terminate()").count - 1, 1, "the leg's own")
    let calls = try core("EngineCalls.swift")
    XCTAssertEqual(calls.components(separatedBy: ".terminate()").count - 1, 1)
    XCTAssertTrue(try body(of: "leave", in: calls).contains("if isUnanswered(t) { try t.leg.declineBusy() } else { try t.leg.terminate() }"))
    try inOrder(["owner.refuseRinging()", "host.terminateAll()"], in: calls)
  }

  /// One that a sign-out couldn't remove is another person's.
  func testTheStoredAccountIsUsedOnlyForTheDeviceSignedIn() throws {
    try inOrder(
      ["storedAccount()", "kept.lowercased() == deviceId.lowercased()", "return false", "link.useStored()"],
      in: body(of: "useStored", in: plugin("LinphoneEngine.swift")))
  }

  /// An account that is kept is told to the app all the same, which waits for it. A
  /// push always registers: its call waits for that.
  func testOnlyTheAppsRegisterMayKeepTheAccount() throws {
    let s = try plugin("LinphoneEngine.swift")
    try inOrder(
      ["refuseNewCalls(false)", "keepsRunning(record)", "return emit(currentRegistration)", "store.save(record)"],
      in: body(of: "register", in: s))
    XCTAssertFalse(try body(of: "registerStored", in: s).contains("keepsRunning"))
    XCTAssertFalse(try body(of: "registerNow", in: s).contains("keepsRunning"))
  }

  /// The account goes first: a push in the middle of a sign-out can't bring it back.
  /// Then what the user tapped before and that isn't out yet: it would go out with
  /// the next user's account. Both ways to sign out do it, before the Core stops.
  func testASignOutDropsWhatWaits() throws {
    let s = try plugin("LinphoneEngine.swift")
    try inOrder(["store.clear()", "calls.cancelWaiting()"], in: body(of: "forgetLocalData", in: s))
    try inOrder(["forgetLocalData()", "unregistering.wait(done)"], in: body(of: "unregister", in: s))
    try inOrder(["forgetLocalData()", "dropAccount()", "stop()"], in: body(of: "signOutFromPush", in: s))
  }

  /// liblinphone says nothing more once its delegate is gone, so the calls are ended
  /// by us, the app's and CallKit's, and a sign-out that waits for the platform's
  /// answer is over.
  func testAStoppedCoreLeavesNoCall() throws {
    let stop = try body(of: "stopCore", in: plugin("LinphoneEngine.swift"))
    try inOrder(
      ["removeDelegate", "terminateAllCalls()", "core = nil", "calls.engineStopped(restarting: restarting)",
       "reporting?.engineStopped(restarting: restarting)", "unregistering.finish()"], in: stop)
    XCTAssertTrue(stop.contains("earlyClose.forget()"))
  }

  /// `EngineEarlyClose` judges the sound unit liblinphone has made, so liblinphone
  /// hears of the session first.
  func testLiblinphoneHearsOfTheSessionFirst() throws {
    let s = try plugin("LinphoneEngine.swift")
    try inOrder(["activateAudioSession(activated: true)", "earlyClose.opened()"], in: body(of: "audioSessionActivated", in: s))
    try inOrder(["activateAudioSession(activated: false)", "earlyClose.closed()"], in: body(of: "audioSessionDeactivated", in: s))
  }

  /// Signed out, a push still has to find somebody who reports it (IOS-23).
  func testTheRegistryKeepsItsDelegateAndItsPushType() throws {
    let s = try plugin("PushKitReceiver.swift")
    XCTAssertFalse(s.contains("delegate = nil"))
    XCTAssertEqual(s.components(separatedBy: "desiredPushTypes = ").count, 2)
    XCTAssertTrue(s.contains("desiredPushTypes = [.voIP]"))
    XCTAssertTrue(s.contains("coordinator.pushArrived("))
  }

  /// The push proof can leave a push unreported on purpose, so no release may have it.
  func testThePushProofIsInDebugBuildsOnly() throws {
    let proof = try plugin("PushProof.swift")
    XCTAssertTrue(proof.hasPrefix("#if DEBUG\n"))
    XCTAssertTrue(proof.hasSuffix("#endif\n#endif\n"))
    for name in ["CallKitProvider.swift", "PushKitReceiver.swift"] {
      var inDebug = false
      for line in try plugin(name).components(separatedBy: "\n") {
        if line.contains("#if DEBUG") { inDebug = true }
        if line.contains("#endif") { inDebug = false }
        if line.contains("PushProof") { XCTAssertTrue(inDebug, "\(name): \(line)") }
      }
    }
  }

  /// `cleared` before the notice: the app then starts the engine again if the
  /// server says the session is good. And nothing stops for a notice that lands
  /// while nobody is signed in, perhaps in the middle of a sign-in.
  func testASignOutByPushSaysSoAndOnlyWhenSomebodyIsSignedIn() throws {
    let s = try plugin("LinphoneEngine.swift")
    let deliver = try XCTUnwrap(s.range(of: "func deliver\\([\\s\\S]*?\\n  \\}", options: .regularExpression))
    XCTAssertTrue(s[deliver].contains("if signsOut { signOutFromPush() }"))
    let receiver = try plugin("PushChannel.swift")
    XCTAssertTrue(receiver.contains("AlertRules.signsOut(notice, signedInInstance: signedInInstance)"))
    XCTAssertTrue(receiver.contains("deliver(EngineNotice(notice), signsOut: ours)"))
    let out = try XCTUnwrap(s[deliver].range(of: "signOutFromPush()"))
    let told = try XCTUnwrap(s[deliver].range(of: "onNotice(notice)"))
    XCTAssertLessThan(out.lowerBound, told.lowerBound)
  }

  /// Both ways to the dialler drop what waits, before the link and whatever
  /// becomes of it.
  func testTheDiallerIsPrecededByTheCancelling() throws {
    let channel = try file("ios/Runner/PhoneChannel.swift")
    let told = try XCTUnwrap(channel.range(of: "if let number { willDial(number) }"))
    let opened = try XCTUnwrap(channel.range(of: "open(Self.dialLink(number), result)"))
    XCTAssertLessThan(told.lowerBound, opened.lowerBound)
    XCTAssertTrue(channel.contains("willDial: { VpLinphonePlugin.willOpenDialler(for: $0) }"))
    XCTAssertTrue(
      try plugin("SystemCallReceiver.swift").contains("VpLinphonePlugin.willOpenDialler(for: emergencyNumber)"))
    let s = try plugin("VpLinphonePlugin.swift")
    XCTAssertTrue(s.contains("intents?.cancelWaiting()"))
    XCTAssertTrue(s.contains("LinphoneEngine.shared.cancelWaitingCall()"))
  }

  /// iOS asks an app for a Siri handler only if it has several scenes and the
  /// Siri entitlement. This one has neither, so a handler would be dead (IOS-22).
  func testNoSiriHandler() throws {
    XCTAssertFalse(try plugin("CallIntents.swift").contains("INStartCallIntentHandling"))
    XCTAssertFalse(try file("ios/Runner/Info.plist").contains("INIntentsSupported"))
    XCTAssertFalse(try file("ios/Runner/Runner.entitlements").contains("com.apple.developer.siri"))
  }
}
