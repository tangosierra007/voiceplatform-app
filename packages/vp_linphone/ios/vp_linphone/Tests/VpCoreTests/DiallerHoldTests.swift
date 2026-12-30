import XCTest

@testable import VpCore

/// While the phone's dialler has the line, iOS isn't asked to take a call of ours off
/// hold or to answer one. A call that comes back by itself is on hold in the app too,
/// and the person's own Resume brings it back.
@MainActor final class DiallerHoldTests: XCTestCase {
  private typealias Leg = CallsTogether.Leg

  private func two() -> (CallsTogether, Leg, Leg) {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    return (phone, a, b)
  }
  private func id(_ phone: CallsTogether, _ leg: Leg) throws -> String { try XCTUnwrap(phone.id(leg)) }

  /// On hold wherever one looks, and nobody hears us.
  private func isOnHold(_ phone: CallsTogether, _ leg: Leg, _ what: String = "", line: UInt = #line) {
    XCTAssertEqual(phone.state(leg), .heldByMe, what, line: line)
    XCTAssertEqual(phone.screen(leg)?.held, true, what, line: line)
    XCTAssertFalse(leg.hearsUs, what, line: line)
    XCTAssertEqual(phone.faults, [], what, line: line)
  }

  /// The person taps Resume, and it is a call like any other: on hold and back again.
  private func resumes(_ phone: CallsTogether, _ leg: Leg, _ what: String = "", line: UInt = #line) throws {
    phone.emergency = false
    let it = try id(phone, leg)
    for _ in 0..<2 {
      try phone.calls.resume(it)
      phone.settle()
      XCTAssertEqual(phone.state(leg), .connected, what, line: line)
      XCTAssertEqual(phone.screen(leg)?.held, false, what, line: line)
      XCTAssertTrue(leg.hearsUs, what, line: line)
      XCTAssertTrue(phone.isAudioActive, what, line: line)
      try phone.calls.hold(it)
      phone.settle()
      isOnHold(phone, leg, what, line: line)
      XCTAssertEqual(leg.state, .paused, what, line: line)
    }
    XCTAssertEqual(phone.faults, [], what, line: line)
  }

  /// Merged in the app, and the other caller goes before or after this one is back.
  /// `performed`: iOS has done the merge by then.
  func testAMerge() throws {
    for performed in [false, true] {
      for otherGoesFirst in [false, true] {
        for resumesOnScreen in [false, true] {
          let what = "performed \(performed), the other goes first \(otherGoesFirst), on iOS's screen \(resumesOnScreen)"
          let (phone, a, b) = two()
          try phone.calls.merge(try id(phone, a), try id(phone, b))
          if performed { phone.performOne() }
          if !otherGoesFirst { phone.answers(a) }
          let asked = phone.resumesAsked
          phone.opensDiallerForEmergency()
          phone.over(b)
          phone.turn()
          if otherGoesFirst { phone.answers(a) }
          phone.turn()
          XCTAssertEqual(phone.resumesAsked, asked, what)
          if asked > 0 {
            // Asked before the dialler opened: iOS does that one, and no more.
            phone.settle()
            XCTAssertEqual(phone.resumesAsked, asked, what)
            XCTAssertEqual(phone.faults, [], what)
            continue
          }
          XCTAssertEqual(phone.state(a), .heldByMe, "at once: \(what)")
          phone.settle()
          isOnHold(phone, a, what)
          XCTAssertEqual(a.state, .paused, "for its far end too: \(what)")
          if resumesOnScreen {
            phone.emergency = false
            phone.perform(.hold(try XCTUnwrap(phone.screen(a)).id, false))
            phone.settle()
            XCTAssertTrue(a.hearsUs, what)
            XCTAssertEqual(phone.state(a), .connected, what)
            XCTAssertEqual(phone.faults, [], what)
          } else {
            try resumes(phone, a, what)
          }
        }
      }
    }
  }

  /// iOS never performs the merge, and both go on: they have their sound together, and
  /// nothing is asked. The one that is left alone is on hold.
  func testAMergeThatIOSNeverPerforms() throws {
    let (phone, a, b) = two()
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.answers(a)
    phone.opensDiallerForEmergency()
    phone.clock.advance(CallCoordinator.joinTimeout + 1)
    phone.turn()
    XCTAssertEqual(phone.resumesAsked, 0)
    XCTAssertTrue(a.hearsUs && b.hearsUs)
    phone.over(b)
    phone.turn()
    XCTAssertEqual(phone.state(a), .heldByMe)
    phone.settle()
    isOnHold(phone, a)
    try resumes(phone, a)
  }

