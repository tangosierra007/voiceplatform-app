import XCTest

@testable import VpCore

/// The app is below the minimum version: the calls that are up may finish.
@MainActor final class EngineRefuseCallsTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    var n = 0
    calls = EngineCalls(
      host: host, scheduler: clock, clock: { [clock] in clock!.now },
      newId: {
        n += 1
        return "c\(n)"
      })
    calls.reporting = kit
    kit.calls = calls
  }

  private func go(_ leg: EngineFakeLeg, _ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
    }
  }

  private func arriving(push: String? = nil) -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    if let push { leg.headers["X-VP-Push-Id"] = push }
    go(leg, .incomingReceived)
    return leg
  }

  /// c1, up, and new calls refused.
  private func finishing() -> EngineFakeLeg {
    let leg = arriving()
    go(leg, .connected, .streamsRunning)
    calls.refuseNewCalls(true)
    host.events = []
    kit.told = []
    return leg
  }

  func testANewCallIsDeclinedAsBusyAndNobodyHearsOfIt() throws {
    let first = finishing()
    let second = arriving()
    XCTAssertEqual(second.did, [], "not inside liblinphone's callback")
    clock.advance(0)
    XCTAssertEqual(second.did, ["486"], "this phone only")
    XCTAssertEqual(calls.liveStates, [.connected])
    calls.sync()
    go(second, .end, .released)
    clock.advance(60)
    XCTAssertEqual(second.did, ["486"])
    XCTAssertEqual(kit.told, [])
    XCTAssertEqual(Set(host.events.map(\.id)), ["c1"])
    try calls.hold("c1")
    XCTAssertEqual(first.did, ["pause"], "the first goes on")
  }

  func testADeclineThatIsRefusedIsTriedAgain() {
    _ = finishing()
    let leg = arriving()
    leg.refuses = ["486"]
    clock.advance(1)
    leg.refuses = []
    clock.advance(1)
    XCTAssertEqual(leg.did, ["486", "486", "486"])
    go(leg, .end)
    clock.advance(10)
    XCTAssertEqual(leg.did.count, 3)
  }

  func testACallAlreadyRingingCanBeTaken() throws {
    let leg = arriving()
    calls.refuseNewCalls(true)
    go(leg, .incomingEarlyMedia)
    clock.advance(0)
    XCTAssertEqual(leg.did, [])
    try calls.answer("c1")
    XCTAssertEqual(leg.did, ["accept"])
  }

  func testACallFromHereIsRefusedWithAReason() {
    calls.refuseNewCalls(true)
    for waits in [true, false] {
      XCTAssertThrowsError(try calls.place(number: "0355501234", callerId: nil, waits: waits)) {
        XCTAssertEqual($0 as? VpEngineError, .invalidState("The app must be updated to make calls"))
      }
    }
    XCTAssertEqual(host.invites, [])
  }

  func testAnEmergencyNumberStillGoesToTheDialler() {
    calls.refuseNewCalls(true)
    host.isRunning = false
    host.isRegistered = false
    for number in ["000", "112", "106"] {
      XCTAssertThrowsError(try calls.place(number: number, callerId: "nonsense")) {
        XCTAssertEqual($0 as? VpEngineError, .emergencyUseDialler, number)
      }
    }
    XCTAssertEqual(host.invites, [])
  }

  func testCallsAreTakenAgain() throws {
    calls.refuseNewCalls(true)
    calls.refuseNewCalls(false)
    let leg = arriving()
    clock.advance(0)
    XCTAssertEqual(leg.did, [])
    XCTAssertEqual(calls.state(of: "c1"), .incoming)
    XCTAssertNoThrow(try calls.place(number: "0355501234", callerId: nil))
  }

  // MARK: iOS shows a call for every push, so that one has to end

  func testAnInviteThatNamesItsPush() {
    _ = finishing()
    _ = arriving(push: "p1")
    XCTAssertEqual(kit.told, ["incoming c2 +61355501234 Mia Chen", "ended c2 declined"])
    XCTAssertEqual(kit.pushIds.last, "p1")
    clock.advance(0)
    XCTAssertFalse(host.events.contains { $0.id == "c2" }, "the app hears nothing")
  }

  func testAPushBeforeOrAfterItsInvite() {
    _ = finishing()
    calls.pushArrived()
    clock.advance(3)
    _ = arriving()
    XCTAssertEqual(kit.told, ["incoming c2 +61355501234 Mia Chen", "ended c2 declined"])
    kit.told = []
    // The other way round.
    let leg = arriving()
    clock.advance(0)
    go(leg, .end, .released)
    XCTAssertEqual(kit.told, [])
    clock.advance(3)
    calls.pushArrived()
    clock.advance(0)
    XCTAssertEqual(kit.told, ["incoming c3 +61355501234 Mia Chen", "ended c3 declined"])
    // One push, one call.
    kit.told = []
    _ = arriving()
    clock.advance(60)
    calls.pushArrived()
    clock.advance(60)
    XCTAssertEqual(kit.told, [])
  }

  /// CallKit's side asks at once when the user pressed a button before the INVITE.
  func testAnAnswerPressedBeforeTheInviteTakesNothing() {
    _ = finishing()
    func pressed(_ id: String) {
      XCTAssertThrowsError(try calls.answer(id, fromSystem: true))
      XCTAssertThrowsError(try calls.decline(id))
      XCTAssertNoThrow(try calls.hangUp(id))
    }
    kit.onInvite = pressed
    let leg = arriving(push: "p1")
    clock.advance(0)
    XCTAssertEqual(leg.did, ["486"], "never 603, which would stop the user's other phones")
  }

  /// With the real CallKit side: whatever comes first, no call is left ringing.
  func testNoCallIsLeftOnCallKitsScreen() {
    for pushFirst in [true, false] {
      let h = Harness()
      calls.reporting = h.coordinator
      calls.refuseNewCalls(true)
      func push() {
        h.push()
        calls.pushArrived()  // LinphoneEngine.wakeForPush
      }
      if pushFirst { push() }
      let leg = arriving()
      clock.advance(0)
      go(leg, .end, .released)
      if !pushFirst { push() }
      clock.advance(1)
      let said = { (what: String) in h.log.lines.filter { $0.hasPrefix(what) }.count }
      XCTAssertEqual(said("report "), 1, "every push is reported, push first \(pushFirst): \(h.log.lines)")
      XCTAssertEqual(said("ended "), 1, "\(pushFirst): \(h.log.lines)")
      XCTAssertEqual(said("push done"), 1)
    }
  }
}
