import XCTest

@testable import VpCore

/// `call_cancelled` as a VoIP push, with its call's pushId. iOS wants a report
/// for this one too.
@MainActor final class CallCoordinatorCancelTests: XCTestCase {
  func testACancelEndsTheWaitingCallOnce() {
    let h = Harness()
    h.push("p1")
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "ended 1 remoteEnded", "push done"])
    h.clock.advance(20)
    XCTAssertEqual(h.log.count("ended 1 remoteEnded"), 1)
  }

  func testACancelEndsTheRingingCallHereOnly() {
    let h = Harness()
    h.push("p1")
    h.invite("a", name: "Mia", push: "p1")
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 Mia", "ended 1 remoteEnded", "engine decline a", "push done"])
  }

  func testACancelAfterSipEndedTheCallChangesNothing() {
    let h = Harness()
    h.push("p1")
    h.invite("a", push: "p1")
    h.coordinator.ended(callId: "a", reason: .remote)
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 2 Incoming call", "ended 2 remoteEnded", "push done"])
  }

  func testACancelNeverEndsAnAnsweredCall() {
    let h = Harness()
    h.push("p1")
    h.invite("a", push: "p1")
    h.answer(1)
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 +61255501234", "push done"], "answered, not up yet")
    h.coordinator.connected(callId: "a")
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 +61255501234", "push done"])
  }

  func testACallAnsweredInTheAppIsSafeToo() {
    let h = Harness()
    h.push("p1")
    h.invite("a", push: "p1")
    h.coordinator.connected(callId: "a")
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 +61255501234", "push done"])
  }

  /// CallKit is slow to take the report, and the user answers meanwhile.
  func testACallAnsweredWhileTheCancelIsReportedGoesOn() {
    let h = Harness()
    h.push("p1")
    h.invite("a", push: "p1")
    h.kit.holdReports = true
    h.cancel("p1")
    h.answer(1)
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["push done"])
  }

  func testAnAnswerStillWaitingForItsInviteIsOver() {
    let h = Harness()
    h.push("p1")
    h.answer(1)
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "answer1 failed", "ended 1 remoteEnded", "push done"])
  }

  func testACancelledCallDoesNotRingWhenItsPushComesLast() {
    let h = Harness()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "ended 1 remoteEnded", "push done"])
    h.clock.advance(CallCoordinator.endedPushLifetime)
    h.log.clear()
    h.push("p1")
    XCTAssertEqual(h.log.lines.prefix(3), ["report 2 Incoming call", "ended 2 remoteEnded", "push done"])
  }

  func testItIsForgottenAfterAMinuteWhateverTheClockSays() {
    let h = Harness()
    h.cancel("p1")
    h.clock.error = 7200
    h.push("p1")
    XCTAssertEqual(h.log.count("ended 2 remoteEnded"), 1, "a clock set forward changes nothing")
    h.cancel("p2")
    h.clock.advance(CallCoordinator.endedPushLifetime + 1)
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.prefix(2), ["report 4 Incoming call", "push done"])
  }

  func testTheMemoryIsBounded() {
    let h = Harness()
    for n in 1...65 { h.cancel("c\(n)") }
    h.log.clear()
    h.push("c2")
    h.push("c1")
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("ended") }.count, 1, "only the oldest is forgotten")
  }

  /// A call that rang by its INVITE and ended, and whose own push comes after.
  func testALatePushForACallThatIsOverDoesNotRing() {
    let h = Harness()
    h.invite("a", push: "p1")
    h.coordinator.ended(callId: "a", reason: .remote)
    h.clock.advance(30)
    h.log.clear()
    h.push("p1")
    XCTAssertEqual(h.log.lines.prefix(3), ["report 2 Incoming call", "ended 2 remoteEnded", "push done"])
  }

  // ---- an INVITE after the cancel

  /// It is really there, so the caller may be too; SIP's CANCEL ends it if not.
  func testAnInviteAfterTheCancelRings() {
    for header in ["p1", nil] {
      let h = Harness()
      h.push("p1")
      h.cancel("p1")
      h.log.clear()
      h.invite("a", name: "Mia", push: header)
      XCTAssertEqual(h.log.lines, ["report 2 Mia"])
      // The same cancel again is no news.
      h.log.clear()
      if header != nil { h.cancel("p1") }
      XCTAssertEqual(h.log.count("ended 2 remoteEnded"), 0)
    }
  }

  // ---- the right call

  /// The contract's ids are lower case on both sides, and are compared as they are.
  func testAnIdInAnotherCaseIsAnotherCall() {
    let id = "5e0c1a52-3b0f-4d6e-8a51-0c8e5f1d2a01"
    let h = Harness()
    h.push(id)
    h.log.clear()
    h.cancel(id.uppercased())
    XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "push done"], "reported (IOS-37), and nothing ends")
    h.log.clear()
    h.invite("a", name: "Mia", push: id.uppercased())
    XCTAssertEqual(h.log.lines, ["report 2 Mia"], "not the call that waits")
    h.log.clear()
    h.invite("b", name: "Sam", push: id)
    XCTAssertEqual(h.log.lines, ["update 1 Sam"])
  }

  func testACancelForAnotherCallEndsNothing() {
    let h = Harness()
    h.push("p1")
    h.invite("a", name: "Mia", push: "p1")
    h.log.clear()
    h.cancel("p2")
    XCTAssertEqual(h.log.lines, ["report 1 Mia", "push done"])
  }

  /// One nameless call was shown for two pushes.
  func testTheOtherCallGoesOnWaiting() {
    for (gone, left) in [("p1", "p2"), ("p2", "p1")] {
      let h = Harness()
      h.push("p1")
      h.push("p2")
      h.log.clear()
      h.cancel(gone)
      XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "push done"], gone)
      h.log.clear()
      h.cancel(left)
      XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "ended 1 remoteEnded", "push done"], left)
    }
  }

  /// No header: the INVITE may be another call's that beat its own push here, so
  /// it is left to SIP.
  func testAnInviteThatNamedNoPushIsNotEnded() {
    let h = Harness()
    h.push("p1")
    h.invite("b", name: "Sam")
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 Sam", "push done"])
    h.coordinator.ended(callId: "b", reason: .remote)
    XCTAssertEqual(h.log.lines.last, "ended 1 remoteEnded")
  }

  // ---- iOS in the way

  func testACancelForACallAFocusHidEndsItInTheEngine() {
    let h = Harness()
    h.kit.refusal = .focus
    h.push("p1")
    h.invite("a", push: "p1")
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 3 Incoming call", "engine decline a", "push done"])
  }

  func testACancelBeforeCallKitTookTheCall() {
    let h = Harness()
    h.kit.holdReports = true
    h.push("p1")
    h.cancel("p1")
    h.log.clear()
    h.kit.completeReports()
    XCTAssertEqual(h.log.lines, ["push done", "ended 1 remoteEnded", "push done"])
  }

  func testACallDeclinedWhileTheCancelIsReportedEndsOnce() {
    let h = Harness()
    h.push("p1")
    h.kit.holdReports = true
    h.cancel("p1")
    h.end(1)
    h.log.clear()
    h.kit.completeReports()
    // The user took it off the screen, so CallKit takes the report after all.
    XCTAssertEqual(h.log.lines, ["ended 1 remoteEnded", "push done"])
  }

  func testACancelSignedOutIsStillReported() {
    let h = Harness()
    h.signedIn = false
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "ended 1 remoteEnded", "push done"])
  }

  /// The user signed out while the call was on the screen.
  func testACancelSignedOutStillClearsItsCall() {
    let h = Harness()
    h.push("p1")
    h.signedIn = false
    h.log.clear()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 Incoming call", "ended 1 remoteEnded", "push done"])
  }

  func testACancelDuringACallWeMadeEndsNothing() {
    let h = Harness()
    h.outgoingCall()
    h.cancel("p1")
    XCTAssertEqual(h.log.lines, ["report 1 +61255501234", "push done"])
  }

  func testACancelledSecondCallLeavesTheFirstAlone() {
    let h = Harness()
    h.connectedCall("a", push: "p1")
    h.push("p2")
    h.invite("b", name: "Mia", push: "p2")
    h.log.clear()
    h.cancel("p2")
    XCTAssertEqual(h.log.lines, ["report 2 Mia", "ended 2 remoteEnded", "engine decline b", "push done"])
  }

  // ---- the switch for a report that Apple doesn't count when it is refused

  func testTheReleaseUsesTheCallsOwnId() {
    XCTAssertEqual(Harness().coordinator.repeatReport, .callsOwn)
  }

  func testAFreshReportIsEndedAndSoIsTheRingingCall() {
    for how in [PushRepeatReport.freshWhileRinging, .alwaysFresh] {
      let h = Harness()
      h.coordinator.repeatReport = how
      h.push("p1")
      h.log.clear()
      h.cancel("p1")
      XCTAssertEqual(
        h.log.lines, ["report 2 Incoming call", "ended 2 remoteEnded", "ended 1 remoteEnded", "push done"])
    }
  }

  func testARepeatedPushIsFreshTooAndTheCallRingsOn() {
    let h = Harness()
    h.coordinator.repeatReport = .freshWhileRinging
    h.push("p1")
    h.log.clear()
    h.push("p1")
    XCTAssertEqual(h.log.lines.prefix(3), ["report 2 Incoming call", "ended 2 answeredElsewhere", "push done"])
    XCTAssertEqual(h.log.count("ended 1 answeredElsewhere"), 0)
  }

  func testAnAnsweredCallGoesOnWhicheverIdIsUsed() {
    for (how, report) in [
      (PushRepeatReport.freshWhileRinging, ["report 1 +61255501234", "push done"]),
      (.alwaysFresh, ["report 2 +61255501234", "ended 2 remoteEnded", "push done"]),
    ] {
      let h = Harness()
      h.coordinator.repeatReport = how
      h.push("p1")
      h.invite("a", push: "p1")
      h.answer(1)
      h.log.clear()
      h.cancel("p1")
      XCTAssertEqual(h.log.lines, report)
    }
  }
}