  /// iOS holds ours, and its far end says no: at once, after a while, and once or twice.
  func testAHoldThatIsRefused() throws {
    for waits in [0.0, 12] {
      for saysNoTwice in [false, true] {
        let what = "after \(waits) s, twice \(saysNoTwice)"
        let phone = CallsTogether()
        let a = phone.up("201")
        phone.settle()
        phone.opensDiallerForEmergency()
        let asked = phone.resumesAsked
        phone.perform(.hold(try XCTUnwrap(phone.screen(a)).id, true))
        phone.onEmit = { XCTAssertEqual($0, .heldByMe, "not live for a moment: \(what)") }
        phone.clock.advance(waits)
        phone.answers(a, false)
        XCTAssertEqual(phone.state(a), .heldByMe, what)
        XCTAssertFalse(a.hearsUs, what)
        XCTAssertEqual(a.state, .pausing, "asked once more: \(what)")
        phone.answers(a, !saysNoTwice)
        phone.settle()
        phone.clock.advance(60)
        phone.turn()
        XCTAssertEqual(phone.resumesAsked, asked, what)
        isOnHold(phone, a, what)
        XCTAssertEqual(a.state, saysNoTwice ? .streamsRunning : .paused, what)
        XCTAssertEqual(a.did.filter { $0 == "pause" }.count, 2, "and no more: \(what)")
        XCTAssertFalse(a.did.contains("restoreSound"), what)
        XCTAssertEqual(phone.failures, [], "it is on hold, so nothing failed: \(what)")
        phone.onEmit = nil
        try resumes(phone, a, what)
      }
    }
  }

