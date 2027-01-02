import XCTest

@testable import VpCore

/// From a review of IOS-74: what the rule missed at first.
@MainActor final class DiallerHoldReviewTests: XCTestCase {
  private typealias Leg = CallsTogether.Leg
  private func id(_ phone: CallsTogether, _ leg: Leg) throws -> String { try XCTUnwrap(phone.id(leg)) }
  private func resumes(_ requests: [CallKitRequest]) -> Int {
    requests.filter { if case .hold(_, false) = $0 { return true } else { return false } }.count
  }
  private func groups(_ requests: [CallKitRequest]) -> Int {
    requests.filter { if case .group = $0 { return true } else { return false } }.count
  }

  /// iOS holds it, and its far end says no twice. Nobody taps Resume.
  private func isAsked(_ phone: CallsTogether, _ leg: Leg) throws -> Int {
    phone.settle()
    let before = phone.resumesAsked
    phone.perform(.hold(try XCTUnwrap(phone.screen(leg)).id, true))
    phone.answers(leg, false)
    phone.answers(leg, false)
    phone.turn()
    return phone.resumesAsked - before
  }

  /// It rang as the dialler opened, or came in after, and is answered on iOS's screen.
  func testACallAnsweredWhileTheDiallerHasTheLine() throws {
    for when in ["rang as it opened", "came in after", "waited for its INVITE"] {
      let phone = CallsTogether()
      var leg: Leg?
      if when == "rang as it opened" { leg = phone.invited("201") }
      if when.hasPrefix("waited") { phone.coordinator.pushArrived(.incomingCall(pushId: "p1", sentAt: nil)) {} }
      phone.opensDiallerForEmergency()
      if when == "came in after" { leg = phone.invited("201") }
      if when.hasPrefix("waited") { leg = phone.invited("201", push: "p1") }
      let a = try XCTUnwrap(leg)
      phone.perform(.answer(try XCTUnwrap(phone.screen(a), when).id))
      XCTAssertEqual(try isAsked(phone, a), 0, "asked by itself: \(when)")
    }
  }

