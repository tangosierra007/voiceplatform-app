import XCTest

@testable import VpCore

final class CallLogFileTests: XCTestCase {
  private var dir: URL!
  /// 2025-10-27 03:15:00.123 UTC.
  private let start = Date(timeIntervalSince1970: 1_761_534_900.123)

  /// Work waiting for its time.
  private final class FakeDelay: @unchecked Sendable {
    var pending: [(seconds: TimeInterval, work: @Sendable () -> Void)] = []
    func runNext() { pending.removeFirst().work() }
  }
  private let later = FakeDelay()

  override func setUpWithError() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("vp_linphone_log-\(UUID().uuidString)")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: dir)
  }

  private func makeLog(
    scrubber: LogScrubber = LogScrubber(), segmentBytes: Int = 1024 * 1024, maxCalls: Int = 5,
    maxTotalBytes: Int = 10 * 1024 * 1024, clock: (() -> Date)? = nil,
    remove: @escaping CallLogFile.Remove = { try FileManager.default.removeItem(at: $0) }
  ) -> CallLogFile {
    let start = start
    return CallLogFile(
      directory: dir, scrubber: scrubber, segmentBytes: segmentBytes, maxCalls: maxCalls,
      maxTotalBytes: maxTotalBytes, clock: clock ?? { start }, remove: remove,
      delay: { [later] in later.pending.append(($0, $1)) })
  }

  private func text(_ log: CallLogFile) throws -> String {
    String(decoding: try log.exportText(), as: UTF8.self)
  }

  private func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

  private func size(_ url: URL) throws -> Int { try Data(contentsOf: url).count }

  private func call(_ log: CallLogFile, _ lines: String...) {
    log.callStarted()
    for line in lines { log.append(line) }
    log.callsEnded()
    later.runNext()
  }

  // MARK: The Kotlin tests

  func testNothingBeforeTheFirstCall() throws {
    let log = makeLog()
    log.append("registration Ok")
    XCTAssertEqual(try log.exportText(), Data())
    XCTAssertEqual(try log.exportGzip(), Data())
  }

  func testLeadInAndCallLinesAreKeptScrubbed() throws {
    let log = makeLog(scrubber: LogScrubber(secrets: ["testpasswordtestpassword"]))
    log.append("REGISTER with password testpasswordtestpassword", level: "WARNING")
    log.callStarted()
    log.append("call call-1 from 0491 570 737")
    log.callsEnded()
    later.runNext()
    log.append("after the call")
    XCTAssertEqual(
      try text(log),
      "2025 Oct 27 03:15:00.123Z WARNING REGISTER with password [scrubbed]\n"
        + "2025 Oct 27 03:15:00.123Z ENGINE call call-1 from [n]\n")
    XCTAssertEqual(try read(log.keptFiles[0]), try text(log), "scrubbed on disk already")
  }

  func testTheLeadInIsTheLast200Lines() throws {
    let log = makeLog()
    for i in 0..<250 { log.append("lead-in \(i).") }
    log.callStarted()
    let lines = try text(log).split(separator: "\n")
    XCTAssertEqual(lines.count, 200)
    XCTAssertTrue(lines[0].hasSuffix("lead-in 50."))
    XCTAssertTrue(lines[199].hasSuffix("lead-in 249."))
  }

  func testTheExportIsTheLastCallOnly() throws {
    let log = makeLog()
    call(log, "first call")
    call(log, "second call")
    XCTAssertFalse(try text(log).contains("first call"))
    XCTAssertTrue(try text(log).contains("second call"))
  }

  func testKeepsTheLastFiveCalls() throws {
    let log = makeLog()
    for i in 0..<7 { call(log, "call number \(i)") }
    let kept = try log.keptFiles.map(read)
    XCTAssertEqual(kept.count, 5)
    XCTAssertTrue(kept[0].contains("call number 2"))
    XCTAssertTrue(kept[4].contains("call number 6"))
  }

  func testKeepsWithinTheTotalSizeOldestFirst() throws {
    // 3 calls of about 3 KB each in 1 KB segments, 5 KB in all.
    let log = makeLog(segmentBytes: 1000, maxTotalBytes: 5000)
    for c in 0..<3 {
      log.callStarted()
      for i in 0..<60 { log.append("call \(c) line \(i) of the call log") }
      log.callsEnded()
      later.runNext()
    }
    let sizes = try log.keptFiles.map(size)
    XCTAssertLessThanOrEqual(sizes.reduce(0, +), 6000)
    XCTAssertTrue(sizes.allSatisfy { $0 <= 1000 })
    // The oldest call went first, the newest call is whole.
    XCTAssertFalse(try log.keptFiles.contains { try read($0).contains("call 0 line") })
    let out = try text(log)
    XCTAssertTrue(out.contains("call 2 line 0 "))
    XCTAssertTrue(out.contains("call 2 line 59 "))
    XCTAssertFalse(out.contains(CallLogFile.rotatedMarker))
  }

  func testAVeryLongCallLosesItsStartAndSaysSo() throws {
    let log = makeLog(segmentBytes: 1000, maxTotalBytes: 3000)
    log.callStarted()
    for i in 0..<200 { log.append("line \(i) of a long call") }
    let out = try text(log)
    XCTAssertTrue(out.hasPrefix(CallLogFile.rotatedMarker + "\n"))
    XCTAssertFalse(out.contains("line 0 of"))
    XCTAssertTrue(out.contains("line 199 of"))
    XCTAssertLessThanOrEqual(try log.keptFiles.map(size).reduce(0, +), 4000)
  }

  func testAClockGoingBackStillExportsTheNewestCallAndKeepsIt() throws {
    var now = Date(timeIntervalSince1970: 2_000_000_000)
    let log = makeLog(maxCalls: 2, clock: { now })
    call(log, "older call")
    now -= 3600
    call(log, "newer call")
    now -= 3600
    call(log, "newest call")
    XCTAssertTrue(try text(log).contains("newest call"))
    let kept = try log.keptFiles.map(read).joined()
    XCTAssertTrue(kept.contains("newest call") && kept.contains("newer call"))
    XCTAssertFalse(kept.contains("older call"))
  }

  func testTwoCallsInTheSameMillisecondKeepTheirOwnLogs() throws {
    let log = makeLog()
    call(log, "first call")
    call(log, "second call")
    let kept = try log.keptFiles.map(read)
    XCTAssertEqual(kept.count, 2)
    XCTAssertTrue(kept[0].contains("first call"))
    XCTAssertTrue(kept[1].contains("second call"))
  }

  func testNothingInThePluginLogsAnywhereElse() throws {
    // The scrubbing file is the only log: nothing goes to the system log.
    let sources = try Repo.file("packages/vp_linphone/ios/vp_linphone/Sources")
    let systemLog = try NSRegularExpression(pattern: #"\b(print|debugPrint|dump|NSLog|os_log|Logger|OSLog)\("#)
    var seen = 0
    for target in ["VpCore", "vp_linphone"] {
      let files = FileManager.default.enumerator(atPath: sources.appendingPathComponent(target).path)
      while let name = files?.nextObject() as? String {
        guard name.hasSuffix(".swift") else { continue }
        seen += 1
        let source = try read(sources.appendingPathComponent("\(target)/\(name)"))
        let all = NSRange(location: 0, length: source.utf16.count)
        XCTAssertNil(systemLog.firstMatch(in: source, range: all), "\(target)/\(name)")
      }
    }
    XCTAssertGreaterThanOrEqual(seen, 5)
  }

  func testClearDeletesEveryCallsLogAndTheLeadIn() throws {
    let log = makeLog()
    call(log, "first user's call")
    log.append("first user's lead-in")
    log.clear()
    XCTAssertTrue(log.keptFiles.isEmpty)
    XCTAssertEqual(try log.exportText(), Data())
    log.open()
    log.callStarted()
    XCTAssertEqual(try text(log), "")
  }

  func testWhatTheSignOutStillWritesReachesNeitherDiskNorTheNextLeadIn() throws {
    let log = makeLog()
    log.callStarted()
    log.append("first user's live call")
    log.clear()
    // The sign-out's own teardown, and the live call's end.
    log.append("first user's teardown")
    log.callStarted()
    log.append("first user's teardown in a call")
    log.callsEnded()
    XCTAssertTrue(log.keptFiles.isEmpty, "a live call's file isn't grown back")
    XCTAssertEqual(try log.exportText(), Data())
    XCTAssertFalse(log.inCall)
  }

  func testANewSignInStartsEmpty() throws {
    let log = makeLog()
    call(log, "first user's call")
    log.clear()
    log.append("first user's teardown")

    log.open()
    XCTAssertEqual(try log.exportText(), Data(), "nothing to send before the new user's first call")
    log.append("second user's lead-in")
    call(log, "second user's call")
    let out = try text(log)
    XCTAssertTrue(out.contains("second user's lead-in"))
    XCTAssertTrue(out.contains("second user's call"))
    XCTAssertFalse(out.contains("first user"))
    XCTAssertEqual(log.keptFiles.count, 1)
  }

  func testAFailedSignInAfterASignOutIsInTheNextUsersLeadIn() throws {
    let log = makeLog(scrubber: LogScrubber(secrets: ["hunter2hunter"]))
    call(log, "first user's call")
    log.clear()
    log.append("first user's teardown")
    for n in 1...25 { log.appendSigningIn("sign-in \(n) failed hunter2hunter.") }
    XCTAssertEqual(try log.exportText(), Data(), "nothing to be had while signed out")
    XCTAssertTrue(log.keptFiles.isEmpty, "nor on the disk")

    log.open()
    log.append("registering")
    call(log, "second user's call")
    let out = try text(log)
    XCTAssertFalse(out.contains("first user"))
    XCTAssertFalse(out.contains("hunter2"))
    XCTAssertFalse(out.contains("sign-in 5 "), "only the last 20")
    XCTAssertTrue(out.hasPrefix("2025 Oct 27 03:15:00.123Z ENGINE sign-in 6 failed [scrubbed]"), out)
    XCTAssertLessThan(
      try XCTUnwrap(out.range(of: "sign-in 25 ")).lowerBound, try XCTUnwrap(out.range(of: "registering")).lowerBound)
  }

  func testAFailedSignInIsGivenOnceAndASignOutForgetsIt() throws {
    let log = makeLog()
    log.clear()
    log.appendSigningIn("first failure")
    log.clear()
    log.appendSigningIn("second failure")
    log.open()
    log.open()
    call(log, "call")
    let out = try text(log)
    XCTAssertFalse(out.contains("first failure"))
    XCTAssertEqual(out.components(separatedBy: "second failure").count, 2)
  }

  func testAFailedSignInOnAPhoneNeverSignedOutIsALineLikeAnyOther() throws {
    let log = makeLog()
    log.appendSigningIn("sign-in failed")
    log.open()
    call(log, "call")
    XCTAssertEqual(try text(log).components(separatedBy: "sign-in failed").count, 2)
  }

  func testAFailedSignInWaitsWhileTheLastUsersLogsCannotBeDeleted() throws {
    var stuck = true
    let log = makeLog(remove: {
      if stuck { throw CocoaError(.fileWriteNoPermission) }
      try FileManager.default.removeItem(at: $0)
    })
    call(log, "first user's call")
    log.clear()
    log.appendSigningIn("sign-in failed")
    log.open()
    XCTAssertEqual(try log.exportText(), Data())
    stuck = false
    log.open()
    call(log, "second user's call")
    XCTAssertTrue(try text(log).contains("sign-in failed"))
    XCTAssertFalse(try text(log).contains("first user"))
  }

  func testLogsThatCannotBeDeletedNeverReachTheNextUser() throws {
    var stuck = true
    let log = makeLog(remove: {
      if stuck { throw CocoaError(.fileWriteNoPermission) }
      try FileManager.default.removeItem(at: $0)
    })
    call(log, "first user's call")
    log.clear()
    XCTAssertEqual(log.keptFiles.count, 1, "still on the disk")
    XCTAssertEqual(try log.exportText(), Data(), "but not to be had")

    // Still stuck at the next sign-in: no log rather than the last user's.
    log.open()
    log.append("second user's lead-in")
    log.callStarted()
    XCTAssertFalse(log.inCall)
    XCTAssertEqual(try log.exportText(), Data())
    XCTAssertEqual(try log.exportGzip(), Data())

    // The next register tries again.
    stuck = false
    log.open()
    XCTAssertTrue(log.keptFiles.isEmpty)
    call(log, "second user's call")
    XCTAssertTrue(try text(log).contains("second user's call"))
    XCTAssertFalse(try text(log).contains("first user"))
    XCTAssertFalse(try text(log).contains("lead-in"))
  }

  func testLogsThatCouldNotBeDeletedStayShutInTheNextRunOfTheApp() throws {
    let log = makeLog(remove: { _ in throw CocoaError(.fileWriteNoPermission) })
    call(log, "first user's call")
    log.clear()

    let next = makeLog()
    XCTAssertEqual(try next.exportText(), Data())
    next.append("before the sign-in")
    next.open()
    XCTAssertTrue(next.keptFiles.isEmpty)
    call(next, "second user's call")
    XCTAssertFalse(try text(next).contains("before the sign-in"))

    // And nothing is left that would shut the run after that.
    let after = makeLog()
    XCTAssertTrue(try text(after).contains("second user's call"))
  }

  func testRegisteringAgainWithoutASignOutKeepsTheLog() throws {
    let log = makeLog()
    call(log, "the user's call")
    log.append("lead-in")
    log.open()
    XCTAssertTrue(try text(log).contains("the user's call"))
    log.callStarted()
    XCTAssertTrue(try text(log).contains("lead-in"))
  }

  func testALineInFlightAcrossASignOutIsNotTheNextUsers() throws {
    // The clock is read between the line's hand-in and its writing, so the
    // sign-out and the next sign-in happen just there.
    var meanwhile: (() -> Void)?
    let log = makeLog(clock: { [start] in
      let work = meanwhile
      meanwhile = nil
      work?()
      return start
    })
    meanwhile = {
      log.clear()
      log.open()
    }
    log.append("first user's line, to the lead-in")
    log.callStarted()
    XCTAssertEqual(try text(log), "")

    meanwhile = {
      log.clear()
      log.open()
      log.callStarted()
    }
    log.append("first user's line, to a call")
    XCTAssertTrue(log.inCall)
    log.append("second user's line")
    XCTAssertTrue(try text(log).contains("second user's line"))
    XCTAssertFalse(try text(log).contains("first user"))
  }

  /// The scrubber sees one message at a time. Below warning liblinphone logs
  /// raw reads, where an SDES key or a password can be cut in two between two
  /// messages, and neither half looks like one.
  func testLiblinphoneIsNeverLoggedBelowWarning() throws {
    let sources = try Repo.file("packages/vp_linphone/ios/vp_linphone/Sources/vp_linphone")
    var levels: [String] = []
    for name in try FileManager.default.contentsOfDirectory(atPath: sources.path) where name.hasSuffix(".swift") {
      let source = try read(sources.appendingPathComponent(name))
      for line in source.components(separatedBy: .newlines) {
        let code = line.trimmingCharacters(in: .whitespaces)
        if code.hasPrefix("//") { continue }
        if code.range(of: "logLevel", options: .caseInsensitive) != nil { levels.append(code) }
        // The other ways to more of it: files of its own, and its debug mode.
        XCTAssertFalse(code.contains("enableLogCollection(") && !code.contains("state: .Disabled"), "\(name): \(code)")
        XCTAssertNil(code.range(of: "debugMode|setLogHandler|linphone_core_set_log", options: .regularExpression), name)
      }
    }
    XCTAssertEqual(levels, ["logging.logLevel = .Warning"])
  }

  // MARK: The tail

  func testTheTeardownIsLoggedForThreeSecondsMore() throws {
    let log = makeLog()
    log.callStarted()
    log.callsEnded()
    log.callsEnded()
    XCTAssertEqual(later.pending.map(\.seconds), [3], "one tail at a time")
    log.append("BYE answered")
    XCTAssertTrue(log.inCall)
    later.runNext()
    XCTAssertFalse(log.inCall)
    log.append("after the tail")
    XCTAssertTrue(try text(log).contains("BYE answered"))
    XCTAssertFalse(try text(log).contains("after the tail"))
  }

  func testACallStartedInTheTailIsNotCutOffByIt() throws {
    let log = makeLog()
    log.callStarted()
    log.append("first call")
    log.callsEnded()
    log.callStarted()
    later.runNext()  // The first call's timer.
    log.append("second call, 3 s in")
    XCTAssertTrue(log.inCall)
    log.callsEnded()
    later.runNext()
    XCTAssertFalse(log.inCall)
    XCTAssertTrue(try text(log).contains("second call, 3 s in"))
  }

  func testAnOldTailDoesNotCloseTheNextUsersCall() {
    let log = makeLog()
    log.callStarted()
    log.callsEnded()
    log.clear()
    log.open()
    log.callStarted()
    later.runNext()
    XCTAssertTrue(log.inCall)
  }

  // MARK: Export

  func testTheExportScrubsAgain() throws {
    // A line an older version wrote before a rule or a secret was known, in
    // every kind of line ending, and one cut short when the app died.
    let scrubber = LogScrubber()
    let log = makeLog(scrubber: scrubber)
    call(log, "x")
    try Data("with hunter2hunter\r\n0491 570 737\rthird\n\nlast 0355501201".utf8).write(to: log.keptFiles[0])
    scrubber.addSecret("hunter2hunter")
    XCTAssertEqual(try text(log), "with [scrubbed]\n[n]\nthird\n\nlast [n]\n")
  }

  func testAMultiLineMessageIsScrubbedAsAWhole() throws {
    let log = makeLog()
    call(log, "REGISTER\r\nAuthorization: Digest response=\"x\"\r\nExpires: 60\r\n")
    XCTAssertEqual(
      try text(log), "2025 Oct 27 03:15:00.123Z ENGINE REGISTER\nAuthorization: [scrubbed]\nExpires: 60\n\n")
  }

  func testOtherFilesInTheDirectoryAreLeftOutOfIt() throws {
    let log = makeLog()
    call(log, "the call")
    let stray = log.keptFiles[0].deletingLastPathComponent().appendingPathComponent("9999999999999-0000.txt")
    try Data("stray".utf8).write(to: stray)
    XCTAssertEqual(log.keptFiles.count, 1)
    XCTAssertTrue(try text(log).contains("the call"))
  }

  func testADirectoryThatCannotBeMadeLosesTheLogAndNothingElse() throws {
    // A file where the directory should be.
    try Data().write(to: dir)
    let log = makeLog()
    log.append("lead-in")
    log.callStarted()
    XCTAssertFalse(log.inCall)
    log.append("in the call")
    log.callsEnded()
    XCTAssertTrue(later.pending.isEmpty)
    // The lead-in is still there once the disk is.
    try FileManager.default.removeItem(at: dir)
    log.callStarted()
    XCTAssertTrue(try text(log).contains("lead-in"))
  }

  func testTimestamps() {
    XCTAssertEqual(CallLogFile.timestamp(start), "2025 Oct 27 03:15:00.123Z")
    XCTAssertEqual(CallLogFile.timestamp(Date(timeIntervalSince1970: 0)), "1970 Jan 01 00:00:00.000Z")
    XCTAssertEqual(CallLogFile.timestamp(Date(timeIntervalSince1970: 1_798_761_599.9996)), "2027 Jan 01 00:00:00.000Z")
    // Every millisecond survives the Double, and a second scrub.
    for ms in 0..<1000 {
      let stamp = CallLogFile.timestamp(Date(timeIntervalSince1970: 1_798_700_000 + Double(ms) / 1000))
      XCTAssertTrue(stamp.hasSuffix(String(format: ".%03dZ", ms)), stamp)
      XCTAssertEqual(LogScrubber().scrub(stamp), stamp)
    }
  }

  func testManyThreadsAtOnce() throws {
    let log = makeLog(segmentBytes: 2000)
    log.callStarted()
    DispatchQueue.concurrentPerform(iterations: 200) { log.append("line \($0).") }
    let lines = try text(log).split(separator: "\n")
    XCTAssertEqual(Set(lines).count, 200)
  }

  // MARK: gzip

  func testCrc32CheckValue() {
    XCTAssertEqual(Gzip.crc32(Array("123456789".utf8)), 0xCBF4_3926)
    XCTAssertEqual(Gzip.crc32([]), 0)
  }

  func testGzipRoundTripsThroughTheSystemsGunzip() throws {
    // Around the size of a stored block, 65,535 bytes.
    for count in [0, 1, 65_534, 65_535, 65_536, 131_070, 200_001] {
      let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
      XCTAssertEqual(try gunzip(Gzip.stored(data)), data, "\(count) bytes")
    }
  }

  func testTheGzippedExportIsTheTextExport() throws {
    let log = makeLog()
    log.callStarted()
    for i in 0..<3000 { log.append("line \(i) of the call, long enough to need two blocks") }
    let expected = try log.exportText()
    XCTAssertGreaterThan(expected.count, 65_535)
    XCTAssertEqual(try gunzip(log.exportGzip()), expected)
  }

  private func gunzip(_ data: Data) throws -> Data {
    #if os(iOS)
    throw XCTSkip("no gunzip on iOS")
    #else
    guard let tool = ["/usr/bin/gunzip", "/bin/gunzip"].first(where: FileManager.default.isExecutableFile) else {
      throw XCTSkip("no gunzip here")
    }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("log.gz")
    try data.write(to: file)
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = ["-c", file.path]
    process.standardOutput = output
    try process.run()
    let out = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    return out
    #endif
  }
}