  /// The person's own Hold, still on its way as the dialler opens.
  func testTheirOwnHoldThatIsRefused() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    try phone.calls.hold(try id(phone, a))
    phone.opensDiallerForEmergency()
    phone.answers(a, false)
    phone.answers(a, false)
    phone.settle()
    XCTAssertEqual(phone.resumesAsked, 0)
    isOnHold(phone, a)
    try resumes(phone, a)
  }

  /// Without the dialler a refused hold is said, and the call goes on as before.
  func testWithoutTheDiallerNothingChanges() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    phone.perform(.hold(try XCTUnwrap(phone.screen(a)).id, true))
    phone.answers(a, false)
    phone.settle()
    XCTAssertEqual(phone.state(a), .connected)
    XCTAssertEqual(phone.failures, ["\(try id(phone, a)) hold"])
    XCTAssertEqual(phone.resumesAsked, 1)
    XCTAssertTrue(a.hearsUs)
  }

  /// Resumed while another call is live: that one goes on hold, and only one is heard.
  func testResumeBesideAnotherCall() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    phone.opensDiallerForEmergency()
    phone.perform(.hold(try XCTUnwrap(phone.screen(a)).id, true))
    phone.answers(a, false)
    phone.answers(a, false)
    phone.emergency = false
    let b = phone.up("202")
    phone.settle()
    XCTAssertTrue(b.hearsUs)
    isOnHold(phone, a)
    try phone.calls.resume(try id(phone, a))
    XCTAssertFalse(b.hearsUs, "at once")
    phone.settle()
    XCTAssertTrue(a.hearsUs)
    isOnHold(phone, b)
    // And merged by the person, both are live.
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.settle()
    XCTAssertTrue(a.hearsUs && b.hearsUs)
    XCTAssertEqual(phone.faults, [])
  }

  /// Its far end won't take the hold of the call that came after it either, so
  /// liblinphone has both live: one tap on Resume, and only that one hears us.
  func testResumeWhenLiblinphoneHasBothLive() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    phone.opensDiallerForEmergency()
    phone.perform(.hold(try XCTUnwrap(phone.screen(a)).id, true))
    phone.answers(a, false)
    phone.answers(a, false)
    phone.emergency = false
    let b = phone.up("202")
    for _ in 0..<3 where a.state == .pausing { phone.answers(a, false) }
    XCTAssertEqual([a.state, b.state], [.streamsRunning, .streamsRunning])
    isOnHold(phone, a)
    try phone.calls.resume(try id(phone, a))
    XCTAssertTrue(b.microphoneOff, "before iOS has done anything")
    phone.settle()
    XCTAssertTrue(a.hearsUs)
    isOnHold(phone, b)
  }

  /// Kept on hold, and then merged by the person.
  func testMergedWhileItIsKept() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    phone.opensDiallerForEmergency()
    phone.perform(.hold(try XCTUnwrap(phone.screen(a)).id, true))
    phone.answers(a, false)
    phone.answers(a, false)
    phone.emergency = false
    let b = phone.up("202")
    phone.settle()
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
    XCTAssertTrue(a.hearsUs && b.hearsUs)
    phone.over(b)
    phone.settle()
    isOnHold(phone, a, "left alone by the other one")
    try resumes(phone, a)
  }

  /// Merged by the person while iOS has both on hold: neither has sound, so the merge is
  /// on hold, and one Resume brings both back.
  func testAMergeOfTwoThatIOSHolds() throws {
    let (phone, a, b) = two()
    phone.opensDiallerForEmergency()
    phone.perform(.hold(try XCTUnwrap(phone.screen(b)).id, true))
    phone.settle()
    let asked = phone.resumesAsked
    phone.emergency = false
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.settle()
    XCTAssertEqual(phone.resumesAsked, asked)
    for leg in [a, b] { isOnHold(phone, leg) }
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
    XCTAssertTrue(a.hearsUs && b.hearsUs && phone.isAudioActive)
    XCTAssertEqual(phone.faults, [])
  }

  // MARK: The engine alone

  private func engine() -> (EngineCalls, EngineFakeHost, EngineTestClock, EngineFakeCallKit) {
    let clock = EngineTestClock(), host = EngineFakeHost(), kit = EngineFakeCallKit()
    var n = 0
    let calls = EngineCalls(host: host, scheduler: clock, clock: { clock.now }) {
      n += 1
      return "c\(n)"
    }
    calls.reporting = kit
    return (calls, host, clock, kit)
  }
  private func up(_ calls: EngineCalls) -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    for s: LpCallState in [.incomingReceived, .connected, .streamsRunning] {
      leg.state = s
      calls.legChanged(leg, s)
    }
    leg.forget()
    return leg
  }

  /// liblinphone itself won't hold it: the microphone stays off, and nothing is said.
  func testAHoldThatLiblinphoneRefuses() throws {
    let (calls, host, clock, kit) = engine()
    defer { withExtendedLifetime(kit) {} }
    let a = up(calls)
    a.refuses = ["pause"]
    host.events = []
    try calls.keepOnHold("c1")
    clock.advance(30)
    XCTAssertTrue(a.microphoneMuted)
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertEqual(host.events.map(\.state), [.heldByMe])
    XCTAssertEqual(host.failures, [])
    try calls.resume("c1")
    XCTAssertFalse(a.microphoneMuted)
    XCTAssertEqual(a.did.last, "restoreSound")
    XCTAssertEqual(calls.state(of: "c1"), .connected)
  }

  /// The other one has gone, and liblinphone takes its time to end the conference.
  func testTheLastOneIsHeldAsSoonAsItIsOut() throws {
    let (calls, host, clock, kit) = engine()
    defer { withExtendedLifetime((host, kit)) {} }
    let a = up(calls), b = up(calls)
    try calls.merge("c1", "c2")
    b.conference = nil
    b.state = .end
    calls.legChanged(b, .end)
    a.forget()
    try calls.keepOnHold("c1")
    clock.advance(1)
    XCTAssertTrue(a.microphoneMuted)
    XCTAssertEqual(a.did, [], "not while it is in there")
    a.conference = nil
    calls.legChanged(a, .streamsRunning)
    clock.advance(0)
    XCTAssertEqual(a.did, ["pause"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
  }

  /// iOS won't do it: it isn't asked again for the same tap, and the app says on hold.
  func testAResumeThatIOSRefuses() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.cancelWaitingCall()
    h.hold(1, true)
    h.log.clear()
    h.kit.acceptRequests = false
    h.coordinator.resuming(callId: "a")
    h.coordinator.held(callId: "a", held: false)
    XCTAssertEqual(h.log.lines, ["request hold1 false", "engine keep on hold a"])
    h.coordinator.muteChanged(false)
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.lines, ["request hold1 false", "engine keep on hold a"])
  }

  /// Resumed on iOS's screen, and live on both sides: that tap is used up, also when the
  /// engine never says that a later hold was refused.
  func testAResumeOnIOSsScreenCountsOnce() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.cancelWaitingCall()
    h.hold(1, true)
    h.coordinator.resuming(callId: "a")
    h.hold(1, false)
    h.coordinator.held(callId: "a", held: false)
    h.hold(1, true)
    h.log.clear()
    h.coordinator.held(callId: "a", held: false)
    XCTAssertEqual(h.log.lines, ["engine keep on hold a"])
  }

  /// Answered in the app, and iOS hasn't taken the call yet: it isn't asked now, and
  /// the call waits on hold.
  func testAnAnswerInTheAppThatIOSHasntHeardOf() {
    let h = Harness()
    h.kit.holdReports = true
    h.push("p1")
    h.invite("a", push: "p1")
    h.coordinator.connected(callId: "a")
    h.coordinator.cancelWaitingCall()
    h.log.clear()
    h.kit.holdReports = false
    h.kit.completeReports()
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("request") }, "\(h.log.lines)")
    XCTAssertEqual(h.log.count("engine keep on hold a"), 1)
    h.coordinator.resuming(callId: "a")
    h.coordinator.held(callId: "a", held: false)
    XCTAssertEqual(h.log.count("request answer1"), 1)
  }

  /// The same with a Focus on: iOS doesn't show it, and isn't asked to start it now.
  func testAndOneThatIOSRefusesToShow() {
    let h = Harness()
    h.kit.holdReports = true
    h.kit.refusal = .unknown
    h.invite("a")
    h.coordinator.connected(callId: "a")
    h.coordinator.cancelWaitingCall()
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["engine keep on hold a"])
    h.coordinator.resuming(callId: "a")
    XCTAssertTrue(h.log.lines.last?.hasPrefix("request start") == true, "\(h.log.lines)")
  }
}
