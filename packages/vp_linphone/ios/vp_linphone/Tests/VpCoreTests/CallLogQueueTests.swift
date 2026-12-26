import XCTest

@testable import VpCore

/// liblinphone's lines on their way to the call log, with the real files.
final class CallLogQueueTests: XCTestCase {
  private var dir: URL!
  private let scrubber = LogScrubber()
  private var log: CallLogFile!
  private var lines: CallLogQueue!
  private let queue = DispatchQueue(label: "test.log")
  private var ending: [() -> Void] = []
  private var now = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)")
    make()
  }
  override func tearDown() { try? FileManager.default.removeItem(at: dir) }

  private func make(
    limit: Int = CallLogQueue.limit, maxCalls: Int = 5,
    remove: @escaping CallLogFile.Remove = { try FileManager.default.removeItem(at: $0) }
  ) {
    log = CallLogFile(
      directory: dir, scrubber: scrubber, maxCalls: maxCalls, clock: { [unowned self] in self.now }, remove: remove,
      delay: { [unowned self] _, work in self.ending.append(work) })
    lines = CallLogQueue(log: log, limit: limit, queue: queue)
  }

  private func text() throws -> [String] {
    String(decoding: try log.exportText(), as: UTF8.self).split(separator: "\n").map(String.init)
  }

  /// Nothing is written until `body` has returned.
  private func whileBusy(_ body: () -> Void) {
    queue.suspend()
    body()
    queue.resume()
  }

  func testALineHasTheTimeItWasHandedOver() throws {
    log.callStarted()
    let then = now
    whileBusy {
      lines.hand("one", level: "WARNING")
      now += 60
    }
    XCTAssertEqual(try text(), ["\(CallLogFile.timestamp(then)) WARNING one"])
  }

  /// The audio thread logs while a file is being written, or deleted as here.
  func testHandingOverNeverWaitsForAFile() throws {
    let deleting = DispatchSemaphore(value: 0)
    let go = DispatchSemaphore(value: 0)
    make(maxCalls: 1, remove: {
      deleting.signal()
      go.wait()
      try FileManager.default.removeItem(at: $0)
    })
    let log = log!
    let lines = lines!
    log.callStarted()
    log.callsEnded()
    ending.forEach { $0() }
    let started = expectation(description: "second call started")
    DispatchQueue.global().async {
      log.callStarted()
      started.fulfill()
    }
    XCTAssertEqual(deleting.wait(timeout: .now() + 5), .success)
    let handed = expectation(description: "handed over")
    DispatchQueue.global().async {
      lines.hand("from the audio thread", level: "WARNING")
      handed.fulfill()
    }
    wait(for: [handed], timeout: 5)
    go.signal()
    wait(for: [started], timeout: 5)
    XCTAssertEqual(try text().count, 1)
  }

  func testTooManyAreCountedAndSaidOnce() throws {
    make(limit: 10)
    log.callStarted()
    whileBusy { for i in 1...35 { lines.hand("line \(i)", level: "WARNING") } }
    let all = try text()
    XCTAssertEqual(all.count, 11)
    XCTAssertTrue(all[9].hasSuffix("WARNING line 10"))
    XCTAssertTrue(all[10].hasSuffix("ERROR 25 log lines lost, too many at once"), all[10])
    lines.hand("later", level: "WARNING")
    XCTAssertEqual(try text().count, 12, "and the count starts again")
  }

  func testABadCallsLinesAllFitAndLostOnesHaveTheFirstOnesTime() throws {
    make()
    log.callStarted()
    var firstLost = now
    whileBusy {
      for i in 1...500 { lines.hand("line \(i)", level: "WARNING") }
      now += 60
      firstLost = now
      lines.hand("lost", level: "WARNING")
      now += 60
      lines.hand("lost", level: "WARNING")
    }
    let all = try text()
    XCTAssertEqual(all.count, 501)
    XCTAssertEqual(all.last, "\(CallLogFile.timestamp(firstLost)) ERROR 2 log lines lost, too many at once")
  }

  func testEachLineIsWrittenWithoutAnythingAskingForIt() throws {
    log.callStarted()
    for text in ["one", "two"] {
      lines.hand(text, level: "WARNING")
      queue.sync {}
      let file = try String(contentsOf: try XCTUnwrap(log.keptFiles.last), encoding: .utf8)
      XCTAssertTrue(file.contains(text), text)
    }
  }

  /// The app ends right after it, so it is in the file already, with what came
  /// before, and it is never one of those lost.
  func testAFatalLineIsWrittenAtOnce() throws {
    make(limit: 1)
    log.callStarted()
    queue.async { usleep(50_000) }
    lines.hand("before", level: "WARNING")
    lines.hand("the end", level: "FATAL")
    let file = try String(contentsOf: try XCTUnwrap(log.keptFiles.last), encoding: .utf8)
    XCTAssertEqual(file.split(separator: "\n").map { $0.split(separator: "Z").last! }, [" WARNING before", " FATAL the end"])
  }

  func testAPasswordIsForgottenOnlyAfterTheLinesThatMayHoldIt() throws {
    scrubber.addSecret("correct horse")
    log.callStarted()
    queue.async { usleep(50_000) }
    lines.hand("said correct horse", level: "WARNING")
    let scrubber = scrubber
    lines.drain { scrubber.clearSecrets() }
    XCTAssertTrue(try text()[0].hasSuffix("said [scrubbed]"))
    XCTAssertEqual(scrubber.scrub("correct horse"), "correct horse")
  }

  /// From the queue itself, where a drain must not wait for its own turn.
  func testALineThatStillWaitsIsScrubbedBeforeThePasswordIsForgotten() throws {
    scrubber.addSecret("correct horse")
    log.callStarted()
    queue.sync {
      lines.hand("said correct horse", level: "WARNING")
      lines.drain { [scrubber] in scrubber.clearSecrets() }
    }
    XCTAssertTrue(try text()[0].hasSuffix("said [scrubbed]"))
  }

  func testAnExportAndTheEndOfACallsLogHaveWhatStillWaits() throws {
    log.callStarted()
    queue.async { usleep(50_000) }
    lines.hand("before the export", level: "WARNING")
    XCTAssertEqual(try text().count, 1)
    log.callsEnded()
    queue.async { usleep(50_000) }
    lines.hand("the teardown", level: "WARNING")
    ending.forEach { $0() }
    XCTAssertFalse(log.inCall)
    XCTAssertTrue(try text().last?.hasSuffix("the teardown") ?? false)
  }

  func testNothingOfTheLastUsersReachesTheNext() throws {
    log.callStarted()
    lines.hand("theirs", level: "WARNING")
    log.clear()
    lines.hand("sealed", level: "WARNING")
    log.open()
    log.callStarted()
    lines.hand("mine", level: "WARNING")
    XCTAssertEqual(try text().map { $0.split(separator: " ").last! }, ["mine"])
  }

  /// Handed over before the sign-out and written after the next sign-in.
  func testAStampIsForOneSignInOnly() throws {
    let stamp = try XCTUnwrap(log.stamp())
    log.clear()
    XCTAssertNil(log.stamp())
    log.open()
    log.callStarted()
    log.append("theirs", level: "WARNING", stamp: stamp)
    XCTAssertEqual(try text(), [])
  }

  func testManyThreadsAtOnce() throws {
    log.callStarted()
    let lines = lines!
    DispatchQueue.concurrentPerform(iterations: 8) { t in
      for i in 0..<50 { lines.hand("t\(t) i\(i)", level: i == 25 ? "FATAL" : "WARNING") }
    }
    XCTAssertEqual(try text().count, 400)
  }

  /// The engine can't be compiled here.
  func testTheEngineUsesItWhereItMatters() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/vp_linphone/LinphoneEngine.swift")
    let s = try String(contentsOf: file, encoding: .utf8)
    XCTAssertTrue(s.contains("sink.hand(message, level: name)"))
    XCTAssertEqual(s.components(separatedBy: "scrubber.clearSecrets()").count, 2)
    XCTAssertTrue(s.contains("logLines.drain { scrubber.clearSecrets() }"))
    XCTAssertTrue(s.contains("self.logging = logging"), "without it liblinphone's log service is freed under the audio thread")
  }
}
