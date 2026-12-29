import XCTest

@testable import VpCore

/// The person answers a push's call before its INVITE is here. Registering ends a call
/// with no INVITE 4 s later, but not one that somebody waits on: that one has 13 s from
/// the push, and one nobody answers 10 s at most.
@MainActor final class AnsweredBeforeInviteTests: XCTestCase {
  private let whole = CallCoordinator.answeredInviteTimeout
  private let early = CallCoordinator.inviteAfterRegistering

  /// Each way to it: answered and registered, at these times after the push.
  private let orders: [(name: String, answered: Double, registered: [Double])] = [
    ("answered, then registered", 0.5, [1]),
    ("registered, then answered", 2, [1]),
    ("answered as the 4 s end", 4.9, [1]),
    ("registered again and again", 2, [1, 2.5, 3, 5, 8]),
    ("never registered", 1, []),
    ("answered as the 10 s end", 9.9, []),
  ]
  /// `until` is counted from the push.
  private func waiting(_ order: (name: String, answered: Double, registered: [Double]), until: Double) -> Harness {
    let h = Harness()
    h.push("p1")
    let steps = [(order.answered, true)] + order.registered.map { ($0, false) }
    for (at, isAnswer) in steps.sorted(by: { $0.0 < $1.0 }) where at <= until {
      h.clock.advance(at - h.clock.now)
      if isAnswer { h.answer(1) } else { h.coordinator.registered() }
    }
    h.clock.advance(until - h.clock.now)
    return h
  }

  func testAnInviteWithinTheWholeTimeIsAnsweredAtOnce() {
    for order in orders {
      for at in [5.1, 8, 9.95, 11, 12.9] where at > order.answered {
        for push in ["p1", nil] {
          let h = waiting(order, until: at)
          h.log.clear()
          h.invite("a", push: push)
          XCTAssertEqual(
            h.log.lines, ["update 1 +61255501234", "engine answer a", "answer1 fulfilled"], "\(order.name), INVITE at \(at)")
          h.coordinator.connected(callId: "a")
          h.clock.advance(100)
          XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") }, order.name)
          XCTAssertTrue(h.coordinator.hasCalls)
        }
      }
    }
  }

