import XCTest

@testable import VpCore

/// CallKit ends a call nobody answers 60.06 s after it was reported, with the same End
/// as a tap on Decline. That one rings out: no 486, or the caller hears busy.
@MainActor final class RingOutTests: XCTestCase {
  private let minute = 60.06

  /// By push, with its INVITE a second later.
  private func ringing(after wait: TimeInterval = 1) -> Harness {
    let h = Harness()
    h.push("p1")
    h.clock.advance(wait)
    h.invite("a", push: "p1")
    h.log.clear()
    return h
  }
  private func rangOut() -> Harness {
    let h = ringing()
    h.clock.advance(minute - 1)
    h.end(1)
    h.log.clear()
    return h
  }
  /// What the engine was told to send.
  private func sent(_ h: Harness) -> [String] {
    h.log.lines.filter { $0.hasPrefix("engine decline") || $0.hasPrefix("engine hangUp") || $0.hasPrefix("engine answer") }
  }

  // ---- which End it is

  func testCallKitsOwnEndSendsNothing() {
    let h = ringing()
    h.clock.advance(minute - 1)
    h.log.clear()
    h.end(1)
    XCTAssertEqual(h.log.lines, ["awake true", "engine quiet a", "end1 fulfilled"])
    XCTAssertTrue(h.coordinator.hasCalls, "it still rings, and our own screen shows it")
  }

  func testATapOnDeclineIsStillDeclined() {
    for (at, declines) in [(5.0, true), (30, true), (58, true), (59.4, true), (59.6, false), (64.9, false), (65, true), (90, true)] {
      let h = ringing()
      h.clock.advance(at - 1)
      h.end(1)
      XCTAssertEqual(sent(h), declines ? ["engine decline a"] : [], "at \(at) s")
      XCTAssertEqual(h.coordinator.hasCalls, !declines, "at \(at) s")
    }
  }

  /// The INVITE came nine seconds after the push, and CallKit counts from the push.
  func testTheMinuteStartsWithThePush() {
    let h = ringing(after: 9)
    h.clock.advance(minute - 9)
    h.end(1)
    XCTAssertEqual(sent(h), [])
    // A minute after the INVITE nobody but a person ends it.
    let late = ringing(after: 9)
    late.clock.advance(minute)
    late.end(1)
    XCTAssertEqual(sent(late), ["engine decline a"])
  }

  /// And with no push, or reported again for the INVITE's number, from that report.
  func testTheMinuteStartsWithTheReportThatCallKitTook() {
    let h = Harness()
    h.clock.advance(100)
    h.invite("a")
    h.clock.advance(minute)
    h.end(1)
    XCTAssertEqual(sent(h), [])

    let again = Harness()
    again.kit.refusal = .focus
    again.kit.holdReports = true
    again.push()
    again.clock.advance(8)
    again.invite("a")
    again.kit.refusal = nil
    again.kit.completeReports()
    again.kit.completeReports()
    again.clock.advance(minute - 8)
    again.end(2)
    XCTAssertEqual(sent(again), ["engine decline a"], "52 s after the second report: a person")
  }

  /// CallKit can't have let it ring for a minute.
  func testAnEndBeforeCallKitTookTheReportIsDeclined() {
    let h = Harness()
    h.kit.holdReports = true
    h.invite("a")
    h.clock.advance(minute)
    h.end(1)
    XCTAssertEqual(sent(h), ["engine decline a"])
  }

  // ---- no INVITE yet: other pushes have come in between, and kept it waiting

  private func waitingAMinute() -> Harness {
    let h = Harness()
    h.push("p1")
    for n in 2...8 {
      h.clock.advance(8)
      h.push("p\(n)")
    }
    h.clock.advance(minute - 56)
    h.log.clear()
    h.end(1)
    XCTAssertEqual(h.log.lines, ["end1 fulfilled"])
    XCTAssertFalse(h.coordinator.hasCalls)
    h.log.clear()
    return h
  }

  func testWithNoInviteItIsForgottenAndNobodyIsDeclined() {
    for push in [nil, "p1", "p8"] {
      let h = waitingAMinute()
      h.invite("a", push: push)
      XCTAssertEqual(sent(h), [], "nobody has said no")
      XCTAssertEqual(h.log.lines.first, "report 2 +61255501234", "a caller is there")
    }
  }

