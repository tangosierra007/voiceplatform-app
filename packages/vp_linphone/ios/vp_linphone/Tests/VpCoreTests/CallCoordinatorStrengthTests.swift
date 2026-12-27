import XCTest

@testable import VpCore

/// Cases that tool/ios/mutate.py showed no other test would notice going wrong.
@MainActor final class CallCoordinatorStrengthTests: XCTestCase {
  // ---- emergency numbers

  func testCallKitCannotStartOurCallToAnEmergencyNumber() {
    // A real call of ours, so only the emergency rule can refuse it.
    let h = Harness()
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    h.log.clear()
    h.coordinator.performStart(Harness.id(1), "000", h.log.done("start"))
    XCTAssertEqual(h.log.lines, ["start failed"])
  }

  func testAnEmergencyNumberBehindADialPauseGoesToTheDialler() {
    let h = Harness()
    var outcomes: [SystemCallOutcome] = []
    for raw in [",000", "tel:,000", "tel:%2C000"] { h.coordinator.startFromSystem(raw) { outcomes.append($0) } }
    XCTAssertEqual(outcomes, Array(repeating: .useDialler(emergencyNumber: "000"), count: 3))
    XCTAssertEqual(h.log.lines, [])
  }

  func testAnEncodedEmergencyNumberInAnotherScriptGoesToTheDialler() {
    let h = Harness()
    var outcomes: [SystemCallOutcome] = []
    h.coordinator.startFromSystem("tel:%EF%BC%90%EF%BC%90%EF%BC%90") { outcomes.append($0) }
    XCTAssertEqual(outcomes, [.useDialler(emergencyNumber: "000")])
    XCTAssertEqual(h.log.lines, [])
  }

  // ---- pushes

  func testAPushWithNoInviteRingsForTenSeconds() {
    let h = Harness()
    h.push()
    h.clock.advance(9.9)
    XCTAssertEqual(h.log.count("ended 1 unanswered"), 0)
    h.clock.advance(0.1)
    XCTAssertEqual(h.log.count("ended 1 unanswered"), 1)
  }

  func testARepeatIsRecognisedAfterManyOtherPushes() {
    let h = Harness()
    for n in 1...70 {
      h.push("p\(n)")
      h.clock.advance(CallCoordinator.inviteTimeout)
    }
    for (n, id) in [(71, "p70"), (72, "p20")] {
      h.log.clear()
      h.push(id)
      XCTAssertEqual(
        h.log.lines.prefix(3), ["report \(n) Incoming call", "ended \(n) answeredElsewhere", "push done"], id)
    }
  }

