import XCTest

@testable import VpCore

/// A call made as the app opens, before the phone has registered.
@MainActor final class EngineWaitingCallTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!
  private var leg: EngineFakeLeg!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    host.isRegistered = false
    host.registrationMayCome = true
    kit = EngineFakeCallKit()
    kit.host = host
    leg = EngineFakeLeg(incoming: false)
    host.onInvite = { [unowned self] in self.leg }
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

  private func place(_ number: String = "03 5550 1234", callerId: String? = nil) throws -> String {
    try calls.place(number: number, callerId: callerId, waits: true)
  }

  private func register() {
    host.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
  }

  private func assertThrows(_ want: VpEngineError, _ body: () throws -> Void, line: UInt = #line) {
    XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? VpEngineError, want, line: line) }
  }

  func testItShowsAsDiallingAndGoesOutOnceRegistered() throws {
    let placed = clock.now
    XCTAssertEqual(try place(callerId: "withheld"), "c1")
    XCTAssertEqual(host.events.map(\.state), [.dialling])
    XCTAssertEqual(host.events.last?.number, "0355501234")
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(kit.told, [], "CallKit hears of it with the INVITE")
    XCTAssertTrue(calls.hasLiveCall, "the connection stays open for it")
    XCTAssertFalse(calls.hasDialledCall)
    XCTAssertEqual(host.order.filter { $0 == "callWaiting" }.count, 1)

    clock.advance(1)
    register()
    XCTAssertEqual(host.invites, [], "not from inside liblinphone's callback")
    clock.advance(0)
    XCTAssertEqual(host.invites, ["sip:0355501234@democo.sip.example.com"])
    XCTAssertEqual(host.callerIds, ["withheld"])
    XCTAssertEqual(kit.told, ["outgoing c1 0355501234"])
    XCTAssertEqual(Set(host.events.map(\.id)), ["c1"], "one call all along")
    XCTAssertEqual(host.events.last?.startedAt, placed)

    clock.advance(60)
    XCTAssertEqual(host.invites.count, 1)
    XCTAssertEqual(calls.state(of: "c1"), .dialling, "its wait is over")
  }

  func testTheIdHoldsWhenLiblinphoneCallsBackInsideTheInvite() throws {
    host.onInvite = { [unowned self] in
      self.calls.legChanged(self.leg, .outgoingInit)
      return self.leg
    }
    _ = try place()
    register()
    clock.advance(0)
    XCTAssertEqual(Set(host.events.map(\.id)), ["c1"])
    leg.state = .end
    calls.legChanged(leg, .end)
    let next = EngineFakeLeg(incoming: false)
    host.onInvite = { next }
    XCTAssertEqual(try calls.place(number: "200", callerId: nil), "c2")
  }

  func testItFailsClearlyAfterTenSeconds() throws {
    _ = try place()
    clock.advance(9.9)
    XCTAssertTrue(calls.hasLiveCall)
    clock.advance(0.1)
    XCTAssertEqual(host.events.last?.state, .ended)
    XCTAssertEqual(host.events.last?.endReason, .networkLost)
    XCTAssertNil(host.events.last?.connectedAt)
    XCTAssertFalse(calls.hasLiveCall)
    register()
    clock.advance(1)
    XCTAssertEqual(host.invites, [], "never late")
    XCTAssertEqual(kit.told, [])
  }

  func testAnAppThatWasSuspendedMeanwhileDoesNotCallLater() throws {
    _ = try place()
    clock.suspended = true
    clock.advance(600)
    clock.suspended = false
    // The registration's own work can run before the overdue timer.
    host.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
    clock.advance(0)
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(host.events.last?.endReason, .networkLost)
  }

  func testAnEmergencyNumberNeverWaits() {
    host.isRunning = false
    for number in ["000", "112", "106", "+61 000", "1831 000"] {
      // A bad caller ID doesn't come first either.
      assertThrows(.emergencyUseDialler) { _ = try place(number, callerId: "x\r\ny") }
    }
    XCTAssertEqual(host.order, [])
    XCTAssertFalse(calls.hasLiveCall)
  }

  func testItIsRefusedAtOnceWhenNothingWillCome() {
    host.registrationMayCome = false
    assertThrows(.notRegistered) { _ = try place() }
    XCTAssertEqual(host.events, [])
  }

  func testWhatIsWrongAlreadyIsSaidAtOnce() {
    host.microphoneGranted = false
    assertThrows(.microphoneDenied) { _ = try place() }
    host.microphoneGranted = true
    assertThrows(.invalidState("Not a dialable number")) { _ = try place("Mia") }
    assertThrows(.invalidState("Not a caller ID")) { _ = try place(callerId: "0355501234") }
    XCTAssertFalse(calls.hasLiveCall)
  }

  func testItAlsoWaitsForTheCoreAndTheAccount() throws {
    host.isRunning = false
    host.domain = nil
    _ = try place()
    host.isRunning = true
    calls.engineStopped(restarting: true)
    XCTAssertTrue(calls.hasLiveCall, "a new Core is on its way")
    host.domain = "democo.sip.example.com"
    register()
    clock.advance(0)
    XCTAssertEqual(host.invites.count, 1)
  }

  func testOnlyACallFromTheAppWaits() {
    assertThrows(.notRegistered) { _ = try calls.place(number: "200", callerId: nil) }
  }

  func testNoWaitWithAnotherCallUp() throws {
    _ = try place()
    assertThrows(.notRegistered) { _ = try place("200") }
    XCTAssertEqual(host.events.count, 1)
  }

  func testAFailedTryIsHurriedAndARefusalIsNot() throws {
    _ = try place()
    host.order = []
    calls.registrationChanged(.failed, canRetry: true)
    clock.advance(1)
    XCTAssertEqual(host.order, ["callWaiting"])
    calls.registrationChanged(.failed, canRetry: false)
    clock.advance(2)
    XCTAssertEqual(host.order, ["callWaiting"])
    XCTAssertTrue(calls.hasLiveCall, "the app may be registering with a new password")
  }

  func testRegisteredAndGoneAgainKeepsWaiting() throws {
    _ = try place()
    calls.registrationChanged(.ok, canRetry: false)
    clock.advance(0)
    XCTAssertEqual(host.invites, [])
    XCTAssertTrue(calls.hasLiveCall)
    register()
    clock.advance(0)
    XCTAssertEqual(host.invites.count, 1)
  }

  func testHangingUpWhileItWaits() throws {
    let id = try place()
    XCTAssertThrowsError(try calls.hold(id)) { XCTAssertEqual(($0 as? VpEngineError)?.code, "invalid_state") }
    try calls.hangUp(id)
    XCTAssertEqual(host.events.last?.endReason, .local)
    register()
    clock.advance(20)
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(host.events.filter { $0.state == .ended }.count, 1)
  }

  /// However it ends before the INVITE, CallKit's side is told, once.
  func testCallKitIsToldOnceOfACallItWasAskedFor() throws {
    kit.accepts = false
    host.isRegistered = true
    let ways: [(end: () throws -> Void, reason: String)] = [
      ({ try self.calls.hangUp("c1") }, "local"),
      ({ self.clock.advance(EngineCalls.callKitWait) }, "failed"),
      ({ self.calls.cancelWaiting() }, "local"),
      ({ self.calls.engineStopped() }, "local"),
      ({ self.calls.engineStopped(restarting: true) }, "networkLost"),
      ({ self.calls.endAll() }, "local"),
    ]
    for (i, way) in ways.enumerated() {
      kit.told = []
      let id = try place()
      try way.end()
      clock.advance(60)
      try? calls.startCall(id)
      XCTAssertEqual(kit.told, ["outgoing \(id) 0355501234", "ended \(id) \(way.reason)"], "\(i)")
      XCTAssertEqual(host.events.filter { $0.id == id }.map(\.state), [.dialling, .ended], "\(i)")
    }
    XCTAssertEqual(host.invites, [])
  }

  func testSigningOutOrStoppingEndsIt() throws {
    _ = try place()
    calls.cancelWaiting()
    XCTAssertEqual(host.events.last?.endReason, .local)
    _ = try place()
    calls.engineStopped()
    XCTAssertFalse(calls.hasLiveCall)
  }

  func testACallRefusedAtTheInviteEnds() throws {
    host.onInvite = { nil }
    _ = try place()
    register()
    clock.advance(0)
    XCTAssertEqual(host.events.last?.endReason, .failed)
    XCTAssertFalse(calls.hasLiveCall)

    host.isRegistered = false
    _ = try place()
    host.isSrtpOnly = false
    register()
    clock.advance(0)
    XCTAssertEqual(host.events.last?.endReason, .failed, "SRTP is checked at the INVITE too")
    XCTAssertEqual(host.invites.count, 1)
  }

  func testALateFlutterEngineSeesIt() throws {
    _ = try place()
    host.events = []
    calls.sync()
    XCTAssertEqual(host.events.map(\.state), [.dialling])
  }

  func testMayTheRegistrationCome() {
    XCTAssertTrue(EngineRegistration.mayCome(signedIn: true, last: nil))
    XCTAssertTrue(EngineRegistration.mayCome(signedIn: true, last: .offline))
    XCTAssertTrue(EngineRegistration.mayCome(signedIn: true, last: EngineRegistrationEvent(.progress)))
    XCTAssertFalse(EngineRegistration.mayCome(signedIn: false, last: nil))
    XCTAssertFalse(
      EngineRegistration.mayCome(signedIn: true, last: EngineRegistrationEvent(.failed, failure: .badCredentials)))
  }
}
