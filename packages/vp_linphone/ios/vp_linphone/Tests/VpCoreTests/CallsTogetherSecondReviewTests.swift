import XCTest

@testable import VpCore

/// Faults in the fixes of the first review, found by a second one and now fixed.
@MainActor final class CallsTogetherSecondReviewTests: XCTestCase {
  private var phone: CallsTogether!
  private var calls: EngineCalls { phone.calls }

  override func setUp() async throws { phone = CallsTogether() }

  private func id(_ leg: CallsTogether.Leg) throws -> String { try XCTUnwrap(phone.id(leg)) }

  /// The first is being resumed, so an answer to the second has to wait.
  private func resuming() throws -> (CallsTogether.Leg, CallsTogether.Leg) {
    let a = phone.up("201")
    try calls.hold(try id(a))
    phone.settle()
    try calls.resume(try id(a))
    phone.performRequests()
    XCTAssertEqual(a.state, .resuming)
    return (a, phone.invited("202"))
  }

  // MARK: The emergency number

  func testAnAnswerThatWaitsIsDroppedForAnEmergencyCall() throws {
    for inCallKit in [false, true] {
      phone = CallsTogether()
      let (_, b) = try resuming()
      if inCallKit { phone.perform(.answer(phone.screen(b)!.id)) } else { try calls.answer(try id(b)) }
      phone.opensDiallerForEmergency()
      phone.settle()
      XCTAssertEqual(phone.faults, [], "in CallKit: \(inCallKit)")
      XCTAssertFalse(b.did.contains("accept"), "in CallKit: \(inCallKit)")
    }
  }

  /// The longer wait of the two: answered on the lock screen for a push, and the
  /// INVITE comes up to ten seconds later. The coordinator keeps that answer.
  func testAnAnswerBeforeItsInviteIsDroppedForAnEmergencyCall() throws {
    phone.coordinator.pushArrived(.incomingCall(pushId: "p1", sentAt: nil)) {}
    phone.perform(.answer(phone.screens[0].id))
    phone.opensDiallerForEmergency()
    let leg = phone.invited("201", push: "p1")
    phone.settle()
    XCTAssertEqual(phone.faults, [])
    XCTAssertFalse(leg.did.contains("accept"))
  }

  // MARK: The answer that waits

  /// 603 stops the user's other phones too, and the caller has nowhere to go. 486
  /// is for this phone only, as when an answer is refused at once.
  func testAnAnswerThatFailsLateLeavesTheOtherPhonesRinging() throws {
    let (_, b) = try resuming()
    phone.perform(.answer(phone.screen(b)!.id))
    phone.clock.advance(EngineCalls.answerWait)
    phone.turn()
    XCTAssertTrue(b.did.contains("486"), "\(b.did)")
  }

  // MARK: Heard on hold

  /// Merged, the other one leaves, Resume, and the far end refuses the first try
  /// and takes the second. "Still on hold" is said in between, and never undone.
  func testACallThatComesBackAtTheSecondTryIsNotOnHoldOnTheSystemsScreen() throws {
    let a = phone.up("201")
    let b = phone.invited("202")
    phone.perform(.answer(phone.screen(b)!.id))
    phone.settle()
    try calls.merge(try id(a), try id(b))
    phone.performRequests()
    phone.over(b)
    phone.turn()
    try calls.resume(try id(a))
    phone.answers(a, false)
    phone.settle()
    XCTAssertEqual(phone.screen(a)?.held, !a.hearsUs)
  }

  // MARK: Two callers with one number (IOS-53)

