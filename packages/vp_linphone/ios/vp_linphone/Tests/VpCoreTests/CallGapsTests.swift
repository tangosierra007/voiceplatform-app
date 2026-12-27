import XCTest

@testable import VpCore

/// Moments between two steps of a call that no other test looked into: each of
/// these lost, doubled or changed a call when the rule behind it was taken out
/// (tool/ios/mutate.py).
@MainActor final class CallGapsTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws { begin() }

  private func begin() {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    kit.host = host
    var n = 0
    calls = EngineCalls(
      host: host, scheduler: clock, clock: { [clock] in clock!.now },
      newId: {
        n += 1
        return "c\(n)"
      })
    calls.reporting = kit
    kit.calls = calls
    host.calls = calls
  }

  /// liblinphone's state callback, and then its next turn.
  private func go(_ leg: EngineFakeLeg, _ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
      clock.advance(0)
    }
  }

  private func up() -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived, .connected, .streamsRunning)
    leg.onState = { [unowned self, unowned leg] in calls.legChanged(leg, $0) }
    leg.forget()
    return leg
  }

  private var ends: [String] { host.events.filter { $0.state == .ended }.map(\.id) }

  // MARK: A call that waits for the registration

  /// The phone has registered, and the call goes out on liblinphone's next turn.
  private func registersWithACallWaiting() throws {
    host.isRegistered = false
    host.registrationMayCome = true
    XCTAssertEqual(try calls.place(number: "200", callerId: nil, waits: true), "c1")
    host.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
  }

  func testACallHungUpAsThePhoneRegistersIsNotPlaced() throws {
    for withCallKit in [true, false] {
      begin()
      if !withCallKit { calls.reporting = nil }
      try registersWithACallWaiting()
      try calls.hangUp("c1")
      clock.advance(30)
      XCTAssertEqual(host.invites, [], "CallKit \(withCallKit)")
      XCTAssertEqual(kit.told, [], "CallKit \(withCallKit)")
      XCTAssertEqual(ends, ["c1"])
    }
  }

  func testASecondTapAsThePhoneRegistersIsStillOneCall() throws {
    try registersWithACallWaiting()
    XCTAssertThrowsError(try calls.place(number: "201", callerId: nil, waits: true))
    clock.advance(0)
    XCTAssertEqual(host.invites, ["sip:200@democo.sip.example.com"])
    XCTAssertEqual(calls.state(of: "c1"), .dialling)
    XCTAssertEqual(Set(host.events.map(\.id)), ["c1"])
  }

  /// In the background the connection closes when no call is up. It must hear of a
  /// call that has no leg yet, and of its end.
  func testTheConnectionHearsOfACallThatWaitsAndOfItsEnd() throws {
    host.isRegistered = false
    host.registrationMayCome = true
    _ = try calls.place(number: "200", callerId: nil, waits: true)
    XCTAssertEqual(host.changes.last, true)
    clock.advance(EngineCalls.registrationWait)
    XCTAssertEqual(host.changes.last, false)

    host.isRegistered = true
    kit.accepts = false
    host.changes = []
    let id = try calls.place(number: "200", callerId: nil)
    XCTAssertEqual(host.changes.last, true)
    calls.startRefused(id)
    XCTAssertEqual(host.changes.last, false)
  }

  // MARK: CallKit first

  /// CallKit accepts the first call only after it has been given up.
  func testALateWordFromCallKitForOneCallDoesNotSendAnother() throws {
    kit.accepts = false
    let first = try calls.place(number: "200", callerId: nil)
    clock.advance(EngineCalls.callKitWait)
    let second = try calls.place(number: "201", callerId: nil)
    XCTAssertThrowsError(try calls.startCall(first))
    XCTAssertEqual(host.invites, [])
    var heard: [String] = []
    calls.whenSent(first) { heard.append("first \($0?.code ?? "sent")") }
    calls.whenSent(second) { heard.append("second \($0?.code ?? "sent")") }
    XCTAssertEqual(heard, ["first invalid_state"], "the second one isn't decided")
    try calls.startCall(second)
    XCTAssertEqual(host.invites, ["sip:201@democo.sip.example.com"])
    XCTAssertEqual(heard, ["first invalid_state", "second sent"])
  }

  /// liblinphone makes the call, reports its failure, and then says it made none.
  func testACallThatFailsInsideTheInviteEndsOnceForTheApp() throws {
    for givesLeg in [true, false] {
      let leg = EngineFakeLeg(incoming: false)
      host.onInvite = { [calls] in
        for s in [LpCallState.outgoingInit, .error] {
          leg.state = s
          calls!.legChanged(leg, s)
        }
        return givesLeg ? leg : nil
      }
      host.events = []
      let id = try calls.place(number: "200", callerId: nil)
      XCTAssertEqual(ends, [id], "a leg: \(givesLeg)")
      XCTAssertFalse(calls.hasLiveCall)
    }
  }

  // MARK: Hold and transfer

  /// Tapped again because nothing seems to happen. The transfer still goes.
  func testHoldTappedAgainLeavesTheTransferThatWaits() throws {
    let leg = up()
    try calls.hold("c1")
    try calls.transferBlind("c1", to: "201")
    try calls.hold("c1")
    XCTAssertEqual(host.failures, [])
    go(leg, .paused)
    XCTAssertEqual(leg.did, ["pause", "refer sip:201@democo.sip.example.com"])
  }

  /// The far end is changing the call, for example the way its sound goes, when the
  /// user transfers it. It goes as soon as that is done, not never.
  func testATransferWaitsForTheFarEndsOwnChange() throws {
    let leg = up()
    go(leg, .updatedByRemote)
    try calls.transferBlind("c1", to: "201")
    clock.advance(1)
    XCTAssertEqual(leg.did, [])
    go(leg, .streamsRunning)
    XCTAssertEqual(leg.did, ["refer sip:201@democo.sip.example.com"])
    clock.advance(EngineCalls.answerWait)
    XCTAssertEqual(host.failures, [])
  }

  func testAnAttendedTransferShowsAtOnceAndLeavesNothingWhenRefused() throws {
    let a = up()
    try calls.hold("c1")
    go(a, .paused)
    _ = up()
    try calls.transferAttended("c1", consultCallId: "c2")
    XCTAssertEqual(host.events.last?.id, "c1")
    XCTAssertEqual(host.events.last?.state, .transferring)
    calls.transferChanged(a, .error)
    XCTAssertEqual(host.events.last?.state, .heldByMe)
    // The far end hangs up later. That isn't the user's doing.
    a.ending = EngineCallEnding(logStatus: .success)
    go(a, .end)
    XCTAssertEqual(host.events.last?.endReason, .remote)
  }

  /// The user taps Resume, then Transfer. The far end refuses the resume: the user
  /// hears of that, whatever becomes of the transfer.
  func testAResumeRefusedWhileATransferWaitsIsSaid() throws {
    let a = up()
    try calls.hold("c1")
    go(a, .paused)
    try calls.resume("c1")
    try calls.transferBlind("c1", to: "201")
    go(a, .paused)
    XCTAssertEqual(host.failures, ["c1 resume"])
    XCTAssertEqual(a.did.last, "refer sip:201@democo.sip.example.com")
  }

  func testARefusedMergeLeavesTheLiveCallHeard() throws {
    let a = up()
    try calls.hold("c1")
    go(a, .paused)
    let b = up()
    host.mergeRefused = true
    XCTAssertThrowsError(try calls.merge("c1", "c2"))
    XCTAssertTrue(a.microphoneMuted)
    XCTAssertFalse(b.microphoneMuted)
    XCTAssertEqual(calls.state(of: "c2"), .connected)
  }

  /// The far end is changing the call when the user taps Hold, and then liblinphone
  /// won't. The user has seen "on hold", so it has to be taken back, once.
  func testAHoldThatWaitedAndIsRefusedIsSaidOnceAndCanBeTriedAgain() throws {
    let leg = up()
    go(leg, .updatedByRemote)
    try calls.hold("c1")
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    leg.refuses = ["pause"]
    go(leg, .streamsRunning)
    XCTAssertEqual(host.failures, ["c1 hold"])
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    XCTAssertFalse(leg.microphoneMuted, "a call shown as live is heard")

    go(leg, .updatedByRemote, .streamsRunning)
    clock.advance(60)
    XCTAssertEqual(host.failures, ["c1 hold"])
    XCTAssertEqual(leg.did, ["pause"], "not asked for again by itself")
    leg.refuses = []
    try calls.hold("c1")
    go(leg, .paused)
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
  }

  func testAResumeThatWaitedAndIsRefusedStaysOnHoldAndCanBeTriedAgain() throws {
    let a = up()
    try calls.hold("c1")
    go(a, .paused)
    let b = up()
    go(b, .updatedByRemote)
    a.forget()
    a.refuses = ["resume"]
    try calls.resume("c1")
    XCTAssertEqual(a.did, [], "the other one can't give up the sound yet")
    go(b, .streamsRunning)
    XCTAssertEqual(host.failures, ["c1 resume"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertTrue(a.microphoneMuted)

    go(b, .updatedByRemote, .streamsRunning)
    clock.advance(60)
    XCTAssertEqual(host.failures, ["c1 resume"])
    XCTAssertEqual(a.did, ["resume"], "not asked for again by itself")
    a.refuses = []
    try calls.resume("c1")
    go(a, .streamsRunning)
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    XCTAssertFalse(a.microphoneMuted)
  }

  /// A merge on hold loses one call, and the other's far end refuses the hold again
  /// and again. The user hears of it, and the far end isn't asked for ever.
  func testAHoldLeftFromAMergeIsNotAskedForEver() throws {
    let (a, b) = (up(), up())
    let conference = EngineFakeConference()
    (a.conference, b.conference) = (conference, conference)
    try calls.hold("c1")
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    (a.conference, b.conference) = (nil, nil)
    go(b, .end, .released)
    for _ in 0..<5 where a.state == .pausing { go(a, .streamsRunning) }
    XCTAssertEqual(a.did.filter { $0 == "pause" }.count, 2)
    XCTAssertEqual(host.failures, ["c1 hold"])
  }

  /// One far end holds us when the user puts the merge on hold. Resumed with the
  /// merge, that one is on hold by its far end again, and no longer by us.
  func testAMergeOnHoldIncludesACallItsFarEndHolds() throws {
    let (a, b) = (up(), up())
    let conference = EngineFakeConference()
    (a.conference, b.conference) = (conference, conference)
    go(b, .updatedByRemote, .pausedByRemote)
    XCTAssertEqual(calls.state(of: "c2"), .heldByRemote)
    kit.told = []
    try calls.hold("c1")
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertEqual(calls.state(of: "c2"), .heldByMe)
    XCTAssertEqual(kit.told, ["held c1 true", "held c2 true"])
    try calls.resume("c1")
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    XCTAssertEqual(calls.state(of: "c2"), .heldByRemote)
  }

  // MARK: The end

  /// The engine stops (a sign-out, or the phone removed from the account) in the
  /// second between the answer and the sound, when the app still shows the call as
  /// ringing.
  func testTheEngineStopsBetweenTheAnswerAndTheSound() {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived)
    leg.encryption = .none
    go(leg, .connected)
    XCTAssertEqual(host.events.last?.state, .incoming, "not shown yet")
    calls.engineStopped()
    XCTAssertEqual(ends, ["c1"])
    XCTAssertFalse(calls.hasLiveCall)
    XCTAssertFalse(calls.hasLegs)
    clock.advance(60)
    XCTAssertEqual(ends, ["c1"], "once")
    XCTAssertEqual(clock.pending, 0)
  }

  /// The look for redirects is for a call that nobody has answered. Later the
  /// address can change for good reasons, a transfer at the far end for one.
  func testACallThatIsUpIsNotEndedForItsNewAddress() throws {
    let leg = EngineFakeLeg(incoming: false)
    host.onInvite = { leg }
    _ = try calls.place(number: "200", callerId: nil)
    go(leg, .outgoingProgress, .outgoingRinging, .connected, .streamsRunning)
    leg.followedRedirect = true
    leg.remoteUser = "201"
    calls.checkForRedirects()
    go(leg, .updatedByRemote, .streamsRunning)
    clock.advance(5)
    XCTAssertEqual(leg.did, [])
    XCTAssertEqual(calls.state(of: "c1"), .connected)
  }

  // MARK: Emergency numbers

  /// Before "another call is starting", the wrong caller ID and the forced update,
  /// each of which would tell the user something else.
  func testAnEmergencyNumberComesBeforeWhateverElseIsWrongWithTheCall() throws {
    kit.accepts = false
    _ = try calls.place(number: "200", callerId: nil)
    calls.refuseNewCalls(true)
    for number in ["000", "112", "106"] {
      XCTAssertThrowsError(try calls.place(number: number, callerId: "not a caller ID", waits: true)) {
        XCTAssertEqual($0 as? VpEngineError, .emergencyUseDialler)
      }
    }
    XCTAssertEqual(host.invites, [])
  }

  /// Going to the phone's dialler drops what waits, and not the call that is up.
  func testTheDiallerLeavesALiveCallAsItIs() throws {
    let leg = up()
    calls.cancelWaiting()
    clock.advance(1)
    XCTAssertEqual(leg.did, [])
    XCTAssertFalse(leg.microphoneMuted)
    XCTAssertEqual(calls.state(of: "c1"), .connected)
  }
}

