import XCTest

@testable import VpCore

/// From a review of a call that rings out, and of one answered before its INVITE.
@MainActor final class RingOutReviewTests: XCTestCase {
  private func rangOut(_ phone: CallsTogether, _ number: String, _ id: String) throws -> CallsTogether.Leg {
    let leg = phone.invited(number)
    leg.sipCallId = id
    phone.minuteIsUp(try XCTUnwrap(phone.screen(leg)))
    return leg
  }

  // ---- A

  /// The CANCEL is lost with the connection. The edge gives up on the phone 60 s after
  /// its INVITE, so nobody waits for an answer long before liblinphone's 600 s.
  func testAHiddenCallDoesntOutliveTheEdge() throws {
    let phone = CallsTogether()
    let leg = try rangOut(phone, "202", "one")
    phone.clock.advance(30)
    phone.turn()
    XCTAssertEqual(leg.did, ["480"], "still ringing in liblinphone, unseen")
  }

  func testTheNextCallersRingAndAreAnsweredWithTwoHidden() throws {
    let phone = CallsTogether()
    // Both in the same minute: a hidden one has 20 seconds.
    let first = phone.invited("202"), second = phone.invited("203")
    for leg in [first, second] { phone.minuteIsUp(try XCTUnwrap(phone.screen(leg))) }
    for number in ["204", "205"] {
      let next = phone.up(number)
      phone.settle()
      XCTAssertTrue(next.hearsUs)
      phone.over(next)
      phone.settle()
    }
    XCTAssertFalse(first.hearsUs || second.hearsUs)
    XCTAssertEqual(first.did + second.did, [])
    XCTAssertEqual(phone.faults, [])
  }

  func testASignOutTellsEachHiddenCall480AndNothingElse() throws {
    let phone = CallsTogether()
    let first = try rangOut(phone, "202", "one")
    let copy = CallsTogether.Leg(phone, incoming: true, number: "202")
    copy.sipCallId = "one"
    copy.go(.incomingReceived)
    let live = phone.up("203")
    phone.settle()
    XCTAssertTrue(phone.calls.refuseRinging())
    XCTAssertEqual(first.did, ["480"])
    XCTAssertEqual(copy.did, ["480"])
    XCTAssertFalse(live.did.contains("480"))
    copy.go(.released)
    phone.turn()
    XCTAssertTrue(phone.calls.refusalsAreOut)
  }

  // ---- B

  /// 8 s at the edge, and 1 to 3 s more: the person has answered, and the INVITE comes.
  func testAnAnsweredCallTakesAnInviteAfterElevenSeconds() {
    for answered in [2.0, 9.5] {
      let h = Harness()
      h.push("p1")
      h.clock.advance(1)
      if answered < 9 { h.coordinator.registered() }
      h.clock.advance(answered - 1)
      h.answer(1)
      h.clock.advance(11 - answered)
      h.log.clear()
      h.invite("a", push: "p1")
      XCTAssertEqual(
        h.log.lines, ["update 1 +61255501234", "engine answer a", "answer1 fulfilled"], "answered at \(answered)")
    }
  }

  func testARefusedAccountEndsAnAnsweredCallAtOnce() {
    let h = Harness()
    h.push("p1")
    h.answer(1)
    h.log.clear()
    h.coordinator.pushCannotConnect()
    XCTAssertEqual(h.log.lines, ["answer1 failed", "ended 1 failed"])
  }

  /// Two callers, one nameless screen, answered. The second's INVITE comes first.
  func testTheOtherCallersInviteFirst() {
    let h = Harness()
    h.push("p1")
    h.answer(1)
    h.clock.advance(3)
    h.push("p2")
    h.log.clear()
    h.invite("b", push: "p2")
    h.invite("a", push: "p1")
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("engine answer") }, ["engine answer b"])
    XCTAssertEqual(h.log.lines.last, "report 2 +61255501234", "the first caller still rings")
  }
}