  /// Pushes and INVITEs of two calls from one number, with no push id in the
  /// INVITEs, in every order. Nothing is matched by number: each call that is
  /// there rings, and ending one leaves the other.
  func testTwoCallsFromOneNumber() throws {
    let orders = [
      ["p1", "p2", "a", "b"], ["p1", "a", "p2", "b"], ["a", "b", "p1", "p2"], ["a", "p1", "b", "p2"],
      ["p1", "p2", "b", "a"], ["p2", "a", "b", "p1"], ["a", "p2", "p1", "b"],
    ]
    for order in orders {
      let clock = EngineTestClock()
      let engine = OutgoingEngine(clock)
      let kit = FakeKit(Log())
      let coordinator = CallCoordinator(
        kit: kit, scheduler: clock, emergencyNumber: { _ in nil }, isSignedIn: { true })
      kit.coordinator = coordinator
      engine.connect(coordinator)
      var legs: [String: EngineFakeLeg] = [:]
      var ids: [String: String] = [:]
      for what in order {
        if what.hasPrefix("p") {
          coordinator.pushArrived(.incomingCall(pushId: what, sentAt: nil)) {}
        } else {
          let leg = EngineFakeLeg(incoming: true)
          engine.calls.legChanged(leg, .incomingReceived)
          legs[what] = leg
          ids[what] = engine.host.events.last?.id
        }
        clock.advance(0.2)
      }
      XCTAssertEqual(engine.calls.liveStates, [.incoming, .incoming], "\(order)")
      XCTAssertNotEqual(ids["a"], ids["b"])
      let first = try XCTUnwrap(legs["a"])
      first.state = .end
      engine.calls.legChanged(first, .end)
      XCTAssertEqual(engine.calls.state(of: try XCTUnwrap(ids["b"])), .incoming, "\(order)")
      try engine.calls.answer(try XCTUnwrap(ids["b"]))
      XCTAssertEqual(legs["b"]?.did, ["accept"], "\(order)")
      XCTAssertEqual(first.did, [], "\(order)")
      clock.advance(30)
      XCTAssertEqual(legs["b"]?.did, ["accept"], "no timer of the other's ends it: \(order)")
    }
  }

  /// The first caller gave up before the INVITE and says so by push, while the
  /// second, from the same number, is on the screen by order.
  func testACancelForOneCallerLeavesTheOther() throws {
    phone.coordinator.pushArrived(.incomingCall(pushId: "p1", sentAt: nil)) {}
    phone.coordinator.pushArrived(.incomingCall(pushId: "p2", sentAt: nil)) {}
    let b = phone.invited("201")
    phone.coordinator.pushArrived(.callCancelled(pushId: "p1")) {}
    phone.settle()
    XCTAssertEqual(b.did, [])
    XCTAssertEqual(phone.state(b), .incoming)
    XCTAssertEqual(phone.screens.count, 1)
  }

  /// The app must be updated, so both are refused. Every push's call goes from
  /// iOS's screen again, in any order, whichever INVITE names its push.
  func testTwoRefusedCallsFromOneNumberLeaveNothingRinging() {
    let orders = [
      ["a", "b", "p1", "p2"], ["p1", "p2", "a", "b"], ["a", "p1", "b", "p2"], ["a", "p1", "p2", "b"],
      ["p1", "a", "b", "p2"], ["a", "b", "p2", "p1"], ["b", "a", "p1", "p2"],
    ]
    for order in orders {
      for named in [[:], ["a": "p1"], ["b": "p2"], ["a": "p1", "b": "p2"]] {
        let phone = CallsTogether()
        phone.calls.refuseNewCalls(true)
        for what in order {
          if what.hasPrefix("p") {
            phone.coordinator.pushArrived(.incomingCall(pushId: what, sentAt: nil)) {}
          } else {
            phone.invited("201", push: named[what])
          }
          phone.turn()
          phone.clock.advance(0.2)
        }
        phone.settle()
        XCTAssertEqual(phone.screens.count, 0, "\(order) \(named)")
        XCTAssertEqual(phone.faults, [], "\(order) \(named)")
      }
    }
  }

  // MARK: Hang up with another call on hold, or merged (calls_together.dart)

  /// The app hangs up and takes the call on hold back in the same moment, before
  /// iOS has done anything.
  func testTheCallOnHoldComesBackAtOnce() throws {
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    try phone.calls.hangUp(try XCTUnwrap(phone.id(b)))
    try phone.calls.resume(try XCTUnwrap(phone.id(a)))
    phone.settle()
    XCTAssertEqual(phone.state(a), .connected)
    XCTAssertTrue(a.hearsUs)
    XCTAssertEqual(phone.screens.map(\.held), [false])
    XCTAssertTrue(phone.isAudioActive)
    XCTAssertEqual(phone.failures, [])
    XCTAssertEqual(phone.faults, [])
  }

  /// End on Apple's screen: the app leaves the other one to iOS. Taken off hold
  /// there, it is live in the app too; left alone, it is on hold in both.
  func testEndOnTheSystemsScreenStaysInStep() throws {
    for resumes in [true, false] {
      let phone = CallsTogether()
      let a = phone.up("201"), b = phone.up("202")
      phone.settle()
      phone.endsInCallKit(try XCTUnwrap(phone.screen(b)))
      let shown = try XCTUnwrap(phone.screen(a))
      if resumes { phone.perform(.hold(shown.id, false)) }
      phone.settle()
      XCTAssertEqual(phone.state(a), resumes ? .connected : .heldByMe)
      XCTAssertEqual(shown.held, !resumes)
      XCTAssertEqual(phone.faults, [])
    }
  }

