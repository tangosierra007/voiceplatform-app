import XCTest

@testable import VpCore

/// The real engine rules on a fake liblinphone, as the coordinator sees them.
@MainActor final class OutgoingEngine: VpCallControlling {
  let host = EngineFakeHost()
  let calls: EngineCalls

  init(_ clock: EngineTestClock, dialOnly: EngineDialOnly = .off) {
    var n = 0
    calls = EngineCalls(
      host: host, scheduler: clock, clock: { clock.now },
      newId: {
        n += 1
        return "c\(n)"
      }, dialOnly: dialOnly)
  }

  /// Both ways, as `VpCallSystem` does it. The caller keeps the coordinator.
  func connect(_ coordinator: CallCoordinator) {
    coordinator.control = self
    calls.reporting = coordinator
    host.onMuted = { [weak coordinator] in coordinator?.muteChanged($0) }
  }

  func placeCall(number: String, callerId: String?) throws -> String {
    try calls.place(number: number, callerId: callerId)
  }
  func startCall(callId: String) throws { try calls.startCall(callId) }
  func startRefused(callId: String) { calls.startRefused(callId) }
  func whenSent(callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void) { calls.whenSent(callId, done) }
  func answer(callId: String) throws { try calls.answer(callId, fromSystem: true) }
  func decline(callId: String) throws { try calls.decline(callId) }
  func hangUp(callId: String) throws { try calls.hangUp(callId) }
  func rangOut(callId: String) throws { try calls.ringOut(callId) }
  func setHeld(callId: String, held: Bool) throws { try calls.setHeld(callId, held) }
  func keepOnHold(callId: String) throws { try calls.keepOnHold(callId) }
  func setMuted(_ muted: Bool) { try? calls.setMuted(muted) }
  func sendDtmf(callId: String, digits: String) throws { try calls.sendDtmf(callId, digits) }
  func audioSessionActivated() { host.order.append("audio on") }
  func audioSessionDeactivated() { host.order.append("audio off") }
  var hasLiveCall: Bool { calls.hasLiveCall }
  func wakeForPush(pushId: String?) {}
}

/// An outgoing call is CallKit's before it is the far end's: the real engine
/// rules and the real coordinator together, on a fake liblinphone and CallKit.
@MainActor final class OutgoingCallTests: XCTestCase {
  private var clock: EngineTestClock!
  private var engine: OutgoingEngine!
  private var kit: FakeKit!
  private var log: Log!
  private var coordinator: CallCoordinator!
  private var leg: EngineFakeLeg!
  /// `whenSent`'s answers, as the app hears them: "sent" or the error's code.
  private var told: [String] = []

  private var host: EngineFakeHost { engine.host }
  private var calls: EngineCalls { engine.calls }

  override func setUp() async throws {
    clock = EngineTestClock()
    engine = OutgoingEngine(clock)
    log = Log()
    kit = FakeKit(log)
    var n = 0
    coordinator = CallCoordinator(
      kit: kit, scheduler: clock, emergencyNumber: { EmergencyNumbers.emergencyNumber(in: $0) }, isSignedIn: { true },
      newId: {
        n += 1
        return Harness.id(n)
      })
    kit.coordinator = coordinator
    engine.connect(coordinator)
    leg = EngineFakeLeg(incoming: false)
    host.onInvite = { [unowned self] in self.leg }
    told = []
  }

  @discardableResult
  private func place(_ number: String = "0355501234", waits: Bool = true) throws -> String {
    let id = try calls.place(number: number, callerId: nil, waits: waits)
    calls.whenSent(id) { [unowned self] in self.told.append($0?.code ?? "sent") }
    return id
  }

