import XCTest

@testable import VpCore

/// What the app's own screen is told of an answer that waits for its INVITE.
@MainActor final class HeldAnswerTests: XCTestCase {
  private func harness() -> (Harness, () -> [String]) {
    let h = Harness()
    var news: [HeldAnswer] = []
    h.coordinator.onHeldAnswer = { news.append($0) }
    return (h, {
      defer { news = [] }
      return news.map { "\($0.what) \(Int($0.id.suffix(2)) ?? -1)\($0.callId.map { " " + $0 } ?? "")" }
    })
  }
  private func held(answeredAt: TimeInterval = 1) -> (Harness, () -> [String]) {
    let (h, news) = harness()
    h.push("p1")
    h.clock.advance(answeredAt)
    XCTAssertEqual(news(), [], "ringing is iOS's own")
    h.answer(1)
    XCTAssertEqual(news(), ["waiting 1"])
    h.log.clear()
    return (h, news)
  }

  func testItsInviteComes() {
    let (h, news) = held()
    h.invite("a", push: "p1")
    XCTAssertEqual(news(), ["came 1 a"])
    h.coordinator.connected(callId: "a")
    h.coordinator.ended(callId: "a", reason: .remote)
    h.clock.advance(100)
    XCTAssertEqual(news(), [], "from here it is the engine's call")
  }

  /// Dart has the id of the call before the engine says a word of it.
  func testItIsSaidBeforeTheEngineAnswers() {
    let (h, _) = held()
    h.coordinator.onHeldAnswer = { h.log.add("told \($0.what)") }
    h.invite("a", push: "p1")
    XCTAssertEqual(h.log.lines.suffix(3), ["told came", "engine answer a", "answer1 fulfilled"])
  }

  func testEachWayItFails() {
    for (why, ends) in [
      ("nothing came", { $0.clock.advance(13) }),
      ("iOS gave the action up", { $0.coordinator.answerTimedOut(Harness.id(1)) }),
      ("the account was refused", { $0.coordinator.pushCannotConnect() }),
      ("the engine stopped", { $0.coordinator.engineStopped(restarting: false) }),
      ("CallKit started over", { $0.coordinator.providerReset() }),
    ] as [(String, (Harness) -> Void)] {
      let (h, news) = held()
      ends(h)
      XCTAssertEqual(news(), ["failed 1"], why)
      h.clock.advance(100)
      XCTAssertEqual(news(), [], why)
    }
  }

  func testTheCallerGivesUp() {
    let (h, news) = held()
    h.cancel("p1")
    XCTAssertEqual(news(), ["cancelled 1"])
  }

  func testTheUserEndsIt() {
    let (h, news) = held()
    h.end(1)
    XCTAssertEqual(news(), ["ended 1"])
    h.invite("a", push: "p1")
    XCTAssertEqual(h.log.lines.last, "engine decline a")
    XCTAssertEqual(news(), [])
  }

  /// Our own Hang up: iOS's screen goes too, and the INVITE is declined.
  func testHangUpInTheApp() {
    let (h, news) = held()
    h.coordinator.endHeldAnswer(Harness.id(1).uuidString)
    XCTAssertEqual(h.log.lines, ["answer1 failed", "ended 1 remoteEnded"])
    XCTAssertEqual(news(), ["ended 1"])
    XCTAssertFalse(h.coordinator.hasCalls)
    h.coordinator.endHeldAnswer(Harness.id(1).uuidString)
    h.log.clear()
    h.invite("a", push: "p1")
    XCTAssertEqual(h.log.lines, ["engine decline a"])
    XCTAssertEqual(news(), [])
  }

  func testHangUpInTheAppAsTheInviteComes() {
    let (h, _) = held()
    h.invite("a", push: "p1")
    h.log.clear()
    h.coordinator.endHeldAnswer(Harness.id(1).uuidString)
    XCTAssertEqual(h.log.lines, ["ended 1 remoteEnded", "engine hangUp a"])
  }

  func testHangUpForNoSuchCall() {
    let (h, news) = harness()
    h.push("p1")
    h.log.clear()
    h.coordinator.endHeldAnswer(Harness.id(1).uuidString)
    h.coordinator.endHeldAnswer("x")
    XCTAssertEqual(h.log.lines, [], "it rings, and nobody has answered")
    XCTAssertEqual(news(), [])
  }