  /// Both at once: one resume, and nobody is put on hold again by its echo.
  func testTheAppAndTheSystemTakeItBackTogether() throws {
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    let shown = try XCTUnwrap(phone.screen(a))
    try phone.calls.hangUp(try XCTUnwrap(phone.id(b)))
    phone.perform(.hold(shown.id, false))
    try? phone.calls.resume(try XCTUnwrap(phone.id(a)))
    phone.settle()
    XCTAssertEqual(phone.state(a), .connected)
    XCTAssertFalse(shown.held)
    XCTAssertEqual(a.did.filter { $0 == "resume" }.count, 1)
  }

  /// Merged: ended for both, one straight after the other, also when one is held by
  /// its far end or both are on hold here.
  func testBothOfAMergeEndAtOnce() throws {
    for what in ["live", "held by them", "on hold"] {
      let phone = CallsTogether()
      let a = phone.up("201"), b = phone.up("202")
      phone.settle()
      try phone.calls.merge(try XCTUnwrap(phone.id(a)), try XCTUnwrap(phone.id(b)))
      phone.settle()
      if what == "held by them" { phone.theyHold(a, true) }
      if what == "on hold" { try phone.calls.hold(try XCTUnwrap(phone.id(a))) }
      phone.settle()
      let ids = try [a, b].map { try XCTUnwrap(phone.id($0)) }
      for id in ids { try phone.calls.hangUp(id) }
      phone.settle()
      XCTAssertEqual(phone.screens.count, 0, what)
      XCTAssertEqual(phone.legs.count, 0, what)
      XCTAssertEqual(phone.ends, [ids[0]: 1, ids[1]: 1], what)
      XCTAssertEqual(phone.faults, [], what)
    }
  }

  func testACallThatIsNotOurs() throws {
    let a = phone.up("201")
    let ours = try XCTUnwrap(phone.screen(a)).id
    XCTAssertFalse(phone.coordinator.hasOther(than: []))
    XCTAssertFalse(phone.coordinator.hasOther(than: [ours]))
    XCTAssertTrue(phone.coordinator.hasOther(than: [ours, UUID()]))
  }

  // MARK: What an emergency number leaves alone

  /// 486 for the one whose answer waited: in CallKit it ends, and a call that is
  /// only ringing goes on.
  func testADroppedAnswerEndsInCallKitAndNothingElseDoes() throws {
    let (a, b) = try resuming()
    phone.perform(.answer(phone.screen(b)!.id))
    phone.opensDiallerForEmergency()
    XCTAssertEqual(b.did, ["486"])
    XCTAssertNil(phone.screen(b))
    XCTAssertNotNil(phone.screen(a))
    XCTAssertFalse(a.isOver)
  }

  func testARingingCallIsNotDeclinedForAnEmergencyCall() throws {
    phone.coordinator.pushArrived(.incomingCall(pushId: "p1", sentAt: nil)) {}
    phone.opensDiallerForEmergency()
    let leg = phone.invited("201", push: "p1")
    XCTAssertEqual(leg.did, [])
    XCTAssertEqual(phone.screens.count, 1)
  }

  /// The early answer: CallKit ends the call at once, and the INVITE gets 486.
  func testADroppedEarlyAnswerEndsAtOnce() throws {
    phone.coordinator.pushArrived(.incomingCall(pushId: "p1", sentAt: nil)) {}
    phone.perform(.answer(phone.screens[0].id))
    phone.opensDiallerForEmergency()
    XCTAssertEqual(phone.screens.count, 0)
    for push in ["p1", nil] {
      if push == nil {
        phone.coordinator.pushArrived(.incomingCall(pushId: "p2", sentAt: nil)) {}
        phone.perform(.answer(phone.screens[0].id))
        phone.opensDiallerForEmergency()
      }
      let leg = phone.invited("201", push: push)
      XCTAssertEqual(leg.did, ["486"], push ?? "no push id")
      XCTAssertEqual(phone.screens.count, 0)
    }
  }

  /// Another call asked for on iOS's screen is no emergency.
  func testAnOrdinaryCallFromThePhoneKeepsAnEarlyAnswer() throws {
    phone.coordinator.pushArrived(.incomingCall(pushId: "p1", sentAt: nil)) {}
    phone.perform(.answer(phone.screens[0].id))
    phone.coordinator.startFromSystem("mia@example.com") { _ in }
    phone.isRegistered = false
    phone.coordinator.startFromSystem("202") { _ in }
    XCTAssertEqual(phone.screens.count, 1)
  }
}
