import XCTest

@testable import VpCore

/// CallKit ends a call nobody answers 60.06 s after it was reported, with the same End
/// as a tap on Decline. That one is a missed call here, and rings on for the caller: no
/// 486, or they hear busy.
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
    XCTAssertEqual(h.log.lines, ["engine rang out a", "end1 fulfilled"])
    XCTAssertFalse(h.coordinator.hasCalls)
    h.clock.advance(100)
    XCTAssertEqual(h.clock.pending, 0)
  }

  func testATapOnDeclineIsStillDeclined() {
    for (at, declines) in [(5.0, true), (30, true), (58, true), (59.4, true), (59.6, false), (64.9, false), (65, true), (90, true)] {
      let h = ringing()
      h.clock.advance(at - 1)
      h.end(1)
      XCTAssertEqual(sent(h), declines ? ["engine decline a"] : [], "at \(at) s")
      XCTAssertEqual(h.log.count("engine rang out a"), declines ? 0 : 1, "at \(at) s")
      XCTAssertFalse(h.coordinator.hasCalls)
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

  func testARepeatOfItsPushDoesntRing() {
    let h = rangOut()
    // iOS wants a report for every push. It is ended at once, under an id of its own.
    h.push("p1")
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("ended") }, ["ended 2 answeredElsewhere"])
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("ended") }, ["ended 3 remoteEnded"])
    h.log.clear()
    h.push("p1")
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("ended") }, ["ended 4 answeredElsewhere"])
    XCTAssertFalse(h.coordinator.hasCalls)
  }

  /// CallKit is done with that id.
  func testAnotherWordOnTheOldIdDoesNothing() {
    let h = rangOut()
    h.end(1)
    h.answer(1)
    h.hold(1, true)
    h.coordinator.ended(callId: "a", reason: .remote)
    XCTAssertEqual(h.log.lines, ["end1 fulfilled", "answer1 failed", "hold1 failed"])
  }

  func testAnotherCallStillRings() {
    let h = rangOut()
    h.push("p2")
    XCTAssertEqual(h.log.lines.first, "report 2 Incoming call")
    h.invite("b", push: "p2")
    h.log.clear()
    h.answer(2)
    XCTAssertEqual(sent(h), ["engine answer b"])
  }

  /// The engine says that it is being answered.
  func testAnEngineThatWontLetItRingOutEndsItAsEver() {
    let h = ringing()
    h.engine.wontRingOut = true
    h.clock.advance(minute - 1)
    h.end(1)
    XCTAssertEqual(sent(h), ["engine decline a"])
    XCTAssertFalse(h.coordinator.hasCalls)
  }

  // ---- with the real engine: over for the app at once, and still ringing outside

  /// One call, which has rung out.
  private func alone(push: String? = nil) throws -> (CallsTogether, CallsTogether.Leg, String) {
    let phone = CallsTogether()
    let leg = phone.invited("202", push: push)
    leg.sipCallId = "one"
    let id = try XCTUnwrap(phone.id(leg))
    phone.minuteIsUp(try XCTUnwrap(phone.screen(leg)))
    XCTAssertEqual(leg.state, .incomingReceived)
    return (phone, leg, id)
  }

  /// The same as for a caller who hangs up: that is what makes it a missed call.
  func testTheAppHearsOfItOnceAsOfACancel() throws {
    let cancelled = CallsTogether()
    let other = cancelled.invited("202")
    cancelled.over(other)
    let asEver = try XCTUnwrap(cancelled.shown.values.first)

    let (phone, leg, id) = try alone()
    func isMissed(_ when: String) {
      XCTAssertEqual(phone.shown[id]?.state, .ended, when)
      XCTAssertEqual(phone.shown[id]?.endReason, asEver.endReason, when)
      XCTAssertNil(phone.shown[id]?.connectedAt, when)
      XCTAssertEqual(phone.ends, [id: 1], when)
      XCTAssertEqual(leg.did, [], when)
      XCTAssertFalse(phone.coordinator.hasCalls, when)
      XCTAssertEqual(phone.faults, [], when)
    }
    isMissed("at once")
    phone.clock.advance(19)
    phone.over(leg)
    phone.turn()
    isMissed("after the CANCEL")
    phone.clock.advance(60)
    XCTAssertEqual(phone.clock.pending, 0)
  }

  /// The edge has given up on the phone by then. The CANCEL was lost, or isn't coming.
  func testAfterTwentySecondsItGets480Once() throws {
    let (phone, leg, _) = try alone()
    phone.clock.advance(19.9)
    XCTAssertEqual(leg.did, [])
    phone.clock.advance(0.1)
    XCTAssertEqual(leg.did, ["480"])
    phone.turn()
    phone.clock.advance(700)
    XCTAssertEqual(leg.did, ["480"])
    XCTAssertTrue(phone.legs.isEmpty)
    XCTAssertEqual(phone.ends.values.reduce(0, +), 1)
    XCTAssertEqual(phone.clock.pending, 0)
    XCTAssertEqual(phone.faults, [])
  }

  func testNo480ForOneThatTheCallerOrTheEngineHasEnded() throws {
    let (phone, leg, _) = try alone()
    phone.over(leg)
    phone.clock.advance(30)
    XCTAssertEqual(leg.did, [])
    let (stopping, refused, _) = try alone()
    stopping.calls.refuseRinging()
    stopping.clock.advance(30)
    XCTAssertEqual(refused.did, ["480"])
    let (new, old, _) = try alone()
    new.newCore(restarting: true)
    new.clock.advance(30)
    XCTAssertEqual(old.did, [])
  }

  /// liblinphone looks for another call that rings whenever one stops ringing, and
  /// beeps for that during a call. It would find the hidden one.
  func testItNeverBeepsInTheCallsThatFollow() throws {
    for how in ["answered", "gone", "declined"] {
      let (phone, leg, _) = try alone()
      _ = phone.up("203")
      phone.settle()
      let next = phone.invited("204")
      XCTAssertTrue(phone.isBeeping, "for one that rings on the screen")
      switch how {
      case "answered": phone.perform(.answer(try XCTUnwrap(phone.screen(next)).id))
      case "gone": phone.over(next)
      default: phone.endsInCallKit(try XCTUnwrap(phone.screen(next)))
      }
      phone.settle()
      XCTAssertFalse(phone.isBeeping, how)
      XCTAssertTrue(leg.isRinging)
      XCTAssertEqual(phone.faults, [])
    }
  }

  func testTheBeepStopsWhenItRingsOutBesideACall() throws {
    let phone = CallsTogether()
    _ = phone.up("201")
    phone.settle()
    let leg = phone.invited("202")
    leg.sipCallId = "one"
    XCTAssertTrue(phone.isBeeping)
    phone.minuteIsUp(try XCTUnwrap(phone.screen(leg)))
    XCTAssertFalse(phone.isBeeping)
    // Nor for another INVITE of it.
    let again = CallsTogether.Leg(phone, incoming: true, number: "202")
    again.sipCallId = "one"
    again.go(.incomingReceived)
    XCTAssertFalse(again.hasTone)
    XCTAssertFalse(phone.isBeeping)
  }

  func testItCountsForNothing() throws {
    let (phone, _, _) = try alone()
    XCTAssertFalse(phone.calls.hasLiveCall)
    XCTAssertFalse(phone.calls.hasDialledCall)
    XCTAssertFalse(phone.calls.hasLegs)
    XCTAssertFalse(phone.calls.onlyRings)
    XCTAssertTrue(phone.calls.liveStates.isEmpty)
    XCTAssertFalse(phone.isAudioActive)
    // The app comes to the front, and is told again of every call there is.
    phone.calls.sync()
    XCTAssertEqual(phone.ends.values.reduce(0, +), 1)
  }

  func testNothingCanBeDoneToIt() throws {
    let (phone, leg, id) = try alone()
    XCTAssertThrowsError(try phone.calls.answer(id))
    XCTAssertThrowsError(try phone.calls.decline(id))
    XCTAssertThrowsError(try phone.calls.toVoicemail(id, voicemailUser: "300"))
    XCTAssertThrowsError(try phone.calls.hangUp(id))
    XCTAssertThrowsError(try phone.calls.hold(id))
    XCTAssertThrowsError(try phone.calls.ringOut(id))
    phone.settle()
    XCTAssertEqual(leg.did, [])
  }

  func testNewCallsInAndOutAsIfItWasntThere() throws {
    let (phone, leg, _) = try alone()
    let new = phone.up("203")
    phone.settle()
    XCTAssertTrue(new.hearsUs)
    _ = try phone.place("204", waits: false)
    phone.settle()
    let dialled = try XCTUnwrap(phone.legs.last)
    while !dialled.canBeHeld { phone.answers(dialled) }
    phone.settle()
    XCTAssertEqual(phone.shown.values.filter { $0.state != .ended }.count, 2)
    let ids = try [new, dialled].map { try XCTUnwrap(phone.id($0)) }
    try phone.calls.merge(ids[0], ids[1])
    phone.settle()
    XCTAssertEqual(new.merged, .joined)
    XCTAssertNil(leg.conference)
    try phone.calls.hangUp(ids[0])
    try phone.calls.hangUp(ids[1])
    phone.settle()
    XCTAssertEqual(leg.did, [])
    XCTAssertTrue(phone.screens.isEmpty)
    XCTAssertEqual(phone.faults, [])
  }

  func testAnotherInviteOfItGetsNoAnswerEither() throws {
    let (phone, leg, _) = try alone()
    let again = CallsTogether.Leg(phone, incoming: true, number: "202")
    again.sipCallId = "one"
    again.go(.incomingReceived)
    phone.turn()
    XCTAssertEqual(again.did, [])
    XCTAssertTrue(phone.screens.isEmpty)
    XCTAssertFalse(phone.calls.hasLiveCall)
    phone.over(leg)
    phone.over(again)
    again.go(.released)
    phone.turn()
    // Now that it is over: 486 for that one, as for any call that has been settled.
    let late = CallsTogether.Leg(phone, incoming: true, number: "202")
    late.sipCallId = "one"
    late.go(.incomingReceived)
    phone.turn()
    XCTAssertEqual(late.did, ["486"])
    XCTAssertTrue(phone.screens.isEmpty)
    XCTAssertEqual(phone.shown.count, 1)
  }

  func testARepeatOfItsPushWithTheRealEngine() throws {
    let (phone, _, _) = try alone(push: "p1")
    phone.coordinator.pushArrived(.incomingCall(pushId: "p1", sentAt: nil)) {}
    phone.settle()
    XCTAssertTrue(phone.screens.isEmpty)
    XCTAssertFalse(phone.coordinator.hasCalls)
  }

  /// liblinphone ends what rings with a 603 as it stops, and that would stop the
  /// user's other phones.
  func testAnEngineThatStopsSends480First() throws {
    let (phone, leg, _) = try alone()
    XCTAssertTrue(phone.calls.refuseRinging())
    XCTAssertEqual(leg.did, ["480"])
    XCTAssertFalse(phone.calls.refusalsAreOut)
    XCTAssertFalse(phone.calls.refuseRinging(), "once")
    phone.turn()
    XCTAssertTrue(phone.calls.refusalsAreOut)
    XCTAssertEqual(phone.ends.values.reduce(0, +), 1)
  }

  func testAnAppThatIsEndingLeavesItRinging() throws {
    let (phone, leg, _) = try alone()
    phone.calls.endAll()
    XCTAssertEqual(leg.did, [])
  }

  func testANewCoreHasNothingOfIt() throws {
    let (phone, leg, _) = try alone()
    phone.newCore(restarting: true)
    XCTAssertFalse(phone.calls.refuseRinging())
    XCTAssertEqual(leg.did, [])
    XCTAssertEqual(phone.ends.values.reduce(0, +), 1)
  }

  func testTheNextCallStartsWithTheMicrophoneOn() throws {
    let phone = CallsTogether()
    let leg = phone.invited("202")
    try phone.calls.setMuted(true)
    phone.minuteIsUp(try XCTUnwrap(phone.screen(leg)))
    XCTAssertFalse(phone.isMuted)
  }

  // ---- beside a live call

  func testALiveCallBesideItIsUntouched() throws {
    for muted in [true, false] {
      let phone = CallsTogether()
      let live = phone.up("201")
      phone.settle()
      if muted { phone.perform(.mute(try XCTUnwrap(phone.screen(live)).id, true)) }
      let second = phone.invited("202")
      phone.minuteIsUp(try XCTUnwrap(phone.screen(second)))
      phone.settle()
      func isUntouched(_ when: String) {
        XCTAssertEqual(phone.state(second), .ended, when)
        XCTAssertEqual(second.did, [], when)
        XCTAssertEqual(phone.state(live), .connected, when)
        XCTAssertEqual(phone.screens.count, 1, when)
        XCTAssertEqual(phone.screen(live)?.held, false, when)
        XCTAssertEqual(phone.screen(live)?.muted, muted, when)
        XCTAssertEqual(live.hearsUs, !muted, when)
        XCTAssertTrue(phone.isAudioActive, when)
        XCTAssertEqual(phone.faults, [], when)
      }
      isUntouched("while it rings out")
      phone.over(second)
      phone.settle()
      isUntouched("once it is over")
    }
  }

  /// Tapped in the app just before the minute was up, while another call still had the
  /// sound: declined, as before this rule. iOS has no call left to give it sound with.
  func testAnAnswerThatStillWaitsForTheSoundIsDeclined() throws {
    let phone = CallsTogether()
    let live = phone.up("201")
    phone.settle()
    let second = phone.invited("202")
    phone.clock.advance(59)
    let id = try XCTUnwrap(phone.id(live))
    try phone.calls.hold(id)
    phone.settle()
    try phone.calls.resume(id)
    try phone.calls.answer(try XCTUnwrap(phone.id(second)))
    XCTAssertEqual(second.did, [], "it waits")
    phone.minuteIsUp(try XCTUnwrap(phone.screen(second)))
    XCTAssertEqual(second.did, ["486"])
    XCTAssertEqual(phone.shown.values.first { $0.number == "202" }?.endReason, .declined)
    phone.settle()
    XCTAssertEqual(phone.state(live), .heldByMe, "for the answer, and the person can resume it")
    XCTAssertEqual(phone.faults, [])
  }
}