  private func go(_ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
    }
  }

  private var ends: [VpEndReason?] { host.events.filter { $0.state == .ended }.map(\.endReason) }

  // MARK: Accepted

  func testNothingIsSentBeforeCallKitPerformsTheStart() throws {
    let id = try place()
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(log.lines, ["request start1 0355501234"])
    XCTAssertEqual(host.events.map(\.state), [.dialling])
    XCTAssertTrue(calls.hasLiveCall, "the connection stays open for it")
    XCTAssertFalse(calls.hasDialledCall)
    XCTAssertEqual(host.order.filter { $0 == "prepareAudio" }, [])
    XCTAssertEqual(told, [])

    log.clear()
    clock.advance(1)
    kit.performRequests()
    XCTAssertEqual(host.invites, ["sip:0355501234@democo.sip.example.com"])
    XCTAssertEqual(host.order.filter { $0 == "prepareAudio" }.count, 1, "before the start is fulfilled")
    XCTAssertEqual(log.lines, ["perform start1 0355501234 fulfilled", "update 1 0355501234"])
    XCTAssertEqual(told, ["sent"])
    XCTAssertEqual(Set(host.events.map(\.id)), [id])

    clock.advance(60)
    XCTAssertEqual(calls.state(of: id), .dialling, "CallKit's time limit is over")
    log.clear()
    go(.outgoingInit, .outgoingProgress, .outgoingRinging)
    XCTAssertEqual(log.lines, ["connecting 1"])
    go(.connected, .streamsRunning)
    XCTAssertEqual(log.lines, ["connecting 1", "connected 1"], "the call's time counts from the answer")
    go(.end, .released)
    XCTAssertEqual(log.lines.last, "ended 1 remoteEnded")
    XCTAssertEqual(host.invites.count, 1)
  }

  func testMutedWhileItWaits() throws {
    try place()
    try calls.setMuted(true)
    XCTAssertEqual(log.count("request mute1 true"), 0)
    kit.performRequests()
    XCTAssertTrue(host.isMuted, "before any sound")
    XCTAssertEqual(log.count("request mute1 true"), 1)
    kit.performRequests()
    XCTAssertTrue(host.isMuted)
  }

  func testAMuteGoesWithACallThatNeverWentOut() throws {
    let id = try place()
    try calls.setMuted(true)
    try calls.hangUp(id)
    XCTAssertFalse(host.isMuted)
  }

  func testItAsksCallKitOnlyOnceRegistered() throws {
    host.isRegistered = false
    host.registrationMayCome = true
    let id = try place()
    clock.advance(9)
    XCTAssertEqual(log.lines, [])
    host.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
    clock.advance(0)
    XCTAssertEqual(log.lines, ["request start1 0355501234"])
    XCTAssertEqual(host.invites, [])
    clock.advance(4)
    kit.performRequests()
    XCTAssertEqual(host.invites.count, 1, "the wait for the registration is over: only CallKit's counts")
    XCTAssertEqual(told, ["sent"])
    XCTAssertEqual(Set(host.events.map(\.id)), [id])
  }

  /// The model found this one: the second answer gave CallKit another 5 seconds.
  func testRegisteredTwiceAsksCallKitOnce() throws {
    host.isRegistered = false
    host.registrationMayCome = true
    try place()
    host.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
    calls.registrationChanged(.ok, canRetry: false)
    clock.advance(3)
    calls.registrationChanged(.ok, canRetry: false)
    clock.advance(2)
    XCTAssertEqual(ends, [.failed])
    XCTAssertEqual(log.lines, ["request start1 0355501234"])
  }

  func testWithoutCallKitItGoesOutAtOnce() throws {
    calls.reporting = nil
    try place()
    XCTAssertEqual(host.invites.count, 1)
    XCTAssertEqual(told, ["sent"])
    host.onInvite = { nil }
    XCTAssertThrowsError(try calls.place(number: "200", callerId: nil))
    host.isRegistered = false
    host.registrationMayCome = true
    go(.end, .released)
    try place()
    host.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
    clock.advance(0)
    XCTAssertEqual(told, ["sent", "invalid_state"])
  }

  // MARK: Not accepted

  func testCallKitRefuses() throws {
    kit.acceptRequests = false
    let id = try place()
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(host.order.filter { $0 == "prepareAudio" }, [])
    XCTAssertEqual(ends, [.failed])
    XCTAssertEqual(told, ["invalid_state"], "also asked after it was over")
    XCTAssertFalse(calls.hasLiveCall)
    XCTAssertEqual(log.lines, ["request start1 0355501234"], "CallKit never had it")
    calls.whenSent(id) { XCTAssertNotNil($0) }

    kit.acceptRequests = true
    try place("200")
    kit.performRequests()
    XCTAssertEqual(host.invites, ["sip:200@democo.sip.example.com"], "the next one is not affected")
    XCTAssertEqual(told, ["invalid_state", "sent"])
  }

  func testCallKitDoesNotAnswer() throws {
    try place()
    clock.advance(4.9)
    XCTAssertEqual(ends, [])
    clock.advance(0.1)
    XCTAssertEqual(ends, [.failed])
    XCTAssertEqual(told, ["invalid_state"])
    log.clear()
    kit.performRequests()
    XCTAssertEqual(log.lines, ["perform start1 0355501234 failed"], "too late")
    clock.advance(60)
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(ends, [.failed])
  }

  /// The user taps again, and only then does CallKit perform the first start.
  func testTheOneBeforeItNeverGoesOutBehindASecondTry() throws {
    try place()
    clock.advance(5)
    XCTAssertEqual(told, ["invalid_state"])
    try place()
    kit.performRequests()
    XCTAssertEqual(host.invites.count, 1)
    XCTAssertEqual(
      log.lines.filter { $0.hasPrefix("perform") },
      ["perform start1 0355501234 failed", "perform start2 0355501234 fulfilled"])
    XCTAssertEqual(told, ["invalid_state", "sent"])
    clock.advance(60)
    XCTAssertEqual(host.invites.count, 1)
  }

  func testAnAppSuspendedMeanwhileDoesNotCallLater() throws {
    try place()
    clock.suspended = true
    clock.advance(600)
    kit.performRequests()
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(log.lines.last, "perform start1 0355501234 failed")
    XCTAssertEqual(ends, [.failed])
  }

  func testHangingUpInTheAppWhileItWaits() throws {
    let id = try place()
    log.clear()
    try calls.hangUp(id)
    XCTAssertEqual(ends, [.local])
    XCTAssertEqual(told, ["sent"], "no error: the user ended it")
    kit.performRequests()
    clock.advance(60)
    XCTAssertEqual(log.lines, ["perform start1 0355501234 failed"], "CallKit is told once")
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(ends, [.local])
  }

  func testHangingUpInCallKitWhileItWaits() throws {
    try place()
    coordinator.performEnd(Harness.id(1), log.done("end"))
    kit.performRequests()
    clock.advance(60)
    XCTAssertEqual(log.lines, ["request start1 0355501234", "end fulfilled", "perform start1 0355501234 failed"])
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(ends, [.local])
    XCTAssertEqual(told, ["sent"])
  }

  func testCallKitStartsOver() throws {
    try place()
    coordinator.providerReset()
    XCTAssertEqual(ends, [.failed])
    XCTAssertEqual(host.invites, [])
  }

  // MARK: Checked again when CallKit answers

  func testWhatChangedMeanwhileIsNoticed() async throws {
    let cases: [(change: () -> Void, reason: VpEndReason, code: String)] = [
      ({ self.host.isRegistered = false }, .networkLost, "not_registered"),
      ({ self.host.isRunning = false }, .networkLost, "not_registered"),
      ({ self.host.microphoneGranted = false }, .failed, "microphone_denied"),
      ({ self.host.isSrtpOnly = false }, .failed, "invalid_state"),
      ({ self.calls.refuseNewCalls(true) }, .failed, "invalid_state"),
      ({ self.host.onInvite = { nil } }, .failed, "invalid_state"),
    ]
    for (i, c) in cases.enumerated() {
      try await setUp()
      try place()
      c.change()
      kit.performRequests()
      XCTAssertEqual(ends, [c.reason], "\(i)")
      XCTAssertEqual(told, [c.code], "\(i)")
      XCTAssertEqual(log.lines.last, "perform start1 0355501234 failed", "\(i)")
      XCTAssertFalse(calls.hasLiveCall, "\(i)")
      if i < 5 { XCTAssertEqual(host.invites, [], "\(i)") }
    }
  }

  func testAnythingWrongAlreadyNeverReachesCallKit() {
    host.isSrtpOnly = false
    XCTAssertThrowsError(try place())
    host.isSrtpOnly = true
    host.microphoneGranted = false
    XCTAssertThrowsError(try place()) { XCTAssertEqual($0 as? VpEngineError, .microphoneDenied) }
    host.microphoneGranted = true
    host.isRegistered = false
    XCTAssertThrowsError(try place()) { XCTAssertEqual($0 as? VpEngineError, .notRegistered) }
    XCTAssertEqual(log.lines, [])
    XCTAssertEqual(host.events, [])
  }

  func testANewCoreMeanwhileEndsIt() throws {
    try place()
    calls.engineStopped(restarting: true)
    coordinator.engineStopped(restarting: true)
    XCTAssertEqual(ends, [.networkLost])
    XCTAssertEqual(told, ["not_registered"])
    kit.performRequests()
    XCTAssertEqual(host.invites, [])
  }

  // MARK: More than one

  func testASecondTapIsOneCall() throws {
    try place()
    XCTAssertThrowsError(try place()) { XCTAssertEqual(($0 as? VpEngineError)?.code, "invalid_state") }
    kit.performRequests()
    XCTAssertEqual(host.invites.count, 1)
    XCTAssertEqual(log.lines.filter { $0.hasPrefix("request start") }.count, 1)
  }

  func testASecondCallWithOneOnHold() throws {
    let first = try place()
    kit.performRequests()
    go(.outgoingInit, .outgoingProgress, .connected, .streamsRunning)
    try calls.hold(first)
    go(.pausing, .paused)
    kit.performRequests()
    let held = leg!
    leg = EngineFakeLeg(incoming: false)
    try place("200")
    XCTAssertEqual(host.invites.count, 1)
    kit.performRequests()
    XCTAssertEqual(host.invites.count, 2)
    XCTAssertEqual(held.did, ["pause"])
    XCTAssertEqual(calls.state(of: first), .heldByMe)
  }

  /// The first call is as it was: nothing of it was touched for the second.
  func testARefusedSecondCallLeavesTheFirstAlone() throws {
    let first = try place()
    kit.performRequests()
    go(.outgoingInit, .outgoingProgress, .connected, .streamsRunning)
    kit.acceptRequests = false
    try place("200")
    XCTAssertEqual(calls.state(of: first), .connected)
    XCTAssertEqual(leg.did, [])
    XCTAssertEqual(host.invites.count, 1)
  }

  // MARK: Started by the phone

  func testACallFromSiriStartsOnce() throws {
    var outcomes: [SystemCallOutcome] = []
    coordinator.startFromSystem("+61 3 5550 1234") { outcomes.append($0) }
    XCTAssertEqual(outcomes, [], "CallKit hasn't said yet")
    kit.performRequests()
    clock.advance(60)
    XCTAssertEqual(outcomes, [.placed(callId: "c1")])
    XCTAssertEqual(host.invites.count, 1)
    XCTAssertEqual(log.lines.filter { $0.hasPrefix("request start") }.count, 1)
  }

  func testACallFromSiriThatIsRefused() throws {
    kit.acceptRequests = false
    var outcomes: [SystemCallOutcome] = []
    coordinator.startFromSystem("+61 3 5550 1234") { outcomes.append($0) }
    clock.advance(60)
    guard case .failed(let error)? = outcomes.first else { return XCTFail("\(outcomes)") }
    XCTAssertEqual(error.code, "invalid_state")
    XCTAssertEqual(outcomes.count, 1)
    XCTAssertEqual(host.invites, [])
  }

  // MARK: Emergency numbers

  func testAnEmergencyNumberReachesNeitherCallKitNorAnInvite() throws {
    for number in ["000", "112", "106", "+61 000", "1831 000"] {
      for waits in [true, false] {
        XCTAssertThrowsError(try place(number, waits: waits)) {
          XCTAssertEqual($0 as? VpEngineError, .emergencyUseDialler)
        }
      }
    }
    // Ahead of the call that is starting, too.
    try place()
    XCTAssertThrowsError(try place("000")) { XCTAssertEqual($0 as? VpEngineError, .emergencyUseDialler) }
    XCTAssertEqual(log.lines, ["request start1 0355501234"])
    // The app opens the dialler and drops what waits (IOS-42).
    calls.cancelWaiting()
    kit.performRequests()
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(ends, [.local])
  }
}
