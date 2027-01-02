import XCTest

@testable import VpCore

@MainActor final class WiringRulesTests: XCTestCase {
  // ---- a newer Flutter engine

  func testAnOldEngineNeverDetachesANewerOnesChannel() {
    final class Plugin {}
    let (old, new) = (Plugin(), Plugin())
    let channel = NewestOwner<String>()
    channel.attach("old", for: old)
    channel.attach("new", for: new)
    XCTAssertNil(channel.detach(old))
    XCTAssertEqual(channel.current, "new")
    XCTAssertEqual(channel.detach(new), "new")
    XCTAssertNil(channel.current)
    XCTAssertNil(channel.detach(new))
  }

  // ---- 000 from one of iOS's own screens. Links are compared, never opened.

  func testAnIpadExplainsAndAnIphoneOpensTheDialler() throws {
    for number in ["000", "112", "106", "+61 000"] {
      guard case .open(let link)? = EngineDialler.handoff(for: number, isPad: false) else { return XCTFail(number) }
      XCTAssertEqual(link, EngineDialler.emergencyLink(for: number))
      XCTAssertEqual(EngineDialler.handoff(for: number, isPad: true), .explain(EngineDialler.cannotCall), number)
    }
    XCTAssertNil(EngineDialler.handoff(for: "0355501234", isPad: false))
    XCTAssertNil(EngineDialler.handoff(for: "0355501234", isPad: true))
  }

  func testAnIpadIsToldByItsModel() {
    XCTAssertTrue(EngineDialler.isPad(model: "iPad", machine: "iPad14,1", onMac: false))
    XCTAssertTrue(EngineDialler.isPad(model: "iPhone", machine: "iPad14,1", onMac: false))
    XCTAssertTrue(EngineDialler.isPad(model: "iPad", machine: "", onMac: false))
    XCTAssertTrue(EngineDialler.isPad(model: "", machine: "arm64", onMac: true))
    for (model, machine) in [("iPhone", "iPhone16,1"), ("iPhone", "arm64"), ("", ""), ("iPod touch", "iPod9,1")] {
      XCTAssertFalse(EngineDialler.isPad(model: model, machine: machine, onMac: false), machine)
    }
  }

  // ---- a call of ours that waits, and then 000

  private final class Engine: VpCallControlling {
    let host = EngineFakeHost()
    let calls: EngineCalls
    init(_ clock: VpScheduling) {
      calls = EngineCalls(host: host, scheduler: clock)
      host.isRegistered = false
      host.registrationMayCome = true
    }
    func placeCall(number: String, callerId: String?) throws -> String {
      try calls.place(number: number, callerId: callerId)
    }
    func startCall(callId: String) throws { try calls.startCall(callId) }
    func startRefused(callId: String) { calls.startRefused(callId) }
    func whenSent(callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void) { calls.whenSent(callId, done) }
    var hasLiveCall: Bool { calls.hasLiveCall }
    func wakeForPush(pushId: String?) {}
    func answer(callId: String) throws {}
    func decline(callId: String) throws {}
    func hangUp(callId: String) throws {}
    func rangOut(callId: String) {}
    func setHeld(callId: String, held: Bool) throws {}
    func keepOnHold(callId: String) throws {}
    func setMuted(_ muted: Bool) {}
    func sendDtmf(callId: String, digits: String) throws {}
    func audioSessionActivated() {}
    func audioSessionDeactivated() {}
  }

  /// `dialled`: the number the user goes to while two calls of ours wait. Answers
  /// how many INVITEs go out once the phone has registered.
  private func invitesAfter(_ dialled: String) throws -> Int {
    let clock = FakeClock()
    let engine = Engine(clock)
    let coordinator = CallCoordinator(
      kit: FakeKit(Log()), scheduler: clock, emergencyNumber: EmergencyNumbers.emergencyNumber(in:),
      isSignedIn: { true })
    coordinator.control = engine
    coordinator.startFromSystem("+61 2 5550 1234") { _ in }
    _ = try engine.calls.place(number: "+61355501234", callerId: nil, waits: true)
    XCTAssertEqual(engine.host.events.last?.state, .dialling)

    var cancelled = false
    EngineDialler.clearTheWay(for: dialled, scheduler: clock) {
      cancelled = true
      coordinator.cancelWaitingCall()
      engine.calls.cancelWaiting()
    }
    XCTAssertFalse(cancelled, "the dialler opens first")
    clock.advance(0)
    engine.host.isRegistered = true
    engine.calls.registrationChanged(.ok, canRetry: false)
    clock.advance(20)
    return engine.host.invites.count
  }

  func testNothingOfOursIsDialledOnceTheUserGoesTo000() throws {
    for number in ["000", "112", "106"] { XCTAssertEqual(try invitesAfter(number), 0, number) }
    XCTAssertEqual(try invitesAfter("+61355509999"), 1, "the same two, and no emergency: one at a time")
  }

  // ---- words

  private func dart(_ path: String) throws -> String {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<7 { root.deleteLastPathComponent() }
    let s = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    // Dart joins strings that stand side by side.
    return s.replacingOccurrences(of: "['\"]\\s+['\"]", with: "", options: .regularExpression)
  }

  /// No new wording: each is one the app has already.
  func testTheWordsAreTheAppsOwn() throws {
    XCTAssertTrue(try dart("lib/emergency/emergency.dart").contains(EngineDialler.cannotCall))
    let calls = try dart("lib/calls/call_actions.dart")
    XCTAssertTrue(calls.contains(EngineSystemCallFailure.words(.notRegistered).title))
    for error in [nil, .invalidState("x"), .noSuchCall("x")] as [VpEngineError?] {
      XCTAssertTrue(calls.contains(EngineSystemCallFailure.words(error).title))
    }
    let sheet = try dart("lib/screens/calls/microphone_sheet.dart")
    let mic = EngineSystemCallFailure.words(.microphoneDenied)
    XCTAssertTrue(sheet.contains(mic.title))
    XCTAssertTrue(sheet.contains(try XCTUnwrap(mic.text)))
  }
}