  /// That INVITE's push has been and gone, so the next push is another caller's.
  func testAfterThatTheNextPushIsAnotherCall() {
    let h = waitingAMinute()
    h.invite("a")
    h.answer(2)
    h.log.clear()
    h.push("p9")
    XCTAssertEqual(h.log.lines.prefix(2), ["report 3 Incoming call", "push done"])
  }

  func testWithNoInviteARepeatOfThePushDoesntRing() {
    let h = waitingAMinute()
    h.push("p1")
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("ended") }, ["ended 2 answeredElsewhere"])
    XCTAssertFalse(h.coordinator.hasCalls)
    h.clock.advance(100)
    XCTAssertEqual(h.clock.pending, 0)
  }

  // ---- not for a call that is answered, or ours

  func testAnAnswerOnItsWayEndsAsEver() {
    // Before the INVITE: kept until it comes.
    let held = Harness()
    held.push("p1")
    for n in 2...8 {
      held.clock.advance(8)
      held.push("p\(n)")
    }
    held.answer(1)
    held.clock.advance(minute - 56)
    held.log.clear()
    held.end(1)
    XCTAssertEqual(held.log.lines, ["answer1 failed", "end1 fulfilled"])
    held.log.clear()
    held.invite("a", push: "p1")
    XCTAssertEqual(sent(held), ["engine decline a"])

    // On iOS's screen, with the engine still connecting.
    let answered = ringing()
    answered.clock.advance(minute - 2)
    answered.answer(1)
    answered.clock.advance(1)
    answered.log.clear()
    answered.end(1)
    XCTAssertEqual(sent(answered), ["engine hangUp a"])

    // In our own, and CallKit is still being asked.
    let app = ringing()
    app.clock.advance(minute - 1)
    app.coordinator.connected(callId: "a")
    app.log.clear()
    app.end(1)
    XCTAssertEqual(sent(app), ["engine hangUp a"])
    XCTAssertFalse(app.coordinator.hasCalls)
  }

  func testALiveCallHungUpAfterAMinuteIsHungUp() {
    let h = Harness()
    h.connectedCall()
    h.clock.advance(minute)
    h.end(1)
    XCTAssertEqual(sent(h), ["engine hangUp a"])
    XCTAssertFalse(h.coordinator.hasCalls)
  }

  func testAnOutgoingCallHungUpAfterAMinuteIsHungUp() {
    for answered in [true, false] {
      let h = Harness()
      h.coordinator.outgoingStarted(callId: "a", number: "+61255501234")
      h.kit.performRequests()
      if answered { h.coordinator.connected(callId: "a") }
      h.clock.advance(minute)
      h.end(1)
      XCTAssertEqual(sent(h), ["engine hangUp a"])
      XCTAssertFalse(h.coordinator.hasCalls)
    }
  }

  // ---- what comes after

  func testTheCallersCancelLeavesNothing() {
    for reason in [VpEndReason.remote, .answeredElsewhere, .noAnswer] {
      let h = rangOut()
      h.coordinator.ended(callId: "a", reason: reason)
      XCTAssertEqual(h.log.lines, [], "CallKit has let it go")
      XCTAssertFalse(h.coordinator.hasCalls)
      h.clock.advance(100)
      XCTAssertEqual(h.clock.pending, 0)
    }
  }

  func testNothingRingsASecondTime() {
    let h = rangOut()
    h.invite("a", name: "Mia", push: "p1")
    XCTAssertEqual(h.log.lines, [], "the same INVITE")
    // iOS wants a report for every push. It is ended at once, under an id of its own.
    h.push("p1")
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("ended") }, ["ended 3 answeredElsewhere"])
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("ended") }, ["ended 4 remoteEnded"])
    XCTAssertFalse(h.coordinator.hasCalls)
    h.log.clear()
    h.push("p1")
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("ended") }, ["ended 5 answeredElsewhere"])
    XCTAssertFalse(h.coordinator.hasCalls)
  }

  /// CallKit is done with that id.
  func testAnotherWordOnTheOldIdDoesNothing() {
    let h = rangOut()
    h.end(1)
    h.answer(1)
    h.hold(1, true)
    XCTAssertEqual(h.log.lines, ["end1 fulfilled", "answer1 failed", "hold1 failed"])
    XCTAssertTrue(h.coordinator.hasCalls)
    h.coordinator.providerReset()
    XCTAssertTrue(h.coordinator.hasCalls)
  }

  func testAnotherCallStillRings() {
    let h = rangOut()
    h.push("p2")
    XCTAssertEqual(h.log.lines.first, "report 3 Incoming call")
    h.invite("b", push: "p2")
    h.log.clear()
    h.answer(3)
    XCTAssertEqual(sent(h), ["engine answer b"])
  }

  /// Our own screen still has it. Its Answer gets CallKit back, as after a Focus.
  func testOurOwnScreenCanStillAnswerIt() {
    let h = rangOut()
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.lines, ["request start3 +61255501234"])
    h.kit.performRequests()
    h.log.clear()
    h.end(3)
    XCTAssertEqual(sent(h), ["engine hangUp a"])
    XCTAssertFalse(h.coordinator.hasCalls)
  }

  func testDeclinedInOurOwnScreen() {
    let h = rangOut()
    h.coordinator.ended(callId: "a", reason: .declined)
    XCTAssertEqual(h.log.lines, [])
    XCTAssertFalse(h.coordinator.hasCalls)
  }

  func testTheEngineStopping() {
    for restarting in [true, false] {
      let h = rangOut()
      h.coordinator.engineStopped(restarting: restarting)
      XCTAssertEqual(h.log.lines, [])
      XCTAssertFalse(h.coordinator.hasCalls)
    }
  }

  // ---- the microphone

  func testTheMicrophoneIsOnAgainOnlyWhenItIsOver() {
    let h = ringing()
    h.coordinator.muteChanged(true)
    h.clock.advance(minute - 1)
    h.end(1)
    XCTAssertEqual(h.log.count("engine mute false"), 0)
    h.coordinator.ended(callId: "a", reason: .remote)
    XCTAssertEqual(h.log.count("engine mute false"), 1)
  }

  // ---- beside a live call, with the real engine

  private func beside(muted: Bool = false) throws -> (CallsTogether, CallsTogether.Leg, CallsTogether.Leg) {
    let phone = CallsTogether()
    let live = phone.up("201")
    phone.settle()
    if muted { phone.perform(.mute(try XCTUnwrap(phone.screen(live)).id, true)) }
    phone.clock.advance(100)
    let second = phone.invited("202")
    phone.clock.advance(minute)
    phone.endsInCallKit(try XCTUnwrap(phone.screen(second)))
    phone.settle()
    return (phone, live, second)
  }

  func testALiveCallBesideItIsUntouched() throws {
    for muted in [true, false] {
      let (phone, live, second) = try beside(muted: muted)
      XCTAssertEqual(second.did, [], "no answer of any kind")
      XCTAssertEqual(phone.story.filter { $0 == "quiet" }.count, 1)
      XCTAssertNil(phone.screen(second))
      XCTAssertEqual(phone.state(second), .incoming)
      func isUntouched(_ when: String) {
        XCTAssertEqual(phone.state(live), .connected, when)
        XCTAssertEqual(phone.screen(live)?.held, false, when)
        XCTAssertEqual(phone.screen(live)?.muted, muted, when)
        XCTAssertEqual(live.hearsUs, !muted, when)
        XCTAssertTrue(phone.isAudioActive, when)
      }
      isUntouched("while it rings out")
      phone.over(second)
      phone.settle()
      XCTAssertEqual(phone.state(second), .ended)
      isUntouched("once it is over")
      XCTAssertEqual(phone.screens.count, 1)
      XCTAssertEqual(phone.faults, [])
    }
  }

  func testAnsweredInTheAppBesideALiveCall() throws {
    let (phone, live, second) = try beside()
    try phone.calls.answer(try XCTUnwrap(phone.id(second)))
    phone.settle()
    XCTAssertEqual(second.did, ["accept"])
    XCTAssertEqual([phone.state(live), phone.state(second)], [.heldByMe, .connected])
    XCTAssertEqual([phone.screen(live)?.held, phone.screen(second)?.held], [true, false])
    XCTAssertTrue(second.hearsUs)
    XCTAssertFalse(live.hearsUs)
    XCTAssertTrue(phone.isAudioActive)
    XCTAssertEqual(phone.faults, [])
  }

  func testAnsweredInTheAppAlone() throws {
    let phone = CallsTogether()
    let leg = phone.invited("201")
    phone.clock.advance(minute)
    phone.endsInCallKit(try XCTUnwrap(phone.screen(leg)))
    XCTAssertEqual(leg.did, [])
    try phone.calls.answer(try XCTUnwrap(phone.id(leg)))
    phone.settle()
    XCTAssertTrue(leg.hearsUs)
    XCTAssertTrue(phone.isAudioActive, "CallKit has opened the session for it")
    XCTAssertEqual(phone.screens.count, 1)
    XCTAssertEqual(phone.faults, [])
  }
}