/// The same, on CallKit's side.
@MainActor final class CallKitGapsTests: XCTestCase {
  /// Answered on iOS's screen before its INVITE, a call is one like any other once
  /// it is up. Opening the phone's dialler for an emergency number drops only an
  /// answer that still waits.
  func testTheDiallerLeavesACallThatWasAnsweredBeforeItsInvite() {
    let h = Harness()
    h.push()
    h.answer(1)
    h.invite("a", push: "p1")
    h.coordinator.connected(callId: "a")
    h.log.clear()
    h.coordinator.cancelWaitingCall()
    XCTAssertEqual(h.log.lines, [])
    XCTAssertTrue(h.coordinator.hasCalls)
    h.hold(1, true)
    XCTAssertEqual(h.log.lines, ["engine hold a true", "hold1 fulfilled"], "still ours")
  }

  /// Tapped again after a merge that failed, the merge shows on iOS's screen too.
  func testAMergeTriedAgainIsShownByCallKit() {
    let h = Harness(merging: true)
    h.connectedCall()
    h.hold(1, true)
    h.connectedCall("b", push: "p2", n: 2)
    h.coordinator.merged(callIdA: "a", callIdB: "b")
    h.coordinator.mergeFailed(callIdA: "a", callIdB: "b")
    h.kit.performRequests()
    h.log.clear()
    h.coordinator.merged(callIdA: "a", callIdB: "b")
    XCTAssertEqual(h.log.lines, ["request group2 1"])
  }

