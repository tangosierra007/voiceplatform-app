import XCTest

@testable import VpCore

/// Faults found in review, each now fixed. A test for a fault still there calls
/// `knownFault`, which skips it until the fix is in;
/// `VP_KNOWN_FAULTS=1 swift test --filter Review` runs those as well.
/// (XCTExpectFailure isn't in the Linux XCTest.)
func knownFault(_ reason: String) throws {
  try XCTSkipUnless(ProcessInfo.processInfo.environment["VP_KNOWN_FAULTS"] == "1", "known fault: \(reason)")
}

@MainActor final class CallCoordinatorReviewTests: XCTestCase {
  // ---- the wrong call declined

  /// Call A is declined before its INVITE, and its caller gives up, so that
  /// INVITE never comes. B's INVITE must not pay for it.
  func testDecliningOneCallNeverDeclinesTheNext() {
    let h = Harness()
    h.push("p1")
    h.end(1)
    h.push("p2")
    h.log.clear()
    h.invite("b", name: "Sam")
    XCTAssertEqual(h.log.lines, ["update 2 Sam"])
  }

  /// The same after iOS refused A's report.
  func testARefusedCallNeverDeclinesTheNext() {
    let h = Harness()
    h.kit.allowReports = false
    h.push("p1")
    h.kit.allowReports = true
    h.push("p2")
    h.log.clear()
    h.invite("b", name: "Sam")
    XCTAssertEqual(h.log.lines, ["update 2 Sam"])
  }

  // ---- Focus

  /// The push is reported as "Incoming call", with no number, so a Focus can't
  /// know a caller it allows. The INVITE has the number: iOS must be asked again.
  func testAFocusIsAskedAgainOnceTheCallerIsKnown() {
    let h = Harness()
    h.kit.allowReports = false
    h.push()
    h.kit.allowReports = true  // iOS allows this caller, now that it can tell.
    h.log.clear()
    h.invite("a", name: "Mia")
    XCTAssertEqual(h.log.lines, ["report 2 Mia"])
  }

  // ---- the microphone

  /// The microphone as the real engine has it: a new Core starts with it on.
  @MainActor private final class MicEngine: FakeEngine {
    var muted = false
    override func setMuted(_ muted: Bool) {
      self.muted = muted
      reporter?.muteChanged(muted)
    }
  }

  func testANewCoreIsAsMutedAsCallKitShows() {
    let log = Log()
    let kit = FakeKit(log)
    let engine = MicEngine(log)
    var count = 0
    let coordinator = CallCoordinator(
      kit: kit, scheduler: FakeClock(), emergencyNumber: EmergencyNumbers.emergencyNumber(in:), isSignedIn: { true },
      newId: {
        count += 1
        return Harness.id(count)
      })
    coordinator.control = engine
    engine.reporter = coordinator
    kit.coordinator = coordinator
    let caller = VpCallerDisplay(number: "201", name: nil)

    coordinator.incomingInvite(callId: "a", caller: caller)
    coordinator.performAnswer(Harness.id(1), log.done("answer"))
    coordinator.connected(callId: "a")
    coordinator.performMute(Harness.id(1), true, log.done("mute"))
    coordinator.pushArrived(.incomingCall(pushId: "p2", sentAt: nil)) {}
    coordinator.pushArrived(.incomingCall(pushId: "p3", sentAt: nil)) {}
    // The first of those is the push for "a", reported with its UUID, so this is
    // the second new call. (It was the third when a repeat got a UUID of its own.)
    let waiting = Harness.id(2)
    coordinator.engineStopped(restarting: true)
    engine.muted = false
    coordinator.engineStarted()
    coordinator.incomingInvite(callId: "b", caller: caller)
    coordinator.performAnswer(waiting, log.done("answer"))
    kit.performRequests()

    let shownMuted = log.lines.contains("perform mute2 true fulfilled")
    XCTAssertEqual(engine.muted, shownMuted, "CallKit shows muted: \(shownMuted), microphone muted: \(engine.muted)")
  }

