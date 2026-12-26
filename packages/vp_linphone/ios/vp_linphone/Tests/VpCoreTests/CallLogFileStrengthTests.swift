import XCTest

@testable import VpCore

/// Cases that tool/ios/mutate.py showed no other test would notice going wrong.
final class CallLogFileStrengthTests: XCTestCase {
  private var dir: URL!

  private final class Timers: @unchecked Sendable {
    var pending: [@Sendable () -> Void] = []
  }
  private let timers = Timers()

  override func setUpWithError() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("vp_linphone_log-\(UUID().uuidString)")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: dir)
  }

  private func makeLog() -> CallLogFile {
    CallLogFile(directory: dir, scrubber: LogScrubber(), delay: { [timers] in timers.pending.append($1) })
  }

  private func text(_ log: CallLogFile) throws -> String {
    String(decoding: try log.exportText(), as: UTF8.self)
  }

  func testAnOlderTailDoesNotCutTheNextOneShort() throws {
    let log = makeLog()
    log.callStarted()
    log.callsEnded()
    log.callStarted()
    log.callsEnded()
    XCTAssertEqual(timers.pending.count, 2)
    timers.pending[0]()
    XCTAssertTrue(log.inCall, "the second call's tail is still running")
    log.append("second call's BYE answered")
    timers.pending[1]()
    XCTAssertFalse(log.inCall)
    XCTAssertTrue(try text(log).contains("second call's BYE answered"))
  }

  func testTheLeadInBelongsToOneCallOnly() throws {
    let log = makeLog()
    log.append("before the first call")
    log.callStarted()
    log.callsEnded()
    timers.pending[0]()
    log.append("before the second call")
    log.callStarted()
    XCTAssertTrue(try text(log).contains("before the second call"))
    XCTAssertFalse(try text(log).contains("before the first call"))
  }

  func testNothingOfTheLiveCallComesBackAtTheNextSignIn() throws {
    // Signed out mid-call: the next user's first call gets a file of its own.
    let log = makeLog()
    log.callStarted()
    log.append("first user's live call")
    log.clear()
    log.open()
    log.callStarted()
    log.append("second user's call")
    XCTAssertEqual(log.keptFiles.count, 1)
    XCTAssertTrue(try text(log).contains("second user's call"))
    XCTAssertFalse(try text(log).contains("first user"))
  }
}