  func testAPushDuringALongRingIsItsOwnCall() {
    let h = Harness()
    h.push("p1")
    h.invite("a")
    h.clock.advance(CallCoordinator.inviteTimeout)
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.prefix(2), ["report 2 Incoming call", "push done"])
  }

  func testASecondPushKeepsThePhoneAwakeForItsOwnTime() {
    let h = Harness()
    h.push("p1")
    h.clock.advance(6)
    h.push("p2")
    h.clock.advance(6)
    XCTAssertEqual(h.log.count("awake false"), 0)
    h.clock.advance(4)
    XCTAssertEqual(h.log.count("awake false"), 1)
  }

  func testAfterRegisteringTheInviteHasFourSeconds() {
    let h = Harness()
    h.push()
    h.coordinator.registered()
    h.clock.advance(3)
    h.coordinator.registered()
    h.clock.advance(3.9)
    XCTAssertEqual(h.log.count("ended 1 remoteEnded"), 0, "from the last registration")
    h.clock.advance(0.1)
    XCTAssertEqual(h.log.count("ended 1 remoteEnded"), 1)
  }

  func testACallThatIsOverIsRememberedForAMinuteOnly() {
    let h = Harness()
    h.cancel("p1")
    h.clock.advance(61)
    h.log.clear()
    h.push("p1")
    XCTAssertEqual(h.log.lines.prefix(2), ["report 2 Incoming call", "push done"])
  }

  func testARepeatedPushDoesNotUndoADecline() {
    let h = Harness()
    h.push("p1")
    h.end(1)
    h.push("p1")
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["engine decline a"])
  }

  func testACancelledCallTheUserDeclinedTakesNoOtherInvite() {
    let h = Harness()
    h.push("p1")
    h.end(1)
    h.cancel("p1")
    h.log.clear()
    h.invite("b")
    XCTAssertFalse(h.log.lines.contains("engine decline b"), "\(h.log.lines)")
    XCTAssertTrue(h.log.lines.contains { $0.hasPrefix("report") })
  }

  /// An INVITE whose push has been waits for no other. The next push is another
  /// caller's.
  private func assertTheNextPushRings(_ h: Harness, _ n: Int, line: UInt = #line) {
    h.answer(n)
    h.log.clear()
    h.push("next")
    XCTAssertEqual(h.log.lines.prefix(2), ["report \(n + 1) Incoming call", "push done"], line: line)
  }

  func testAnInviteAfterItsCancelWaitsForNoPush() {
    let h = Harness()
    h.push("p1")
    h.cancel("p1")
    h.invite("a")
    assertTheNextPushRings(h, 2)
  }

  func testAnInviteWhosePushIosRefusedWaitsForNoPush() {
    let h = Harness()
    h.kit.refusal = .focus
    h.push("p1")
    h.kit.refusal = nil
    h.invite("a")
    assertTheNextPushRings(h, 2)
  }

  func testAnInviteLongAfterAPushStillWaitsForItsOwn() {
    let h = Harness()
    h.push("p1")
    h.clock.advance(30)
    h.invite("a")
    h.answer(2)
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.prefix(2), ["report 2 +61255501234", "push done"], "p2 is this call's")
  }

  func testAPushThatComesLongAfterTheInviteThatNamesItIsUnseen() {
    let h = Harness()
    h.invite("a", push: "p1")
    h.clock.advance(11)
    h.log.clear()
    h.push("p1")
    XCTAssertEqual(h.log.lines.prefix(2), ["report 1 +61255501234", "push done"])
  }

  /// CallKit hasn't performed the answer yet.
  func testAFreshReportNeverShowsOverACallAnsweredInTheApp() {
    let h = Harness()
    h.coordinator.repeatReport = .freshWhileRinging
    h.push("p1")
    h.invite("a", push: "p1")
    h.coordinator.connected(callId: "a")
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 +61255501234", "push done"])
  }

  /// Otherwise it has no audio.
  func testACallAnsweredInTheAppBeforeIosRefusedItIsStartedInstead() {
    let h = Harness()
    h.kit.holdReports = true
    h.kit.refusal = .focus
    h.invite("a")
    h.coordinator.connected(callId: "a")
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["request start2 +61255501234"])
  }

  // ---- actions for the wrong call

  func testACallThatWasNotSentIsGone() {
    let h = Harness()
    h.engine.failing = .notRegistered
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines.last, "perform start1 201 failed")
    XCTAssertFalse(h.coordinator.hasCalls)
  }

  func testCallKitCannotStartAnIncomingCall() {
    let h = Harness()
    h.kit.holdReports = true
    h.invite("a")
    h.log.clear()
    h.coordinator.performStart(Harness.id(1), "201", h.log.done("start"))
    XCTAssertEqual(h.log.lines, ["start failed"])
  }

  func testAnOutgoingCallCannotBeAnswered() {
    let h = Harness()
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    h.kit.performRequests()
    h.log.clear()
    h.answer(1)
    XCTAssertEqual(h.log.lines, ["answer1 failed"])
  }

  func testADeclinedCallCannotBeAnswered() {
    let h = Harness()
    h.push()
    h.end(1)
    h.log.clear()
    h.answer(1)
    XCTAssertEqual(h.log.lines, ["answer1 failed"])
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["engine decline a"])
  }

  func testASecondAnswerBeforeTheInviteCompletesTheFirst() {
    let h = Harness()
    h.push()
    h.log.clear()
    h.answer(1)
    h.answer(1)
    XCTAssertEqual(h.log.lines, ["answer1 failed"])
    h.invite("a")
    XCTAssertEqual(h.log.lines.suffix(2), ["engine answer a", "answer1 fulfilled"])
  }

  func testACallThatEndsWhileAnsweringIsNotAnswered() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.engine.onAnswer = { h.coordinator.ended(callId: $0, reason: .remote) }
    h.log.clear()
    h.answer(1)
    XCTAssertEqual(h.log.lines, ["engine answer a", "ended 1 remoteEnded", "answer1 failed"])
  }

  // ---- what we believe after a refusal

  func testAnUnmuteIsAlwaysSentToTheEngine() {
    // Even if we think it is unmuted already: the user must be heard.
    let h = Harness()
    h.connectedCall()
    h.mute(1, false)
    XCTAssertEqual(h.log.lines, ["engine mute false", "mute1 fulfilled"])
  }

  func testAMuteCallKitRefusedIsAskedForAgain() {
    let h = Harness()
    h.connectedCall()
    h.kit.acceptRequests = false
    h.coordinator.muteChanged(true)
    h.kit.acceptRequests = true
    h.coordinator.muteChanged(true)
    XCTAssertEqual(h.log.lines, ["request mute1 true", "request mute1 true"])
  }

  func testAHoldCallKitRefusedIsAskedForAgain() {
    let h = Harness()
    h.connectedCall()
    h.kit.acceptRequests = false
    h.coordinator.held(callId: "a", held: true)
    h.kit.acceptRequests = true
    h.coordinator.held(callId: "a", held: true)
    XCTAssertEqual(h.log.lines, ["request hold1 true", "request hold1 true"])
  }

  func testAHoldTheEngineRefusedCanBeTriedAgain() {
    let h = Harness()
    h.connectedCall()
    h.engine.failing = .invalidState("busy")
    h.hold(1, true)
    h.engine.failing = nil
    h.log.clear()
    h.hold(1, true)
    XCTAssertEqual(h.log.lines, ["engine hold a true", "hold1 fulfilled"])
  }

  private final class RefusingMerger: FakeEngine, VpCallMerging {
    func merge(callIdA: String, callIdB: String) throws { throw VpEngineError.invalidState("merge") }
    func systemMergeRefused(callId: String, _ error: any Error) { log.add("engine merge refused \(callId)") }
  }

  func testAMergeThatFailedLeavesTwoOrdinaryCalls() {
    let h = Harness()
    let engine = RefusingMerger(h.log)
    h.coordinator.control = engine
    h.connectedCall()
    h.push("p2")
    h.invite("b")
    h.hold(1, true)
    h.answer(2)
    h.log.clear()
    h.coordinator.performGroup(Harness.id(1), with: Harness.id(2), h.log.done("group"))
    XCTAssertEqual(h.log.lines, ["group failed", "engine merge refused a"])
    // Not joined, so CallKit is told of a resume as usual.
    h.coordinator.held(callId: "a", held: false)
    XCTAssertEqual(h.log.lines.last, "request hold1 false")
  }

  func testAMergeThatFailedCanBeMadeInTheApp() {
    let h = Harness()
    let engine = RefusingMerger(h.log)
    h.coordinator.control = engine
    h.connectedCall()
    h.push("p2")
    h.invite("b")
    h.hold(1, true)
    h.answer(2)
    h.coordinator.performGroup(Harness.id(1), with: Harness.id(2), h.log.done("group"))
    h.log.clear()
    h.coordinator.merged(callIdA: "a", callIdB: "b")
    XCTAssertEqual(h.log.lines, ["request group2 1"])
  }

  func testAnAnswerThatIsDroppedIsCompletedForCallKit() {
    let h = Harness()
    h.push()
    h.answer(1)
    h.log.clear()
    h.coordinator.cancelWaitingCall()
    XCTAssertEqual(h.log.lines, ["answer1 failed", "ended 1 failed"])
  }

  func testAnAnswerDroppedBeforeItsReportNeverStaysOnScreen() {
    let h = Harness()
    h.kit.holdReports = true
    h.push()
    h.answer(1)
    h.coordinator.cancelWaitingCall()
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["ended 1 failed", "push done"])
  }

  func testAReportAnsweredAfterAResetIsEnded() {
    let h = Harness()
    h.kit.holdReports = true
    h.push()
    h.coordinator.providerReset()
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["ended 1 failed", "push done"])
  }

  // ---- the rest

  func testEveryWordForAHiddenNumberIsPrivate() {
    for word in ["anonymous", "unknown", "unavailable", "private", "withheld", "restricted"] {
      let h = Harness()
      h.invite("a", from: word.capitalized, name: "+61255501234")
      XCTAssertEqual(h.kit.displays[Harness.id(1)], CallKitDisplay(handle: .text("Private"), name: "Private"), word)
    }
  }

  func testASystemCallIsNotPlacedLongAfterItWasAskedFor() {
    let h = Harness()
    h.engine.placeErrors = Array(repeating: .notRegistered, count: 1000)
    var outcomes: [SystemCallOutcome] = []
    h.coordinator.startFromSystem("201") { outcomes.append($0) }
    h.clock.advance(11)
    XCTAssertEqual(outcomes, [.failed(.notRegistered)])
  }
}
