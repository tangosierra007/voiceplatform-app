import XCTest

@testable import VpCore

/// An answer on iOS's screen that got lost on a real phone, and the call log had
/// nothing of it. Every way it can go says so now.
@MainActor final class AnswerLogTests: XCTestCase {
  private var said: [String] = []

  private func harness() -> Harness {
    let h = Harness()
    said = []
    h.coordinator.log = { [unowned self] in said.append($0) }
    return h
  }

  func testHeldUntilTheInvite() {
    let h = harness()
    h.push("p1")
    h.clock.advance(1)
    h.answer(1)
    XCTAssertEqual(said, ["iOS hands over an answer, 1 calls here", "answer held for the INVITE, 1000 ms after its push"])
    said = []
    h.clock.advance(2)
    h.invite("a", push: "p1")
    XCTAssertEqual(said, ["held answer: its INVITE is here, call a, 3000 ms after its push", "answer: call a answered"])
    said = []
    h.answer(1)
    XCTAssertEqual(said.last, "answer: call a was answered already")
  }

  func testAnsweredTwiceBeforeTheInvite() {
    let h = harness()
    h.push("p1")
    h.answer(1)
    h.answer(1)
    XCTAssertEqual(said.last, "answer held for the INVITE, 0 ms after its push, once more")
  }

  func testRefused() {
    let h = harness()
    h.answer(7)
    XCTAssertEqual(said, ["iOS hands over an answer, 0 calls here", "answer refused: no such call here"])
    h.outgoingCall()
    h.answer(1)
    XCTAssertEqual(said.last, "answer refused: an outgoing call")
    let other = harness()
    other.push("p1")
    other.end(1)
    other.answer(1)
    XCTAssertEqual(said.last, "answer refused: declined before its INVITE")
  }

  func testInTheEngine() {
    let h = harness()
    h.push("p1")
    h.invite("a", push: "p1")
    h.engine.failing = .notRegistered
    h.answer(1)
    XCTAssertEqual(said.last, "answer: the engine refused call a, and it ends")
    let other = harness()
    other.invite("b")
    other.coordinator.connected(callId: "b")
    other.answer(1)
    XCTAssertEqual(said.last, "answer: call b was answered in the app")
  }

  func testNoInviteComes() {
    let h = harness()
    h.push("p1")
    h.answer(1)
    said = []
    h.clock.advance(CallCoordinator.answeredInviteTimeout)
    XCTAssertEqual(said, ["held answer dropped: its call is over, 13000 ms after its push, and no INVITE came"])
    let other = harness()
    other.push("p1")
    other.answer(1)
    said = []
    other.coordinator.answerTimedOut(Harness.id(1))
    XCTAssertEqual(said, ["iOS gave up on an answer held for the INVITE"])
  }

  func testDroppedForTheDialler() {
    let h = harness()
    h.push("p1")
    h.answer(1)
    said = []
    h.coordinator.cancelWaitingCall()
    XCTAssertEqual(said, ["held answer dropped: the phone's dialler has the line, 0 ms after its push, and no INVITE came"])
  }

  /// The person has answered, and the INVITE rings as a call of its own.
  func testAnInviteThatIsNotJoined() {
    let h = harness()
    h.push("p1")
    h.answer(1)
    said = []
    h.invite("a", push: "p2")
    XCTAssertEqual(said, ["INVITE of call a not joined to a push call that waits (answered), push ids: they differ"])
    let other = harness()
    other.push(nil)
    other.invite("a", push: "p2")
    XCTAssertEqual(said, ["INVITE of call a not joined to a push call that waits (ringing), push ids: the push had none"])
  }

  func testAnInviteThatNoPushCallWaitsFor() {
    let h = harness()
    h.invite("a")
    XCTAssertEqual(said, ["INVITE of call a: no push call waits for it, its push: not named"])
    h.invite("b", push: "p2")
    XCTAssertEqual(said.last, "INVITE of call b: no push call waits for it, its push: not here yet")
    let other = harness()
    other.push("p1")
    other.clock.advance(CallCoordinator.inviteTimeout)
    other.invite("a", push: "p1")
    XCTAssertEqual(said, ["INVITE of call a: no push call waits for it, its push: came before"])
  }

  func testDeclinedBeforeTheInvite() {
    let h = harness()
    h.push("p1")
    h.end(1)
    h.invite("a", push: "p1")
    XCTAssertEqual(said, ["INVITE of call a: declined here before it came"])
  }

  /// No number, no name and no push id, whichever way it goes, and nothing the scrubber
  /// would cut.
  func testNothingOfTheCaller() {
    let h = harness()
    var all: [String] = []
    h.coordinator.log = { all.append($0) }
    let id = "7f3c1b52-6d0e-4a7e-9c55-0d8f2f6b1a90"
    h.push(id)
    h.answer(1)
    h.invite("a", from: "+61491570156", name: "Mia Chen", push: "p-other-push")
    h.invite("b", from: "+61491570156", name: "Mia Chen", push: id)
    h.answer(1)
    h.end(1)
    h.push("p3")
    h.end(3)
    h.invite("c", from: "+61491570156", name: "Mia Chen", push: "p3")
    XCTAssertGreaterThan(all.count, 6)
    let text = all.joined(separator: "\n")
    for word in ["491570156", "Mia", id, "7f3c", "p-other", "p3"] { XCTAssertFalse(text.contains(word), word) }
    XCTAssertEqual(LogScrubber().scrub(text), text)
  }
}