  func testWithNoInviteItFailsWhenTheWholeTimeIsUp() {
    for order in orders {
      let h = waiting(order, until: whole - 0.1)
      XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("ended") || $0 == "answer1 failed" }, order.name)
      XCTAssertEqual(h.log.count("awake false"), 0, order.name)
      h.log.clear()
      h.clock.advance(0.1)
      // The background time ends after the call, not before.
      XCTAssertEqual(h.log.lines, ["answer1 failed", "ended 1 failed", "awake false"], order.name)
      XCTAssertFalse(h.coordinator.hasCalls)
      h.clock.advance(100)
      XCTAssertEqual(h.clock.pending, 0)
    }
  }

  /// It isn't lost, and isn't taken for a repeat. Its push has been, so the next one is
  /// another call's.
  func testAnInviteAfterThatRingsAsANewCall() {
    for push in ["p1", nil] {
      let h = waiting(orders[1], until: whole + 1)
      h.log.clear()
      h.invite("a", push: push)
      XCTAssertEqual(h.log.lines, ["report 2 +61255501234"])
      h.answer(2)
      h.log.clear()
      h.push("p2")
      XCTAssertEqual(h.log.lines.first, "report 3 Incoming call")
    }
  }

  func testTheLongerTimeIsOnlyForAnAnsweredCall() {
    XCTAssertEqual(CallCoordinator.inviteTimeout, 10)
    XCTAssertEqual(CallCoordinator.answeredInviteTimeout, 13)
    let h = Harness()
    h.push("p1")
    h.clock.advance(9.9)
    h.log.clear()
    h.clock.advance(0.1)
    XCTAssertEqual(h.log.lines, ["ended 1 unanswered", "awake false"])
  }

  /// A push that comes in the last seconds doesn't cut the background time short.
  func testAwakeForTheWholeWaitWhateverElseComes() {
    let h = waiting(orders[1], until: 2.5)
    h.push("p1")
    XCTAssertEqual(h.log.count("awake true"), 1)
    h.clock.advance(whole - 2.5 - 0.1)
    XCTAssertEqual(h.log.count("awake false"), 0)
    h.clock.advance(0.1)
    XCTAssertEqual(h.log.lines.suffix(3), ["answer1 failed", "ended 1 failed", "awake false"])
    // And the next push starts afresh.
    h.push("p2")
    h.log.clear()
    h.clock.advance(CallCoordinator.inviteTimeout)
    XCTAssertEqual(h.log.lines, ["ended 2 unanswered", "awake false"])
  }

  func testOneThatNobodyAnswersStillEndsAfterFourSeconds() {
    for registered in [[1.0], [1, 2]] {
      let h = Harness()
      h.push("p1")
      for at in registered {
        h.clock.advance(at - h.clock.now)
        h.coordinator.registered()
      }
      h.log.clear()
      h.clock.advance(early - 0.1)
      XCTAssertEqual(h.log.lines, [])
      h.clock.advance(0.1)
      XCTAssertEqual(h.log.lines, ["ended 1 remoteEnded"])
    }
  }

  func testACancelPushStillEndsItAtOnce() {
    let h = waiting(orders[1], until: 7)
    h.log.clear()
    h.cancel("p1")
    XCTAssertTrue(h.log.lines.contains("answer1 failed"))
    XCTAssertEqual(h.log.count("ended 1 remoteEnded"), 1)
    XCTAssertFalse(h.coordinator.hasCalls)
  }

  func testTheUsersOwnEndStillDeclinesTheInvite() {
    let h = waiting(orders[1], until: 7)
    h.end(1)
    h.log.clear()
    h.invite("a", push: "p1")
    XCTAssertEqual(h.log.lines, ["engine decline a"])
  }

  /// The phone's dialler has an emergency number: what waits is dropped, as ever.
  func testTheDiallerDropsItInTheLongerWaitToo() {
    for at in [2.5, 7] {
      let h = waiting(orders[1], until: at)
      h.log.clear()
      h.coordinator.cancelWaitingCall()
      XCTAssertEqual(h.log.lines, ["answer1 failed", "ended 1 failed"])
      h.log.clear()
      h.invite("a", push: "p1")
      XCTAssertEqual(h.log.lines, ["engine decline a"])
    }
  }

  /// CallKit's own limit for the answer, should it ever come first.
  func testCallKitGivingUpFirst() {
    let h = waiting(orders[1], until: 7)
    h.log.clear()
    h.coordinator.answerTimedOut(Harness.id(1))
    XCTAssertEqual(h.log.lines, ["ended 1 failed"], "a timed-out action is never completed")
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["report 2 +61255501234"])
    h.answer(2)
    h.log.clear()
    h.push("p2")
    XCTAssertEqual(h.log.lines.first, "report 3 Incoming call", "another call's")
  }

  /// As before: declined, and registered for 4 s with no INVITE. The next one that names
  /// no push is somebody else's.
  func testADeclinedOneIsStillForgottenAfterFourSeconds() {
    let h = Harness()
    h.push("p1")
    h.coordinator.registered()
    h.end(1)
    h.clock.advance(early)
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["report 2 +61255501234"])
  }

  /// Another push for the call that waits starts the time again, and the background
  /// time with it.
  func testAnotherPushStartsTheTimeAgain() {
    let h = waiting(orders[1], until: 7)
    h.push("p2")
    h.clock.advance(whole - 0.1)
    XCTAssertEqual(h.log.count("answer1 failed") + h.log.count("awake false"), 0)
    h.log.clear()
    h.clock.advance(0.1)
    XCTAssertEqual(h.log.lines, ["answer1 failed", "ended 1 failed", "awake false"])
  }
}
