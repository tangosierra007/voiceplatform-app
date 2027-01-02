import XCTest

@testable import VpCore

/// The call log of an answer that waits for its INVITE: the real coordinator, the real
/// files. "Send call logs" straight after one whose call never came must send that one.
@MainActor final class HeldAnswerLogTests: XCTestCase {
  private var dir: URL!
  private var log: CallLogFile!
  private var h: Harness!
  private var tails: [@Sendable () -> Void] = []

  override func setUp() async throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("held-log-\(UUID().uuidString)")
    log = makeLog()
    h = Harness()
    h.coordinator.log = { [unowned self] in log.append($0) }
    h.coordinator.onHeldAnswer = { [unowned self] in log.held($0) }
  }
  override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

  private func makeLog() -> CallLogFile {
    CallLogFile(directory: dir, scrubber: LogScrubber(), delay: { [unowned self] _, work in
      MainActor.assumeIsolated { tails.append(work) }
    })
  }
  private func runTails() {
    defer { tails = [] }
    tails.forEach { $0() }
  }
  private func sent(_ log: CallLogFile? = nil) throws -> String {
    String(decoding: try (log ?? self.log).exportText(), as: UTF8.self)
  }
  private func has(_ text: String, _ parts: String..., line: UInt = #line) {
    var from = text.startIndex
    for part in parts {
      guard let found = text.range(of: part, range: from..<text.endIndex) else {
        return XCTFail("missing or too early: \(part)\nin:\n\(text)", line: line)
      }
      from = found.upperBound
    }
  }
  private func held(_ n: Int = 1) {
    log.append("push \(n) woke the app")
    h.push("p\(n)")
    h.answer(n)
  }
  /// An ordinary call, from the first line to the end of its log.
  private func call(_ name: String) {
    log.callStarted()
    log.append(name)
    log.callsEnded()
    runTails()
  }

  func testTheCallNeverComes() throws {
    call("the call before")
    held()
    XCTAssertTrue(log.inCall)
    h.clock.advance(CallCoordinator.answeredInviteTimeout)
    has(try sent(), "push 1 woke the app", "answer held for the INVITE", "held answer dropped", "13000 ms after its push")
    XCTAssertFalse(try sent().contains("the call before"))
    runTails()
    XCTAssertFalse(log.inCall)
    has(try sent(), "push 1 woke the app", "held answer dropped")
    XCTAssertEqual(log.keptFiles.count, 2)
    call("the call after")
    XCTAssertFalse(try sent().contains("held answer"))
  }

  func testEveryOtherWayItEndsClosesTheLog() throws {
    for (why, ends) in [
      ("the caller gave up", { $0.cancel("p1") }),
      ("the user ended it", { $0.end(1) }),
      ("Hang up in the app", { $0.coordinator.endHeldAnswer(Harness.id(1).uuidString) }),
      ("iOS gave the action up", { $0.coordinator.answerTimedOut(Harness.id(1)) }),
      ("the account was refused", { $0.coordinator.pushCannotConnect() }),
      ("the engine stopped", { $0.coordinator.engineStopped(restarting: false) }),
      ("CallKit started over", { $0.coordinator.providerReset() }),
      ("dropped for the dialler", { $0.coordinator.cancelWaitingCall() }),
    ] as [(String, (Harness) -> Void)] {
      try check(why, ends)
    }
  }
  private func check(_ why: String, _ ends: (Harness) -> Void) throws {
    h = Harness()
    h.coordinator.log = { [unowned self] in log.append($0) }
    h.coordinator.onHeldAnswer = { [unowned self] in log.held($0) }
    held()
    ends(h)
    XCTAssertTrue(log.inCall, "\(why): its last lines")
    XCTAssertEqual(tails.count, 1, why)
    runTails()
    XCTAssertFalse(log.inCall, why)
    has(try sent(), "answer held for the INVITE")
  }

  /// liblinphone says that it has a call before it says which, but nothing rests on that.
  func testItsInviteComesAndTheLogIsOne() throws {
    for engineFirst in [true, false] {
      tails = []
      log.clear()
      log.open()
      h = Harness()
      h.coordinator.log = { [unowned self] in log.append($0) }
      h.coordinator.onHeldAnswer = { [unowned self] in log.held($0) }
      held()
      if engineFirst { log.callStarted() }
      h.invite("a", push: "p1")
      if !engineFirst { log.callStarted() }
      runTails()
      XCTAssertTrue(log.inCall, "the wait's end never cuts the call off")
      log.append("the call goes on")
      log.callsEnded()
      runTails()
      XCTAssertFalse(log.inCall)
      XCTAssertEqual(log.keptFiles.count, 1)
      has(
        try sent(), "push 1 woke the app", "answer held for the INVITE", "its INVITE is here", "answer: call a answered",
        "the call goes on")
    }
  }

  func testTheEngineRefusesIt() throws {
    held()
    log.callStarted()
    h.engine.failing = .notRegistered
    h.invite("a", push: "p1")
    log.callsEnded()
    runTails()
    XCTAssertFalse(log.inCall)
    XCTAssertEqual(log.keptFiles.count, 1)
    has(try sent(), "answer held for the INVITE", "the engine refused call a")
  }

  func testWithALiveCallBesideIt() throws {
    log.callStarted()
    log.append("the live call")
    held()
    h.clock.advance(CallCoordinator.answeredInviteTimeout)
    XCTAssertEqual(tails.count, 0, "the live call's log goes on")
    log.append("the live call goes on")
    log.callsEnded()
    runTails()
    XCTAssertFalse(log.inCall)
    XCTAssertEqual(log.keptFiles.count, 1)
    has(try sent(), "the live call", "answer held", "held answer dropped", "the live call goes on")
  }

  func testTheLiveCallEndsFirst() throws {
    log.callStarted()
    log.append("the live call")
    held()
    log.callsEnded()
    runTails()
    XCTAssertTrue(log.inCall, "an answer still waits")
    h.clock.advance(CallCoordinator.answeredInviteTimeout)
    runTails()
    XCTAssertFalse(log.inCall)
    XCTAssertEqual(log.keptFiles.count, 1)
    has(try sent(), "the live call", "answer held", "held answer dropped")
  }

  /// The phone was restarted and is locked: no file can be made yet.
  func testALiveCallWhoseFileCouldNotBeMade() throws {
    try "in the way".write(to: dir, atomically: true, encoding: .utf8)
    log.callStarted()
    XCTAssertFalse(log.inCall)
    try FileManager.default.removeItem(at: dir)
    held()
    h.cancel("p1")
    XCTAssertEqual(tails.count, 0, "the call is still up")
    log.append("the live call goes on")
    has(try sent(), "answer held", "the live call goes on")
  }

  func testTwoHeld() throws {
    held(1)
    held(2)
    h.cancel("p1")
    XCTAssertEqual(tails.count, 0, "the other still waits")
    log.append("in between")
    h.cancel("p2")
    XCTAssertEqual(tails.count, 1)
    runTails()
    XCTAssertFalse(log.inCall)
    XCTAssertEqual(log.keptFiles.count, 1)
    has(try sent(), "push 1 woke", "push 2 woke", "in between", "held answer dropped")
  }

  func testAnsweredTwiceIsOneWait() {
    held()
    h.answer(1)
    h.cancel("p1")
    runTails()
    XCTAssertFalse(log.inCall)
    XCTAssertEqual(log.keptFiles.count, 1)
  }

  func testANewCallInItsTailGoesOnInTheSameLog() throws {
    held()
    h.cancel("p1")
    log.callStarted()
    runTails()
    log.append("called back")
    XCTAssertEqual(log.keptFiles.count, 1)
    has(try sent(), "answer held", "called back")
  }

  /// iOS ends the app while the answer waits, or straight after: no tail, no goodbye.
  func testTheAppIsEnded() throws {
    call("the call before")
    held()
    let next = makeLog()
    has(try sent(next), "push 1 woke the app", "answer held for the INVITE")
    XCTAssertFalse(next.inCall)
    h.clock.advance(CallCoordinator.answeredInviteTimeout)
    has(try sent(makeLog()), "answer held for the INVITE", "held answer dropped")
    next.callStarted()
    next.append("a call in the next run")
    XCTAssertEqual(next.keptFiles.count, 3)
    XCTAssertFalse(try sent(next).contains("held answer"))
  }

  /// Each counts as one of the last five, as any call does, and never as two.
  func testTheLastFiveAreKept() throws {
    for n in 1...4 { call("call number \(n)") }
    for n in 1...2 {
      held(n)
      h.clock.advance(CallCoordinator.answeredInviteTimeout)
      runTails()
    }
    let kept = try log.keptFiles.map { try String(contentsOf: $0, encoding: .utf8) }
    XCTAssertEqual(kept.count, 5)
    XCTAssertTrue(kept[0].contains("call number 2"))
    XCTAssertTrue(kept[3].contains("push 1 woke") && kept[4].contains("push 2 woke"))
  }

  func testRingingAloneStartsNoLog() {
    h.push("p1")
    h.clock.advance(100)
    XCTAssertFalse(log.inCall)
    XCTAssertEqual(log.keptFiles, [])
  }

  /// The wait of the last user neither opens the shut log nor ends the next user's.
  func testSignOut() throws {
    held()
    // One whose end is never said.
    log.held(HeldAnswer(Harness.id(8), .waiting))
    log.clear()
    XCTAssertEqual(log.keptFiles, [])
    log.held(HeldAnswer(Harness.id(9), .waiting))
    XCTAssertFalse(log.inCall)
    log.open()
    log.callStarted()
    log.append("the next user's call")
    h.cancel("p1")
    log.held(HeldAnswer(Harness.id(9), .ended))
    runTails()
    XCTAssertTrue(log.inCall)
    log.callsEnded()
    runTails()
    XCTAssertFalse(log.inCall, "nothing of the last user's keeps it open")
    XCTAssertFalse(try sent().contains("answer held"))
  }

  /// An id of liblinphone's kind ends in digits. With the time straight after it the
  /// two read as one phone number.
  func testTheTimeAndTheIdAreBothReadable() throws {
    for id in ["call-d3f600f52a7c", "call-d3f600f52a71", "call-d3f600f52071"] {
      h = Harness()
      h.coordinator.log = { [unowned self] in log.append($0) }
      h.coordinator.onHeldAnswer = { [unowned self] in log.held($0) }
      h.push("p1")
      h.answer(1)
      h.clock.advance(0.412)
      h.invite(id, push: "p1")
      has(try sent(), "held answer: its INVITE is here, 412 ms after its push, call \(id)\n")
    }
  }
}