  /// CallKit refuses our mute or hold once and takes it the second time. From then
  /// on the buttons on iOS's screen are the user's again: an unmute that is lost
  /// there leaves the user talking to nobody.
  func testAfterARefusedRequestTheUsersNextTapCounts() {
    let h = Harness()
    h.connectedCall()
    h.kit.acceptRequests = false
    h.coordinator.muteChanged(true)
    h.kit.acceptRequests = true
    h.coordinator.muteChanged(true)
    h.kit.performRequests()
    h.log.clear()
    h.mute(1, false)
    XCTAssertEqual(h.log.lines, ["engine mute false", "mute1 fulfilled"])

    h.kit.acceptRequests = false
    h.coordinator.held(callId: "a", held: true)
    h.kit.acceptRequests = true
    h.coordinator.held(callId: "a", held: true)
    h.kit.performRequests()
    h.log.clear()
    h.hold(1, false)
    XCTAssertEqual(h.log.lines, ["engine hold a false", "hold1 fulfilled"])
  }

  /// The engine is woken once for a call from Siri or a car. Each wake can throw
  /// away the registration that is on its way, and then none would ever come.
  func testACallFromTheCarWakesTheEngineOnce() {
    let h = Harness()
    h.engine.placeErrors = Array(repeating: .notRegistered, count: 6)
    var told: [SystemCallOutcome] = []
    h.coordinator.startFromSystem("+61255501234") { told.append($0) }
    h.clock.advance(5)
    XCTAssertEqual(h.log.count("engine wake -"), 1)
    XCTAssertEqual(told, [.placed(callId: "out")])
  }

