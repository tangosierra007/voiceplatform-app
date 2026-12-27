import XCTest

@testable import VpCore

/// What followed from the review: the push's id in the INVITE, a Focus, an old
/// push, the early end and the microphone.
@MainActor final class CallCoordinatorFixTests: XCTestCase {
  private let timeout = CallCoordinator.inviteTimeout

  // ---- the push's id in the INVITE

  func testTheHeaderDeclinesTheRightCall() {
    let h = Harness()
    h.push("p1")
    h.end(1)
    h.push("p2")
    h.log.clear()
    h.invite("b", name: "Sam", push: "p2")
    h.invite("a", name: "Mia", push: "p1")
    XCTAssertEqual(h.log.lines, ["update 2 Sam", "engine decline a"])
  }

  func testADeclinedCallIsStillDeclinedWhenItsInviteIsVeryLate() {
    let h = Harness()
    h.push("p1")
    h.end(1)
    h.clock.advance(timeout * 2)
    h.log.clear()
    h.invite("a", push: "p1")
    XCTAssertEqual(h.log.lines, ["engine decline a"])
  }

  func testAnotherCallsInviteLeavesTheWaitingOneAlone() {
    let h = Harness()
    h.push("p1")
    h.log.clear()
    h.invite("b", name: "Sam", push: "p2")
    h.invite("a", name: "Mia", push: "p1")
    XCTAssertEqual(h.log.lines, ["report 2 Sam", "update 1 Mia"])
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.prefix(2), ["report 2 Sam", "push done"], "its own push, late")
  }

  /// Declining the one nameless call shown for two pushes says no to one call.
  func testDecliningNeverCoversASecondCallTheUserWasNotShown() {
    let h = Harness()
    h.push("p1")
    h.push("p2")
    h.end(1)
    h.log.clear()
    h.invite("b", name: "Sam", push: "p2")
    h.invite("a", name: "Mia", push: "p1")
    XCTAssertEqual(h.log.lines, ["report 2 Sam", "engine decline a"])
  }

  func testAPushForAnotherCallRingsWhileOneIsRinging() {
    let h = Harness()
    h.push("p1")
    h.invite("a", push: "p1")
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.first, "report 2 Incoming call")
  }

  func testABlankHeaderIsNone() {
    let h = Harness()
    h.push("p1")
    h.log.clear()
    h.invite("a", name: "Mia", push: " ")
    XCTAssertEqual(h.log.lines, ["update 1 Mia"])
  }

  // ---- a push during a call

  func testAPushWithNoCallToShowDuringACallIsUnseen() {
    for type in ["incoming_call", "voicemail"] {
      let h = Harness()
      h.connectedCall(push: "x")
      h.push("x", type: type)
      XCTAssertEqual(h.log.lines.prefix(2), ["report 1 +61255501234", "push done"], type)
      XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") }, type)
    }
  }

  /// The user ended it and CallKit hasn't told us yet: the UUID is free, so
  /// CallKit takes the report, and we end it.
  func testARepeatOfACallThatJustLeftTheScreenIsEnded() {
    let h = Harness()
    h.connectedCall()
    h.kit.userEnded(Harness.id(1))
    h.push("p1")
    XCTAssertEqual(h.log.lines.prefix(3), ["report 1 +61255501234", "ended 1 answeredElsewhere", "push done"])
    h.log.clear()
    h.end(1)
    XCTAssertEqual(h.log.lines, ["engine hangUp a", "end1 fulfilled"])
  }

  // ---- a Focus

  private func silentCall() -> Harness {
    let h = Harness()
    h.kit.refusal = .focus
    h.push()
    h.invite("a", name: "Mia")
    h.log.clear()
    return h
  }

  func testAFocusDecidedWhileTheInviteCameIsAskedAgain() {
    let h = Harness()
    h.kit.refusal = .focus
    h.kit.holdReports = true
    h.push()
    h.invite("a", name: "Mia")
    h.kit.refusal = nil
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["report 2 Mia", "push done"])
    h.kit.completeReports()
    h.log.clear()
    h.answer(2)
    XCTAssertEqual(h.log.lines, ["engine answer a", "answer2 fulfilled"])
  }

  /// Without CallKit there is no audio, so an answer in our own screen starts it
  /// there as a call the user makes.
  func testASilentCallAnsweredInTheAppGetsCallKit() {
    let h = silentCall()
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.lines, ["request start3 +61255501234"])
    h.log.clear()
    h.kit.performRequests()
    XCTAssertEqual(
      h.log.lines, ["perform start3 +61255501234 fulfilled", "update 3 Mia", "connecting 3", "connected 3"])
    h.log.clear()
    h.end(3)
    XCTAssertEqual(h.log.lines, ["engine hangUp a", "end3 fulfilled"])
  }

  func testASilentCallCallKitWontHaveAtAllIsHungUp() {
    let h = silentCall()
    h.kit.acceptRequests = false
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.lines, ["request start3 +61255501234", "engine hangUp a"])
  }

  func testAResetLeavesASilentCallRinging() {
    let h = silentCall()
    h.coordinator.providerReset()
    XCTAssertEqual(h.log.lines, [])
  }

  func testAPushDuringASilentCallStillRings() {
    let h = silentCall()
    h.kit.refusal = nil
    h.clock.advance(timeout)
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.prefix(2), ["report 3 Incoming call", "push done"])
  }

  // ---- an old push

  func testAnOldPushEndsAtOnceAndItsInviteStillRings() {
    let h = Harness()
    h.push(sentAt: h.clock.realDate.addingTimeInterval(-PushCallClock.tooOld - 1))
    XCTAssertEqual(
      h.log.lines, ["report 1 Incoming call", "ended 1 unanswered", "push done", "awake true", "engine wake p1"])
    h.log.clear()
    h.invite("a", name: "Mia")
    XCTAssertEqual(h.log.lines, ["report 2 Mia"])
  }

  func testInDoubtAPushRings() {
    let h = Harness()
    for (n, age) in [0, 5, PushCallClock.tooOld - 1, -5, -86_400].enumerated() {
      h.log.clear()
      h.push("p\(n)", sentAt: h.clock.realDate.addingTimeInterval(-age))
      XCTAssertEqual(h.log.lines.prefix(2), ["report \(n + 1) Incoming call", "push done"], "\(age)")
      h.clock.advance(timeout)
    }
    h.log.clear()
    h.coordinator.pushArrived(.incomingCall(pushId: "x", sentAt: "yesterday")) {}
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") })
  }

  /// A phone an hour ahead: the first call rings from its INVITE, and after that
  /// the clock is known to be wrong.
  func testAWrongClockIsLearnedFromTheFirstCall() {
    let h = Harness()
    h.clock.error = 3600
    h.push("p1", sentAt: h.clock.realDate)
    h.invite("a", name: "Mia")
    XCTAssertEqual(h.log.lines.last, "report 2 Mia")
    h.coordinator.ended(callId: "a", reason: .remote)
    h.clock.advance(60)
    h.log.clear()
    h.push("p2", sentAt: h.clock.realDate)
    XCTAssertEqual(h.log.lines.prefix(2), ["report 3 Incoming call", "push done"])
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") })
  }

  func testTheClocksErrorIsKeptAndForgotten() {
    var kept: [TimeInterval] = []
    let now = Date(timeIntervalSince1970: 1_798_000_000)
    let clock = PushCallClock(ahead: 3600, now: { now }, save: { kept.append($0) })
    XCTAssertFalse(clock.isTooOld(3600))
    XCTAssertTrue(clock.isTooOld(3661))
    clock.callCame(age: 3610)
    XCTAssertEqual(kept, [], "near enough")
    clock.callCame(age: -2)
    XCTAssertEqual(kept, [0], "somebody set it right")
    XCTAssertEqual(clock.age(sentAt: ISO8601DateFormatter().string(from: now)), 0)
    XCTAssertEqual(clock.age(sentAt: "2026-12-22T01:02:03.250Z") == nil, false)
    XCTAssertNil(clock.age(sentAt: ""))
  }

  // ---- no INVITE

  func testTheCallEndsSoonAfterRegisteringWithNoInvite() {
    let h = Harness()
    h.push()
    h.clock.advance(3)
    h.coordinator.registered()
    h.log.clear()
    h.clock.advance(CallCoordinator.inviteAfterRegistering - 0.1)
    XCTAssertEqual(h.log.lines, [])
    h.clock.advance(0.1)
    XCTAssertEqual(h.log.lines, ["ended 1 remoteEnded"], "still awake for a late INVITE")
  }

  func testASlowEdgesInviteRingsAsANewCall() {
    let h = Harness()
    h.push("p1")
    h.answer(1)
    h.coordinator.registered()
    h.clock.advance(5)
    XCTAssertEqual(h.log.lines.suffix(2), ["answer1 failed", "ended 1 remoteEnded"])
    h.log.clear()
    h.invite("a", name: "Mia", push: "p1")
    XCTAssertEqual(h.log.lines, ["report 2 Mia"])
    // That INVITE's push has been, so the next one is another call.
    h.answer(2)
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.first, "report 3 Incoming call")
  }

  func testRegisteringChangesNothingOnceTheInviteIsHere() {
    let h = Harness()
    h.push()
    h.coordinator.registered()
    h.invite("a")
    h.coordinator.registered()
    h.log.clear()
    h.clock.advance(timeout)
    XCTAssertEqual(h.log.lines, ["awake false"])
  }

  func testRegisteringNeverLengthensTheWait() {
    let h = Harness()
    h.push()
    h.clock.advance(timeout - 1)
    h.coordinator.registered()
    h.clock.advance(1)
    XCTAssertEqual(h.log.count("ended 1 unanswered"), 1)
    XCTAssertEqual(h.clock.pending, 0)
  }

  /// Declined is not forgotten early: a slow INVITE must not ring again.
  func testRegisteringDoesNotForgetADeclinedCall() {
    let h = Harness()
    h.push()
    h.end(1)
    h.coordinator.registered()
    h.clock.advance(5)
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["engine decline a"])
  }

  // ---- the microphone

  func testANewCoreIsMutedBeforeItGetsTheSession() {
    let h = Harness()
    h.connectedCall()
    h.push("p2")
    h.coordinator.audioActivated()
    h.mute(1, true)
    h.coordinator.engineStopped(restarting: true)
    h.log.clear()
    h.coordinator.engineStarted()
    XCTAssertEqual(h.log.lines, ["engine mute true", "engine audio on"])
  }

  func testAMuteOnTheLockScreenIsBelievedAtOnce() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.muteChanged(true)
    h.kit.performRequests()
    h.coordinator.muteChanged(false)
    h.log.clear()
    h.mute(1, true)
    XCTAssertEqual(h.log.lines, ["engine mute true", "mute1 fulfilled"])
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines.suffix(2), ["engine mute false", "perform mute1 false fulfilled"], "the last word")
    XCTAssertEqual(h.kit.requests, [])
  }

  func testAnUnmuteCallKitRefusesIsTakenBack() {
    let h = Harness()
    h.connectedCall()
    h.mute(1, true)
    h.kit.acceptRequests = false
    h.log.clear()
    h.coordinator.muteChanged(false)
    XCTAssertEqual(h.log.lines, ["request mute1 false", "engine mute true"])
  }

  // ---- calls from the phone

  func testTheWaitingCallIsOverBeforeTheEmergencyNumberIsHandedOn() {
    let h = Harness()
    h.engine.placeErrors = [.notRegistered]
    var told: [SystemCallOutcome] = []
    h.coordinator.startFromSystem("201") { told.append($0) }
    h.coordinator.startFromSystem("112") { told.append($0) }
    XCTAssertEqual(told, [.failed(.notRegistered), .useDialler(emergencyNumber: "112")])
    XCTAssertEqual(h.clock.pending, 0)
  }

  // ---- merged calls on hold

  private func merged() -> Harness {
    let h = Harness(merging: true)
    h.connectedCall()
    h.push("p2")
    h.invite("b")
    h.hold(1, true)
    h.answer(2)
    h.coordinator.held(callId: "a", held: true)
    h.coordinator.connected(callId: "b")
    h.coordinator.merged(callIdA: "a", callIdB: "b")
    h.coordinator.held(callId: "a", held: false)
    h.kit.performRequests()
    h.log.clear()
    return h
  }

  private func bothHeld(_ h: Harness, _ held: Bool) {
    h.coordinator.held(callId: "a", held: held)
    h.coordinator.held(callId: "b", held: held)
  }

  /// Joining takes the held call off hold without a word to CallKit, but only
  /// that once.
  func testMergedCallsResumedInTheAppAreResumedInCallKit() {
    let h = merged()
    for _ in 1...2 {
      bothHeld(h, true)
      bothHeld(h, false)
      XCTAssertEqual(
        h.log.lines, ["request hold1 true", "request hold2 true", "request hold1 false", "request hold2 false"])
      h.kit.performRequests()
      XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("engine") })
      XCTAssertEqual(h.kit.requests, [])
      h.log.clear()
    }
  }

  func testMergedCallsHeldInCallKitAreResumedInTheApp() {
    let h = merged()
    h.hold(1, true)
    bothHeld(h, true)
    h.kit.performRequests()
    h.log.clear()
    bothHeld(h, false)
    XCTAssertEqual(h.log.lines, ["request hold1 false", "request hold2 false"])
  }

  func testAMergeFromCallKitIsResumedInTheAppToo() {
    let h = Harness(merging: true)
    h.connectedCall()
    h.push("p2")
    h.invite("b")
    h.hold(1, true)
    h.answer(2)
    h.coordinator.performGroup(Harness.id(1), with: Harness.id(2), h.log.done("group"))
    h.coordinator.merged(callIdA: "a", callIdB: "b")
    h.log.clear()
    h.coordinator.held(callId: "a", held: false)
    XCTAssertEqual(h.log.lines, ["request hold1 false"], "iOS leaves it on hold when it merges")
    h.kit.performRequests()
    bothHeld(h, true)
    h.kit.performRequests()
    h.log.clear()
    bothHeld(h, false)
    XCTAssertEqual(h.log.lines, ["request hold1 false", "request hold2 false"])
  }

  /// The engine says it is joining them, and then can't.
  func testACallResumedAfterAMergeThatFailedIsResumedInCallKit() {
    let h = Harness(merging: true)
    h.connectedCall()
    h.push("p2")
    h.invite("b")
    h.hold(1, true)
    h.answer(2)
    h.coordinator.merged(callIdA: "a", callIdB: "b")
    h.kit.performRequests()
    h.clock.advance(60)
    h.log.clear()
    h.coordinator.held(callId: "a", held: false)
    XCTAssertEqual(h.log.lines, ["request hold1 false"])
  }

  // ---- the line called

  func testThePrivateCallersLineIsShown() {
    let h = Harness()
    let caller = VpCallerDisplay(number: "anonymous", name: "Private (Sales)", line: "Sales")
    h.coordinator.incomingInvite(callId: "a", caller: caller, pushId: nil)
    XCTAssertEqual(h.kit.displays[Harness.id(1)], CallKitDisplay(handle: .text("Private"), name: "Private (Sales)"))
  }

  // ---- an INVITE that replaces a call

  /// Answering it ends the call it replaces, from inside the answer.
  func testAnsweringAReplacementEndsTheOldCall() {
    let h = Harness()
    h.connectedCall()
    h.mute(1, true)
    h.invite("b")
    h.engine.onAnswer = {
      h.coordinator.ended(callId: "a", reason: .remote)
      h.coordinator.connected(callId: $0)
    }
    h.log.clear()
    h.answer(2)
    XCTAssertEqual(
      h.log.lines, ["engine answer b", "ended 1 remoteEnded", "request mute2 true", "answer2 fulfilled"],
      "still muted, and CallKit is told")
  }

  // ---- an id we don't know

  func testAnInviteWithAnUnknownPushIdIsAnOrdinaryNewCall() {
    let h = Harness()
    h.push("p1")
    h.end(1)
    h.log.clear()
    h.invite("b", name: "Sam", push: "never-seen")
    XCTAssertEqual(h.log.lines, ["report 2 Sam"], "neither declined nor refused")
    h.answer(2)
    XCTAssertEqual(h.log.lines.suffix(2), ["engine answer b", "answer2 fulfilled"])
  }

  /// No header only means that nobody said.
  func testAnInviteWithNoHeaderStillJoinsItsPush() {
    let h = Harness()
    h.push("p1")
    h.log.clear()
    h.invite("a", name: "Mia")
    XCTAssertEqual(h.log.lines, ["update 1 Mia"])
    h.log.clear()
    h.push("p1")
    XCTAssertEqual(h.log.lines.prefix(2), ["report 1 Mia", "push done"])
  }
}