  /// As ever, and the app has no note to show for it.
  func testThePhonesDiallerDropsIt() {
    let (h, news) = held()
    h.coordinator.cancelWaitingCall()
    XCTAssertEqual(h.log.lines, ["answer1 failed", "ended 1 failed"])
    XCTAssertEqual(news(), ["ended 1"])
  }

  func testNothingIsSaidOfAnyOtherCall() {
    let (h, news) = harness()
    h.push("p1")
    h.clock.advance(20)
    h.invite("a")
    h.answer(2)
    h.end(2)
    h.push("p2")
    h.end(3)
    XCTAssertEqual(news(), [])
  }

  func testTwoAtOnce() {
    let (h, news) = held()
    // Its INVITE rings by itself, so the next push is a call of its own.
    h.invite("a", push: "p9")
    h.invite("b", push: "p1")
    XCTAssertEqual(news(), ["came 1 b"])
    h.push("p2")
    h.answer(3)
    XCTAssertEqual(news(), ["waiting 3"])
    h.clock.advance(13)
    XCTAssertEqual(news(), ["failed 3"])
  }

  /// The names Dart reads (`VpHeldAnswer.read`).
  func testWhatGoesToDart() {
    let id = Harness.id(1)
    XCTAssertEqual(HeldAnswer(id, .waiting).channelMap, ["id": id.uuidString, "what": "waiting"])
    XCTAssertEqual(
      HeldAnswer(id, .came, callId: "a").channelMap, ["id": id.uuidString, "what": "came", "callId": "a"])
  }

  /// The app must be updated, or there is no microphone: nobody waits on for that call.
  func testTheEngineWontAnswerIt() {
    let (h, news) = held()
    h.engine.failing = .invalidState("not ringing")
    h.invite("a", push: "p1")
    XCTAssertEqual(news(), ["came 1 a", "ended 1"])
  }

  func testNoCallerGetsIntoTheLog() {
    let (h, _) = held()
    var log: [String] = []
    h.coordinator.log = { log.append($0) }
    h.invite("a", name: "Mia", push: "p1")
    h.coordinator.endHeldAnswer(Harness.id(1).uuidString)
    XCTAssertFalse(log.isEmpty)
    XCTAssertFalse(log.contains { $0.contains("Mia") || $0.contains("5550") })
  }

  // ---- until Dart is there

  private func news(_ n: Int, _ what: HeldAnswer.What) -> HeldAnswer {
    HeldAnswer(Harness.id(n), what)
  }

  /// A push has started the app, and Flutter comes up later.
  func testDartAsksAsItStarts() {
    for (then, left) in [
      ([], [HeldAnswer.What.waiting]), ([.failed], [.failed]), ([.came], []), ([.cancelled], []), ([.ended], []),
    ] as [([HeldAnswer.What], [HeldAnswer.What])] {
      let box = HeldAnswerBox()
      box.add(news(1, .waiting))
      then.forEach { box.add(news(1, $0)) }
      XCTAssertEqual(box.take().map(\.what), left)
      XCTAssertEqual(box.take(), [], "once")
    }
  }

  func testWhatDartTookIsntKept() {
    let box = HeldAnswerBox()
    var answers: [(Bool) -> Void] = []
    var sent: [HeldAnswer.What] = []
    box.send = { news, took in
      sent.append(news.what)
      answers.append(took)
    }
    box.add(news(1, .waiting))
    answers[0](true)
    XCTAssertEqual(box.take(), [])
    // It isn't listening yet.
    box.add(news(2, .waiting))
    answers[1](false)
    XCTAssertEqual(box.take().count, 1)
    // An answer that comes late is only about what it was for.
    box.add(news(3, .waiting))
    box.add(news(3, .failed))
    answers[2](true)
    XCTAssertEqual(box.take().map(\.what), [.failed])
    box.add(news(4, .failed))
    box.clear()
    XCTAssertEqual(box.take(), [])
    XCTAssertEqual(sent, [.waiting, .waiting, .waiting, .failed, .failed])
  }
}