  /// Placed, it is over for whoever asked: neither the next one nor an emergency
  /// number makes a failure of it.
  func testACallFromTheCarIsToldOnce() {
    let h = Harness()
    var told: [SystemCallOutcome] = []
    h.coordinator.startFromSystem("+61255501234") { told.append($0) }
    h.kit.performRequests()
    h.coordinator.ended(callId: "out", reason: .remote)
    h.coordinator.startFromSystem("+61355501234") { _ in }
    h.coordinator.cancelWaitingCall()
    XCTAssertEqual(told, [.placed(callId: "out")])
  }

  /// A phone whose clock is five minutes fast takes every push for an old one. With
  /// the app open the INVITE comes first, and shows that it isn't: the next call
  /// rings from its push.
  func testAWrongClockIsLearnedFromACallThatBeatItsPush() {
    for named in [true, false] {
      let h = Harness()
      h.clock.error = 300
      h.invite("a", push: named ? "p1" : nil)
      h.push("p1", sentAt: h.clock.realDate)
      h.coordinator.ended(callId: "a", reason: .remote)
      h.clock.advance(120)
      h.log.clear()
      h.push("p2", sentAt: h.clock.realDate)
      XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("ended") }, [], "the INVITE named it: \(named)")
      XCTAssertTrue(h.coordinator.hasCalls)
    }
  }
}
