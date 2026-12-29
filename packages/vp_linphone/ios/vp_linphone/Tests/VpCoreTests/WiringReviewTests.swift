import XCTest

@testable import VpCore

/// Faults found in the review of the launch, push and notification paths, now
/// fixed.
@MainActor final class WiringReviewTests: XCTestCase {

  // ---- PushKit

  private final class Registry: PushCallRegistering {
    var asked = 0
    func registerForCalls() { asked += 1 }
  }

  /// PushKit gave no token at the first sign-in (no network at that moment, or
  /// Apple's answer never came). PKPushRegistryDelegate has no "failed" method,
  /// so nothing tells the app. Each later chance (the app asks `voipToken` or
  /// registers) must ask PushKit again, as `AlertTokenKeeper.shouldAskAgain`
  /// does for the ordinary token.
  func testAPhoneWithNoTokenAsksPushKitAgain() throws {
    let registry = Registry()
    let token = PushCallToken()
    let pushes = PushCallRegistration(registry: registry, token: token)
    pushes.signedIn()
    XCTAssertNil(token.current)
    pushes.signedIn()
    XCTAssertEqual(registry.asked, 2)
  }

  /// Signed out with no network, so Apple and the platform may both still have
  /// the token. The app is then ended, and a call push starts it. A launch that
  /// registers for nothing has nobody to take that push, so no call is reported
  /// (IOS-8, IOS-23).
  func testALaunchAfterASignOutCanStillTakeAPush() throws {
    let before = Registry()
    let pushes = PushCallRegistration(registry: before, token: PushCallToken())
    pushes.signedIn()
    pushes.signedOut()

    let after = Registry()
    PushCallRegistration(registry: after, token: PushCallToken()).launched(signedIn: false)
    XCTAssertEqual(after.asked, 1)
  }

  // ---- a call from a contact's card that starts the app

  /// The real call rules behind the coordinator, with the Core not up yet.
  private final class ColdEngine: VpCallControlling {
    let host = EngineFakeHost()
    let clock = EngineTestClock()
    lazy var calls = EngineCalls(host: host, scheduler: clock)
    var wakes = 0

    init() {
      host.isRunning = false
      host.isRegistered = false
      host.domain = nil
    }
    func placeCall(number: String, callerId: String?) throws -> String {
      try calls.place(number: number, callerId: callerId)
    }
    func startCall(callId: String) throws { try calls.startCall(callId) }
    func startRefused(callId: String) { calls.startRefused(callId) }
    func whenSent(callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void) { calls.whenSent(callId, done) }
    /// `EngineLink.push` starts the Core and registers the stored account.
    var hasLiveCall: Bool { calls.hasLiveCall }
    func wakeForPush(pushId: String?) {
      wakes += 1
      host.isRunning = true
      host.isRegistered = true
      host.domain = "democo.sip.example.com"
    }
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

  func testACallThatStartsTheAppWaitsForTheEngine() throws {
    let engine = ColdEngine()
    let clock = FakeClock()
    let coordinator = CallCoordinator(
      kit: FakeKit(Log()), scheduler: clock, emergencyNumber: EmergencyNumbers.emergencyNumber(in:),
      isSignedIn: { true })
    coordinator.control = engine
    var outcome: SystemCallOutcome?
    coordinator.startFromSystem("+61 2 5550 1234") { outcome = $0 }
    clock.advance(1)
    XCTAssertEqual(engine.wakes, 1)
    XCTAssertEqual(engine.host.invites.count, 1)
    guard case .placed = outcome else { return XCTFail("\(String(describing: outcome))") }
  }

  /// Not a fault: 000 from the same place needs no engine, even with none.
  func testAnEmergencyNumberThatStartsTheAppNeedsNoEngine() {
    let engine = ColdEngine()
    let coordinator = CallCoordinator(
      kit: FakeKit(Log()), scheduler: FakeClock(), emergencyNumber: EmergencyNumbers.emergencyNumber(in:),
      isSignedIn: { false })
    coordinator.control = engine
    var outcome: SystemCallOutcome?
    coordinator.startFromSystem("tel:000") { outcome = $0 }
    XCTAssertEqual(outcome, .useDialler(emergencyNumber: "000"))
    XCTAssertEqual(engine.wakes, 0)
    XCTAssertEqual(engine.host.invites, [])
  }

  // ---- signed_out

  /// `stop()` alone says nothing here: `dropAccount()` has removed the account it
  /// looks for. The Dart half is in test/review/ios_wiring_review_test.dart.
  func testSignOutByPushTellsTheAppTheEngineStopped() throws {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<3 { root.deleteLastPathComponent() }
    let s = try String(
      contentsOf: root.appendingPathComponent("Sources/vp_linphone/LinphoneEngine.swift"), encoding: .utf8)
    let start = try XCTUnwrap(s.range(of: "private func signOutFromPush() {"))
    let end = try XCTUnwrap(s.range(of: "\n  }\n", range: start.upperBound..<s.endIndex))
    XCTAssertTrue(s[start.upperBound..<end.lowerBound].contains(".cleared"))
  }
}