  /// A merge that iOS asked for and that still waits is dropped as the dialler opens.
  func testNoGroupRequestAsTheDiallerOpens() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    phone.perform(.hold(try XCTUnwrap(phone.screen(b)).id, true))
    XCTAssertEqual(b.state, .pausing)
    phone.perform(.group(try XCTUnwrap(phone.screen(b)).id, with: try XCTUnwrap(phone.screen(a)).id))
    let before = phone.requests
    phone.opensDiallerForEmergency()
    phone.turn()
    XCTAssertEqual(groups(before), groups(phone.requests))
    XCTAssertEqual(resumes(before), resumes(phone.requests))
    phone.settle()
    for leg in [a, b] {
      XCTAssertEqual(phone.state(leg) == .heldByMe, phone.screen(leg)?.held, "\(leg.number)")
    }
    // iOS shows them merged until somebody resumes one.
    XCTAssertNotNil(phone.screen(a)?.group)
    phone.emergency = false
    try phone.calls.resume(try id(phone, b))
    XCTAssertEqual(groups(phone.requests), 1)
    phone.settle()
    XCTAssertNil(phone.screen(a)?.group)
    XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .connected])
    XCTAssertEqual(phone.faults, [])
  }

  /// iOS has both on hold, and the person merges them in the app: on hold at once, and
  /// not only when iOS has done its part.
  func testAMergeOfTwoThatIOSHoldsNeverLooksLive() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    phone.opensDiallerForEmergency()
    phone.perform(.hold(try XCTUnwrap(phone.screen(b)).id, true))
    phone.settle()
    phone.emergency = false
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    for _ in 0..<6 {
      for leg in [a, b] where EngineHoldPlan.isBusy(leg.state) { phone.answers(leg) }
      XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .heldByMe])
      phone.performOne()
    }
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    XCTAssertTrue(a.hearsUs && b.hearsUs)
    XCTAssertEqual(phone.faults, [])
  }

  /// The same when the dialler opens before iOS has done its part.
  func testTheDiallerOpensInTheMiddleOfAMerge() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    phone.perform(.hold(try XCTUnwrap(phone.screen(b)).id, true))
    phone.settle()
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    for leg in [a, b] { phone.answers(leg) }
    XCTAssertEqual(groups(phone.requests), 1, "iOS has yet to merge them")
    let before = resumes(phone.requests)
    phone.opensDiallerForEmergency()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .heldByMe])
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .heldByMe])
    XCTAssertEqual(resumes(phone.requests), before)
    phone.emergency = false
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    XCTAssertTrue(a.hearsUs && b.hearsUs)
    XCTAssertEqual(phone.faults, [])
  }

  /// The app's own call waits for iOS as the dialler opens: Dart hears no error, or it
  /// would resume the call it held for that one.
  func testTheCallThatIsDroppedIsNoErrorForTheApp() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    try phone.calls.hold(try id(phone, a))
    phone.settle()
    let new = try phone.calls.place(number: "202", callerId: nil)
    var said: [VpEngineError?] = []
    phone.calls.whenSent(new) { said.append($0) }
    phone.opensDiallerForEmergency()
    phone.settle()
    XCTAssertEqual(said.count, 1)
    XCTAssertNil(said[0])
    XCTAssertEqual(phone.resumesAsked, 0)
    XCTAssertEqual(phone.state(a), .heldByMe)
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

  /// Resume tapped after the other one has gone, and before liblinphone has this one out
  /// of the conference.
  func testResumeBeforeTheLastOneIsOut() throws {
    for hears in [false, true] {
      let (calls, host, clock, kit) = engine()
      defer { withExtendedLifetime((host, kit)) {} }
      let a = up(calls), b = up(calls)
      try calls.merge("c1", "c2")
      b.conference = nil
      b.state = .end
      calls.legChanged(b, .end)
      a.forget()
      try calls.keepOnHold("c1")
      clock.advance(0.1)
      XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
      try calls.resume("c1")
      if hears { calls.legChanged(a, .streamsRunning) }
      a.conference = nil
      calls.legChanged(a, .streamsRunning)
      clock.advance(1)
      if a.did.last == "pause" {
        a.state = .paused
        calls.legChanged(a, .paused)
        clock.advance(1)
      }
      if a.did.last == "resume" {
        a.state = .streamsRunning
        calls.legChanged(a, .streamsRunning)
        clock.advance(1)
      }
      XCTAssertEqual(calls.state(of: "c1"), .connected, "Resume was lost, \(hears): \(a.did)")
      XCTAssertFalse(a.microphoneMuted, "\(calls.state(of: "c1").map { "\($0)" } ?? "-") and the microphone is off, \(hears): \(a.did)")
    }
  }

  /// The other call can't be held just now, so Resume fails. The kept one stays as it is.
  func testAResumeThatFailsForTheOtherCall() throws {
    let (calls, host, clock, kit) = engine()
    defer { withExtendedLifetime((host, kit)) {} }
    let a = up(calls)
    a.refuses = ["pause"]
    try calls.keepOnHold("c1")
    clock.advance(1)
    let b = up(calls)
    b.refuses = ["pause"]
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    do {
      try calls.resume("c1")
    } catch {
      // Dart says that it failed. What the far end does next changes nothing.
      a.state = .updatedByRemote
      calls.legChanged(a, .updatedByRemote)
      a.state = .streamsRunning
      calls.legChanged(a, .streamsRunning)
      clock.advance(1)
    }
    let live = calls.state(of: "c1") == .connected
    XCTAssertEqual(live, !a.microphoneMuted, "shown as \(live ? "live" : "on hold"), microphone \(a.microphoneMuted ? "off" : "on")")
    if live { XCTAssertTrue(a.did.contains("restoreSound"), "live, and its sound was never started") }
  }
}
