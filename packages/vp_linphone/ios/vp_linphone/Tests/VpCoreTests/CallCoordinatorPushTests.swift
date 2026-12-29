import XCTest

@testable import VpCore

/// Every push is reported before its completion handler, whatever happens.
@MainActor final class CallCoordinatorPushTests: XCTestCase {
  private let timeout = CallCoordinator.inviteTimeout

  func testPushThenInvite() {
    let h = Harness()
    h.push()
    XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "push done", "awake true", "engine wake p1"])
    h.log.clear()
    h.invite("a", name: "Mia Chen")
    XCTAssertEqual(h.log.lines, ["update 1 Mia Chen"])
    XCTAssertEqual(h.kit.displays[Harness.id(1)]?.handle, .phone("+61255501234"))
    h.clock.advance(timeout * 3)
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") })
  }

  /// The app must stop a recording before the user can answer, which can be before
  /// the INVITE (IOS-67). The report still comes first.
  func testTheAppHearsOfACallBeforeItsInvite() {
    let h = Harness()
    h.coordinator.onCallComing = { h.log.add("coming") }
    h.kit.holdReports = true
    h.push()
    XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "coming", "awake true", "engine wake p1"])
    h.kit.completeReports()
    h.log.clear()
    h.push()
    h.push("p2")
    h.invite("a")
    XCTAssertEqual(h.log.count("coming"), 0, "nothing new on the screen")
  }

  func testAPushThatShowsNoCallStopsNoRecording() {
    let h = Harness()
    h.coordinator.onCallComing = { h.log.add("coming") }
    h.push("p1", type: "voicemail")
    h.cancel("p2")
    h.signedIn = false
    h.push("p3")
    XCTAssertEqual(h.log.count("coming"), 0)
  }

  func testCompletionWaitsForCallKit() {
    let h = Harness()
    h.kit.holdReports = true
    h.push()
    XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "awake true", "engine wake p1"])
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines.last, "push done")
  }

  func testPushSaysNothingAboutTheCaller() {
    let h = Harness()
    h.push()
    XCTAssertEqual(h.kit.displays[Harness.id(1)], CallKitDisplay(handle: .text("Incoming call"), name: nil))
  }

  /// Each of these is a push with no call to show: reported, ended, then done.
  private func assertBrief(_ h: Harness, _ n: Int, _ reason: String, file: StaticString = #filePath, line: UInt = #line) {
    let expected = ["report \(n) Incoming call", "ended \(n) \(reason)", "push done"]
    XCTAssertEqual(Array(h.log.lines.prefix(3)), expected, file: file, line: line)
  }

  /// A push for a call that is on screen: reported with that call's UUID, which
  /// CallKit refuses, so nobody sees it. Apple's advice, developer.apple.com/forums/thread/817976.
  /// It used to be a new call, reported and ended, that flashed on the screen.
  private func assertUnseen(_ h: Harness, _ n: Int, _ shown: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(Array(h.log.lines.prefix(2)), ["report \(n) \(shown)", "push done"], file: file, line: line)
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") }, file: file, line: line)
  }

  func testUnknownPayload() {
    let h = Harness()
    h.push("p1", type: "voicemail")
    assertBrief(h, 1, "failed")
    XCTAssertEqual(h.log.lines.count, 3, "nothing to wake for")
  }

  func testEmptyPayload() {
    let h = Harness()
    h.coordinator.pushArrived(.parse([:])) { h.log.add("push done") }
    assertBrief(h, 1, "failed")
  }

  func testSignedOut() {
    let h = Harness()
    h.signedIn = false
    h.push()
    assertBrief(h, 1, "failed")
    XCTAssertEqual(h.log.count("engine wake p1"), 0)
  }

  func testNoEngineAtAll() {
    let h = Harness()
    h.coordinator.control = nil
    h.push()
    XCTAssertEqual(h.log.count("push done"), 1)
    h.clock.advance(timeout)
    XCTAssertEqual(h.log.count("ended 1 unanswered"), 1)
  }

  func testEngineFailsToStartWhileWaking() {
    let h = Harness()
    h.kit.holdReports = true
    h.engine.onWake = { h.coordinator.engineStopped(restarting: false) }
    h.push()
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") }, "CallKit doesn't know the call yet")
    h.kit.completeReports()
    XCTAssertEqual(Array(h.log.lines.suffix(2)), ["ended 1 failed", "push done"])
  }

  /// The account was refused a short time ago, so no INVITE can come.
  func testAPushThatCannotConnectIsReportedAndEndsAtOnce() {
    let h = Harness()
    h.kit.holdReports = true
    h.engine.onWake = { h.coordinator.pushCannotConnect() }
    h.push()
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") }, "CallKit doesn't know the call yet")
    h.kit.completeReports()
    XCTAssertEqual(Array(h.log.lines.suffix(2)), ["ended 1 failed", "push done"])
    h.clock.advance(timeout)
    XCTAssertEqual(h.log.count("ended 1 failed"), 1)
    XCTAssertFalse(h.coordinator.hasCalls)
  }

  func testACallThatIsUpStaysWhenAPushCannotConnect() {
    let h = Harness()
    h.connectedCall()
    h.push("p2")
    h.log.clear()
    h.coordinator.pushCannotConnect()
    XCTAssertEqual(h.log.lines, ["ended 2 failed"])
    XCTAssertTrue(h.coordinator.hasCalls)
  }

  func testDuplicatePushIdIsReportedAsTheSameCall() {
    let h = Harness()
    h.push("p1")
    h.log.clear()
    h.push("p1")
    assertUnseen(h, 1, "Incoming call")
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["update 1 +61255501234"])
  }

  func testDuplicateAfterTheCallEnded() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.ended(callId: "a", reason: .remote)
    h.log.clear()
    h.push("p1")
    assertBrief(h, 2, "answeredElsewhere")
  }

  func testTwoPushesForOneCallBeforeTheInvite() {
    let h = Harness()
    h.push("p1")
    h.clock.advance(timeout - 1)
    h.log.clear()
    h.push("p2")
    assertUnseen(h, 1, "Incoming call")
    h.clock.advance(timeout - 1)
    XCTAssertEqual(h.log.count("ended 1 unanswered"), 0, "the second push restarts the wait")
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["update 1 +61255501234"])
  }

  func testTwoPushesForOneCallAroundTheInvite() {
    let h = Harness()
    h.push("p1")
    h.invite("a")
    h.log.clear()
    h.push("p2")
    assertUnseen(h, 1, "+61255501234")
    XCTAssertEqual(h.log.count("engine wake p2"), 1, "in case it is another call")
  }

  func testTwoDifferentCalls() {
    let h = Harness()
    h.push("p1")
    h.push("p2")
    h.log.clear()
    h.invite("a", name: "Mia")
    h.invite("b", name: "Sam")
    XCTAssertEqual(h.log.lines, ["update 1 Mia", "report 2 Sam"])
    h.log.clear()
    h.answer(2)
    h.end(1)
    XCTAssertEqual(h.log.lines, ["engine answer b", "answer2 fulfilled", "engine decline a", "end1 fulfilled"])
  }

  func testPushDuringACallRingsAsItsOwnCall() {
    let h = Harness()
    h.connectedCall()
    h.push("p2")
    XCTAssertEqual(h.log.lines, ["report 2 Incoming call", "push done", "engine wake p2"], "awake already")
    h.log.clear()
    h.invite("b", name: "Sam")
    XCTAssertEqual(h.log.lines, ["update 2 Sam"])
  }

  func testInviteBeforeThePush() {
    let h = Harness()
    h.invite("a", name: "Mia")
    XCTAssertEqual(h.log.lines, ["report 1 Mia"])
    h.log.clear()
    h.push("p1")
    assertUnseen(h, 1, "Mia")
    // The next push is a new call.
    h.answer(1)
    h.coordinator.connected(callId: "a")
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.first, "report 2 Incoming call")
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") })
  }

  func testInviteAndCancelBeforeThePush() {
    let h = Harness()
    h.invite("a")
    h.coordinator.ended(callId: "a", reason: .answeredElsewhere)
    XCTAssertEqual(h.log.lines.last, "ended 1 answeredElsewhere")
    h.log.clear()
    h.push("p1")
    assertBrief(h, 2, "answeredElsewhere")
  }

  func testAnOldInviteDoesNotSwallowALaterPush() {
    let h = Harness()
    h.invite("a")
    h.coordinator.ended(callId: "a", reason: .remote)
    h.clock.advance(timeout)
    h.log.clear()
    h.push("p1")
    XCTAssertEqual(h.log.lines, ["report 2 Incoming call", "push done", "awake true", "engine wake p1"])
  }

  func testCancelledBeforeWake() {
    let h = Harness()
    h.push()
    h.log.clear()
    h.clock.advance(timeout - 0.1)
    XCTAssertEqual(h.log.lines, [])
    h.clock.advance(0.1)
    XCTAssertEqual(h.log.lines, ["ended 1 unanswered", "awake false"])
    XCTAssertEqual(h.clock.pending, 0)
  }

  func testInviteAfterTheTimeoutRingsAfresh() {
    let h = Harness()
    h.push()
    h.clock.advance(timeout)
    h.log.clear()
    h.invite("a", name: "Mia")
    XCTAssertEqual(h.log.lines, ["report 2 Mia"])
  }

  func testCancelledJustAfterTheInvite() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.log.clear()
    h.coordinator.ended(callId: "a", reason: .remote)
    XCTAssertEqual(h.log.lines, ["ended 1 remoteEnded"])
    h.coordinator.ended(callId: "a", reason: .remote)
    XCTAssertEqual(h.log.lines.count, 1)
  }

  func testAnsweredElsewhere() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.log.clear()
    h.coordinator.ended(callId: "a", reason: .answeredElsewhere)
    XCTAssertEqual(h.log.lines, ["ended 1 answeredElsewhere"])
  }

  func testAnsweredBeforeTheInvite() {
    let h = Harness()
    h.push()
    h.log.clear()
    h.answer(1)
    XCTAssertEqual(h.log.lines, [], "held: CallKit shows Connecting")
    h.invite("a", name: "Mia")
    XCTAssertEqual(h.log.lines, ["update 1 Mia", "engine answer a", "answer1 fulfilled"])
    h.log.clear()
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.lines, [], "CallKit already has it answered")
  }

  func testAnsweredButNoInviteCame() {
    let h = Harness()
    h.push()
    h.answer(1)
    h.log.clear()
    h.clock.advance(CallCoordinator.answeredInviteTimeout)
    XCTAssertEqual(h.log.lines, ["answer1 failed", "ended 1 failed", "awake false"])
  }

  func testAnsweredThenCancelledBeforeTheInvite() {
    let h = Harness()
    h.push()
    h.answer(1)
    h.log.clear()
    h.end(1)
    XCTAssertEqual(h.log.lines, ["answer1 failed", "end1 fulfilled"])
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["engine decline a"])
  }

  func testDeclinedBeforeTheInvite() {
    let h = Harness()
    h.push()
    h.log.clear()
    h.end(1)
    XCTAssertEqual(h.log.lines, ["end1 fulfilled"])
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["engine decline a"], "never rings again")
    h.coordinator.ended(callId: "a", reason: .declined)
    XCTAssertEqual(h.log.lines.count, 1)
  }

  func testDeclinedAndNoInviteCame() {
    let h = Harness()
    h.push()
    h.end(1)
    h.log.clear()
    h.clock.advance(timeout)
    XCTAssertEqual(h.log.lines, ["awake false"])
    h.invite("a")
    XCTAssertEqual(h.log.lines.last, "report 2 +61255501234", "a later call isn't declined by an old one")
  }

  func testASecondCallAfterDecliningTheFirstRings() {
    let h = Harness()
    h.push("p1")
    h.end(1)
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.first, "report 2 Incoming call")
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") })
    h.log.clear()
    h.invite("a")
    h.invite("b", name: "Sam")
    // It used to decline "a", by order. That declined the wrong call when the
    // first call's INVITE never came, so a declined call is now forgotten at the
    // next push, and here it rings again. With the push's id in the INVITE it
    // doesn't: testTheHeaderDeclinesTheRightCall.
    XCTAssertEqual(h.log.lines, ["update 2 +61255501234", "report 3 Sam"])
  }

  func testAnswerActionTimedOutInCallKit() {
    let h = Harness()
    h.push()
    h.answer(1)
    h.log.clear()
    h.coordinator.answerTimedOut(Harness.id(1))
    XCTAssertEqual(h.log.lines, ["ended 1 failed"], "a timed-out action is never completed")
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["report 2 +61255501234"])
  }

  func testCallKitRefusesTheCall() {
    // It used to be declined here without asking again. Decided since: iOS is
    // asked once more with the number, a Focus lets the call ring out, and only
    // a blocked caller is declined.
    for (refusal, wanted) in [
      (CallKitRefusal.focus, ["report 2 +61255501234"]), (.unknown, ["report 2 +61255501234"]),
      (CallKitRefusal(rawValue: 7), ["report 2 +61255501234"]), (.blocked, ["report 2 +61255501234", "engine decline a"]),
    ] {
      let h = Harness()
      h.kit.refusal = refusal
      h.push()
      XCTAssertEqual(h.log.count("push done"), 1)
      h.log.clear()
      h.invite("a")
      XCTAssertEqual(h.log.lines, wanted, "\(refusal)")
      h.clock.advance(60)
      XCTAssertEqual(h.log.lines.filter { $0 != "awake false" }, wanted, "\(refusal)")
      h.coordinator.ended(callId: "a", reason: .noAnswer)
      XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") }, "CallKit never had it")
    }
  }

  func testCallKitRefusesACallWithNoPush() {
    let h = Harness()
    h.kit.allowReports = false
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["report 1 +61255501234", "engine decline a"])
  }

  func testCallKitRefusesACallThatIsAlreadyOver() {
    let h = Harness()
    h.kit.allowReports = false
    h.kit.holdReports = true
    h.push()
    h.invite("a")
    h.coordinator.ended(callId: "a", reason: .remote)
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["push done"])
  }

  func testInviteAndCancelBeforeCallKitTookTheReport() {
    let h = Harness()
    h.kit.holdReports = true
    h.push()
    h.invite("a", name: "Mia")
    h.coordinator.ended(callId: "a", reason: .remote)
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") || $0.hasPrefix("update") })
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["ended 1 remoteEnded", "push done"])
  }

  func testInviteBeforeCallKitTookTheReport() {
    let h = Harness()
    h.kit.holdReports = true
    h.push()
    h.invite("a", name: "Mia")
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["update 1 Mia", "push done"])
  }

  func testPushWithNoIdRingsEveryTime() {
    let h = Harness()
    h.push(nil)
    h.clock.advance(timeout)
    h.log.clear()
    h.push(nil)
    XCTAssertEqual(h.log.lines.prefix(2), ["report 2 Incoming call", "push done"])
  }

  func testEveryPushIsReportedOnceAndCompletedOnceInEveryState() {
    let states: [(String, @MainActor (Harness) -> Void)] = [
      ("idle", { _ in }),
      ("signed out", { $0.signedIn = false }),
      ("waiting", { $0.push("x") }),
      ("answered before the INVITE", { $0.push("x"); $0.answer(1) }),
      ("declined before the INVITE", { $0.push("x"); $0.end(1) }),
      ("ringing", { $0.push("x"); $0.invite("a") }),
      ("ringing without a push", { $0.invite("a") }),
      ("connected", { $0.connectedCall(push: "x") }),
      ("held", { $0.connectedCall(push: "x"); $0.hold(1, true) }),
      ("outgoing", { $0.outgoingCall() }),
      ("two calls up", { $0.connectedCall(push: "x"); $0.push("y"); $0.invite("b"); $0.answer(2) }),
      ("after a reset", { $0.connectedCall(push: "x"); $0.coordinator.providerReset() }),
      ("engine gone", { $0.coordinator.control = nil }),
      ("refused by iOS", { $0.kit.allowReports = false }),
      ("engine errors", { $0.engine.failing = .invalidState("x") }),
    ]
    let pushes: [(String?, String)] = [
      ("new", "incoming_call"), ("x", "incoming_call"), (nil, "incoming_call"), ("new", "voicemail"), (nil, ""),
      ("new", "call_cancelled"), ("x", "call_cancelled"), (nil, "call_cancelled"),
    ]
    for (state, setUp) in states {
      for (id, type) in pushes {
        let h = Harness()
        setUp(h)
        h.log.clear()
        h.push(id, type: type)
        let what = "\(state), \(id ?? "no id") \(type)"
        XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("report") }.count, 1, what)
        XCTAssertTrue(h.log.lines.first?.hasPrefix("report") ?? false, what)
        XCTAssertEqual(h.log.count("push done"), 1, what)
      }
    }
  }
}