  /// Muted, then unmuted in the app; before CallKit performs that, the user
  /// unmutes on the lock screen too, and mutes again in the app. CallKit ends up
  /// showing muted, so the microphone must be off.
  func testMuteOnBothScreensAtOnceEndsUpTheSame() {
    let h = Harness()
    h.connectedCall()
    h.mute(1, true)
    h.coordinator.muteChanged(true)
    h.coordinator.muteChanged(false)
    h.mute(1, false)
    h.coordinator.muteChanged(true)
    h.log.clear()
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines.last { $0.hasPrefix("perform mute1") }, "perform mute1 true fulfilled")
    XCTAssertNotEqual(h.log.lines.last { $0.hasPrefix("engine mute") }, "engine mute false", "shown muted, microphone on")
  }

  // ---- emergency numbers

  /// A call from Siri is waiting for the account when the user asks for 000.
  /// Nothing of ours may start while they are on that.
  func testAnEmergencyNumberStopsACallStillWaiting() {
    let h = Harness()
    h.engine.placeErrors = [.notRegistered]
    h.coordinator.startFromSystem("201") { _ in }
    h.log.clear()
    var outcome: SystemCallOutcome?
    h.coordinator.startFromSystem("tel:000") { outcome = $0 }
    XCTAssertEqual(outcome, .useDialler(emergencyNumber: "000"))
    h.clock.advance(20)
    XCTAssertEqual(h.log.lines, [], "no call of ours after an emergency number")
  }

  private func real(_ kit: FakeKit, _ engine: FakeEngine) -> CallCoordinator {
    // As VpCallSystem makes it.
    let coordinator = CallCoordinator(
      kit: kit, scheduler: FakeClock(), emergencyNumber: { EmergencyNumbers.emergencyNumber(in: $0) },
      isSignedIn: { true })
    coordinator.control = engine
    engine.reporter = coordinator
    kit.coordinator = coordinator
    return coordinator
  }

  /// Every row of the shared table, in every wrapping Siri, a car or Recents
  /// might use. Passes today.
  func testEveryEmergencyRowInEveryWrappingGoesToTheDialler() throws {
    let text = try String(contentsOf: Repo.file("packages/vp_linphone/test/fixtures/emergency_numbers.txt"), encoding: .utf8)
    let rows = text.components(separatedBy: "\n").filter { $0.hasPrefix("E\t") }.map { String($0.dropFirst(2)) }
    XCTAssertGreaterThan(rows.count, 250)
    let wrappings: [(String) -> String] = [
      { $0 }, { "tel:" + $0 }, { "TEL://" + $0 }, { "sip:" + $0 + "@example.com" }, { "sips:" + $0 + "@example.com;user=phone" },
      { "tel:" + $0 + ";phone-context=+61" }, { "tel:" + $0 + ",,1" },
      { "tel:" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0) },
      { $0.unicodeScalars.map { "\($0)\u{200E}" }.joined() },
      { String(String.UnicodeScalarView($0.unicodeScalars.map { ("0"..."9") ~= $0 ? Unicode.Scalar($0.value + 0xFEE0)! : $0 })) },
    ]
    for row in rows {
      for (n, wrap) in wrappings.enumerated() {
        let log = Log()
        let kit = FakeKit(log)
        let engine = FakeEngine(log)
        var outcome: SystemCallOutcome?
        real(kit, engine).startFromSystem(wrap(row)) { outcome = $0 }
        guard case .useDialler? = outcome else {
          XCTFail("'\(wrap(row))' (wrapping \(n)): \(String(describing: outcome))")
          continue
        }
        XCTAssertEqual(log.lines, [], "'\(wrap(row))' reached the engine or CallKit")
      }
    }
  }

  // ---- an old push

  /// A push held up on its way must not ring for a caller who has gone.
  func testAPushThatIsLongOverdueDoesNotRing() {
    let h = Harness()
    h.coordinator.pushArrived(.incomingCall(pushId: "p1", sentAt: "2020-01-01T00:00:00Z")) { h.log.add("push done") }
    XCTAssertEqual(h.log.lines.prefix(3).map { $0.split(separator: " ")[0] }, ["report", "ended", "push"])
  }
}
