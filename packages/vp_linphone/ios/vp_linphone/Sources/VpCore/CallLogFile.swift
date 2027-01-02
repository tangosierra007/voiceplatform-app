import Foundation

/// The engine's rotating per-call logs ("Send call logs to support"; spec 22
/// Diagnostics, decision 140; APP9). The same behaviour as CallLogFile.kt.
///
/// - Every line is scrubbed (`LogScrubber`) before it reaches memory or disk;
///   this is the only writer.
/// - Lines outside a call go to a small in-memory ring (the lead-in: REGISTER
///   and set-up just before the call). `callStarted()` starts the call's files
///   with that lead-in; lines go to them until 3 s after `callsEnded()`.
/// - An answer that waits for its INVITE (`held`) counts as a call: when none
///   comes, its log is the only trace of it. The call it becomes goes on in the
///   same log. Android has no such answers.
/// - A call's log is a series of segments `calls/<call>-<n>.log` (calls
///   numbered in order, not by the clock) of at most `segmentBytes`. The logs
///   of the last `maxCalls` calls are kept, within `maxTotalBytes` in all; the
///   oldest segments go first, so a very long call loses its beginning (the
///   export says so).
/// - The files are left out of iCloud and computer backups. They can be
///   written while the phone is locked, but not before its first unlock after
///   a restart; a call then has no log rather than an unprotected one.
/// - Signing out: `clear()` deletes everything and seals the log, so what the
///   sign-out itself still writes reaches neither the disk nor the next user's
///   lead-in. `open()` starts a new, empty log at the next sign-in's register.
///   Logs that can't be deleted keep it shut, over a restart of the app too:
///   the next user must never be able to send the last one's.
/// - A sign-in that fails while the log is shut (`appendSigningIn`) waits in
///   memory, and is in the lead-in once an account registers.
///
/// Safe from any thread: liblinphone logs from its own. Nothing here throws
/// into a call; only the export does.
public final class CallLogFile: @unchecked Sendable {
  /// Deletes a file or a directory with all in it.
  public typealias Remove = (URL) throws -> Void
  /// Runs `work` once after `seconds`.
  public typealias Delay = (_ seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) -> Void

  public static let rotatedMarker = "[vp_linphone: the start of this call's log was rotated out]"

  /// How long after the last call its teardown is still logged.
  public static let tail: TimeInterval = 3

  /// How many failed sign-ins are kept while the log is sealed.
  static let signInLines = 20

  private let callsDir: URL
  /// There from the start of a sign-out until its logs are gone.
  private let clearing: URL
  private let scrubber: LogScrubber
  private let segmentBytes: Int
  private let maxCalls: Int
  private let maxTotalBytes: Int
  private let leadInLines: Int
  private let clock: () -> Date
  private let remove: Remove
  private let delay: Delay

  /// When a line was handed over, and under which sign-in.
  public struct Stamp: Sendable {
    let date: Date
    let generation: Int
  }

  /// Writes the lines still on their way here (`CallLogQueue`). Called before an
  /// export, a sign-out and the end of a call's log, with no lock held.
  var settle: () -> Void = {}

  /// Held while a file is written.
  private let lock = NSLock()
  /// Only for `openGeneration`, so that a stamp never waits for a file. Taken
  /// inside the other one, never the other way round.
  private let stampLock = NSLock()
  /// The generation, or nil while the log is sealed.
  private var openGeneration: Int?
  private var ring: [String] = []
  /// Failed sign-ins, while the log is sealed.
  private var signIns: [String] = []
  private var current: Segment?
  /// The engine has a call, also when its file couldn't be made.
  private var engineInCall = false
  /// The answers that wait for their INVITE, by `HeldAnswer.id`.
  private var heldAnswers: Set<String> = []
  private var sealed: Bool
  /// Counts the sign-outs. A line belongs to the one it was handed in under.
  private var generation = 0
  /// The tail now running, nil when none is; an older timer finds another
  /// number here and does nothing.
  private var tailRunning: Int?
  private var tailCount = 0

  private struct Segment {
    let call: String
    let index: Int
    let file: FileHandle
    var size = 0
  }

  public init(
    directory: URL,
    scrubber: LogScrubber,
    segmentBytes: Int = 1024 * 1024,
    maxCalls: Int = 5,
    maxTotalBytes: Int = 10 * 1024 * 1024,
    leadInLines: Int = 200,
    clock: @escaping () -> Date = { Date() },
    remove: @escaping Remove = { try FileManager.default.removeItem(at: $0) },
    delay: @escaping Delay = { seconds, work in
      DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
  ) {
    callsDir = directory.appendingPathComponent("calls", isDirectory: true)
    clearing = directory.appendingPathComponent("calls.clearing")
    // A sign-out the app died in, or whose logs couldn't be deleted.
    sealed = FileManager.default.fileExists(atPath: clearing.path)
    openGeneration = sealed ? nil : generation
    self.scrubber = scrubber
    self.segmentBytes = segmentBytes
    self.maxCalls = maxCalls
    self.maxTotalBytes = maxTotalBytes
    self.leadInLines = leadInLines
    self.clock = clock
    self.remove = remove
    self.delay = delay
  }

  public var inCall: Bool { lock.withLock { current != nil } }

  /// Writes one message. `level` is liblinphone's, or ENGINE for our own.
  public func append(_ message: String, level: String = "ENGINE") {
    if let now = stamp() { append(message, level: level, stamp: now) }
  }

  /// For a line that is written later. Nil while the log is sealed. Quick enough
  /// for the audio thread: it never waits for a file.
  func stamp() -> Stamp? {
    guard let generation = stampLock.withLock({ openGeneration }) else { return nil }
    return Stamp(date: clock(), generation: generation)
  }

  func append(_ message: String, level: String, stamp: Stamp) {
    // Scrubbed outside the lock, which other threads wait for. A sign-out may
    // come meanwhile, and the next sign-in too: the line is not the new user's.
    let line = "\(Self.timestamp(stamp.date)) \(level) \(scrubber.scrub(message))"
    lock.withLock {
      if sealed || generation != stamp.generation { return }
      if current != nil {
        write(line)
      } else {
        ring.append(line)
        if ring.count > leadInLines { ring.removeFirst(ring.count - leadInLines) }
      }
    }
  }

  /// Writes a line about someone signing in. After a sign-out it is theirs, not
  /// the last user's, so it is kept until `open()`. Nothing of it can be sent
  /// before: sending needs an account.
  public func appendSigningIn(_ message: String) {
    let line = "\(Self.timestamp(clock())) ENGINE \(scrubber.scrub(message))"
    let kept = lock.withLock {
      guard sealed else { return false }
      signIns.append(line)
      if signIns.count > Self.signInLines { signIns.removeFirst() }
      return true
    }
    if !kept { append(message) }
  }

  /// The engine's first call is starting (ringing or dialling).
  public func callStarted() {
    lock.withLock {
      engineInCall = true
      startLog()
    }
  }

  /// The engine's last call has ended. The log stays open for `tail` seconds
  /// more, so the call's teardown is in it.
  public func callsEnded() {
    startTail { engineInCall = false }
  }

  /// What became of an answer that came before its INVITE. The call it turns into
  /// may start in the engine just before this or just after: the tail covers both.
  public func held(_ answer: HeldAnswer) {
    if answer.what != .waiting { return startTail { heldAnswers.remove(answer.id) } }
    lock.withLock {
      if sealed { return }
      heldAnswers.insert(answer.id)
      startLog()
    }
  }

  /// The tail runs once nothing is left that the log is for.
  private func startTail(after ending: () -> Void) {
    let started: Int? = lock.withLock {
      ending()
      guard !engineInCall, heldAnswers.isEmpty, current != nil, tailRunning == nil else { return nil }
      tailCount += 1
      tailRunning = tailCount
      return tailCount
    }
    guard let started else { return }
    delay(Self.tail) { [weak self] in self?.tailOver(started) }
  }

  private func tailOver(_ which: Int) {
    settle()
    lock.withLock {
      guard tailRunning == which else { return }
      closeCall()
    }
  }

  /// The last call's log as plain UTF-8 text, scrubbed again. Starts with a
  /// marker when rotation removed its beginning. Empty when no call has been
  /// logged. This is what the Pigeon `exportLastCallLog()` returns: Dart
  /// scrubs it once more, cuts it to 2 MB and gzips it.
  /// A log can be megabytes, so call it off the main thread.
  public func exportText() throws -> Data {
    settle()
    let (parts, rotated): ([Data], Bool) = try lock.withLock {
      if sealed { return ([], false) }
      let all = try segments()
      guard let call = current?.call ?? all.last?.call else { return ([], false) }
      let mine = all.filter { $0.call == call }
      return (try mine.map { try Data(contentsOf: $0.url) }, (mine.first?.index ?? 0) > 0)
    }
    if parts.isEmpty { return Data() }
    var out = Data()
    if rotated { out.append(contentsOf: "\(Self.rotatedMarker)\n".utf8) }
    for part in parts {
      // By lines as Kotlin's readLines has them: LF, CR LF or a lone CR. A
      // last line cut short (the app died writing it) is kept.
      var pieces = part.split(separator: 0x0A, omittingEmptySubsequences: false)
      if pieces.last?.isEmpty == true { pieces.removeLast() }
      for piece in pieces {
        let whole = piece.last == 0x0D ? piece.dropLast() : piece
        for line in whole.split(separator: 0x0D, omittingEmptySubsequences: false) {
          out.append(contentsOf: "\(scrubber.scrub(String(decoding: line, as: UTF8.self)))\n".utf8)
        }
      }
    }
    return out
  }

  /// `exportText()` in a gzip container; empty when no call has been logged.
  /// Not for the Pigeon call, whose Dart side expects text.
  public func exportGzip() throws -> Data {
    let text = try exportText()
    return text.isEmpty ? Data() : Gzip.stored(text)
  }

  /// Sign-out: every log and the lead-in go, a call being logged included, and
  /// the log stays shut until `open()`.
  public func clear() {
    settle()
    lock.withLock {
      sealed = true
      generation += 1
      stampLock.withLock { openGeneration = nil }
      closeCall()
      heldAnswers.removeAll()
      ring.removeAll()
      signIns.removeAll()
      _ = deleteAll()
    }
  }

  /// A new account is registering: logging starts again, from empty. While the
  /// last user's logs still can't be deleted it stays shut; the next register
  /// tries again.
  public func open() {
    lock.withLock {
      if sealed { sealed = !deleteAll() }
      if !sealed {
        ring += signIns
        signIns.removeAll()
      }
      let now = sealed ? nil : generation
      stampLock.withLock { openGeneration = now }
    }
  }

  /// For tests: the files kept, oldest first.
  var keptFiles: [URL] { lock.withLock { ((try? segments()) ?? []).map(\.url) } }

  // MARK: - Files. The lock is held in all of these.

  private func startLog() {
    if sealed { return }
    // A new call inside the last one's tail goes on in the same log, and
    // the old tail must not cut it off.
    tailRunning = nil
    if current != nil { return }
    do {
      try makeCallsDir()
      // Numbered, not timed: a clock that goes back or two starts in the
      // same millisecond must not reorder or overwrite calls.
      let last = try segments().last.flatMap { Int($0.call) } ?? 0
      current = try newSegment(call: Self.padded(last + 1, to: 13), index: 0)
    } catch {
      return  // The lead-in stays in memory for the next call.
    }
    for line in ring { write(line) }
    ring.removeAll()
    enforceLimits()
  }

  private func closeCall() {
    tailRunning = nil
    try? current?.file.close()
    current = nil
  }

  private func write(_ line: String) {
    guard var segment = current else { return }
    let bytes = Data("\(line)\n".utf8)
    if segment.size > 0 && segment.size + bytes.count > segmentBytes,
      let next = try? newSegment(call: segment.call, index: segment.index + 1)
    {
      try? segment.file.close()
      segment = next
      current = next
      enforceLimits()
    }
    // A full disk loses log lines, never a call.
    guard (try? segment.file.write(contentsOf: bytes)) != nil else { return }
    segment.size += bytes.count
    current = segment
  }

  private func enforceLimits() {
    guard var kept = try? segments() else { return }
    let calls = Array(Set(kept.map(\.call))).sorted()
    let old = Set(calls.dropLast(maxCalls))
    for file in kept where old.contains(file.call) { delete(file) }
    kept.removeAll { old.contains($0.call) }

    var total = kept.reduce(0) { $0 + $1.size }
    // Oldest first; never the segment being written.
    for file in kept {
      if total <= maxTotalBytes { break }
      if file.call == current?.call && file.index == current?.index { continue }
      total -= file.size
      delete(file)
    }
  }

  private func delete(_ file: StoredSegment) {
    try? remove(file.url)
  }

  /// The whole directory, so nothing of the last user's is left. True when it is
  /// gone. The note says so to a later run of the app if this one dies first.
  private func deleteAll() -> Bool {
    let files = FileManager.default
    if files.fileExists(atPath: callsDir.path) {
      _ = files.createFile(atPath: clearing.path, contents: nil)
      try? remove(callsDir)
      if files.fileExists(atPath: callsDir.path) { return false }
    }
    try? files.removeItem(at: clearing)
    return true
  }

  private struct StoredSegment {
    let url: URL
    let call: String
    let index: Int
    let size: Int
  }

  /// Every segment on disk, oldest first.
  private func segments() throws -> [StoredSegment] {
    guard FileManager.default.fileExists(atPath: callsDir.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: callsDir.path).sorted().compactMap { name in
      guard name.range(of: #"^[0-9]{13}-[0-9]{4}\.log$"#, options: .regularExpression) != nil,
        let index = Int(name.dropFirst(14).prefix(4))
      else { return nil }
      let url = callsDir.appendingPathComponent(name)
      let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
      return StoredSegment(url: url, call: String(name.prefix(13)), index: index, size: size?.intValue ?? 0)
    }
  }

  private func makeCallsDir() throws {
    try FileManager.default.createDirectory(
      at: callsDir, withIntermediateDirectories: true, attributes: Self.protection)
    try Self.excludeFromBackup(callsDir)
  }

  private func newSegment(call: String, index: Int) throws -> Segment {
    let url = callsDir.appendingPathComponent("\(call)-\(Self.padded(index, to: 4)).log")
    guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: Self.protection) else {
      throw CocoaError(.fileWriteUnknown)
    }
    try Self.excludeFromBackup(url)
    return Segment(call: call, index: index, file: try FileHandle(forWritingTo: url))
  }

  /// Not `.complete`: a call on a locked phone must be logged too.
  private static var protection: [FileAttributeKey: Any]? {
    #if os(iOS)
    return [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    #else
    return nil
    #endif
  }

  private static func excludeFromBackup(_ url: URL) throws {
    #if os(iOS)
    var url = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try url.setResourceValues(values)
    #endif
  }

  // MARK: - Text

  private static func padded(_ value: Int, to width: Int) -> String {
    let digits = String(value)
    return String(repeating: "0", count: max(0, width - digits.count)) + digits
  }

  private static let months = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
  ]

  private static let utc: Calendar = {
    // Gregorian whatever calendar the phone is set to.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
  }()

  /// "2026 Oct 27 03:15:00.123Z": no run of 6 digits, so scrubbing the whole
  /// line again (on export, and in Dart) leaves the timestamp intact.
  static func timestamp(_ date: Date) -> String {
    // Whole milliseconds first: a Date is a Double and would show .122.
    let millis = Int((date.timeIntervalSince1970 * 1000).rounded())
    let seconds = Date(timeIntervalSince1970: Double(millis / 1000))
    let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: seconds)
    let day = "\(padded(c.year ?? 0, to: 4)) \(months[(c.month ?? 1) - 1]) \(padded(c.day ?? 0, to: 2))"
    let time = [c.hour, c.minute, c.second].map { padded($0 ?? 0, to: 2) }.joined(separator: ":")
    return "\(day) \(time).\(padded(millis % 1000, to: 3))Z"
  }
}

/// The smallest correct gzip (RFC 1952): the bytes in stored deflate blocks
/// (RFC 1951, 3.2.4), not compressed. Foundation has no gzip.
enum Gzip {
  static func stored(_ data: Data) -> Data {
    let bytes = [UInt8](data)
    // Deflate, no flags, no time, no extra flags, unknown system.
    var out: [UInt8] = [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255]
    out.reserveCapacity(bytes.count + bytes.count / 65_535 * 5 + 32)
    var start = 0
    repeat {
      let end = min(start + 65_535, bytes.count)
      let length = UInt16(end - start)
      out.append(end == bytes.count ? 1 : 0)  // The last block is marked.
      out.append(contentsOf: littleEndian(length))
      out.append(contentsOf: littleEndian(~length))
      out.append(contentsOf: bytes[start..<end])
      start = end
    } while start < bytes.count
    out.append(contentsOf: littleEndian(crc32(bytes)))
    out.append(contentsOf: littleEndian(UInt32(truncatingIfNeeded: bytes.count)))
    return Data(out)
  }

  static func crc32(_ bytes: [UInt8]) -> UInt32 {
    ~bytes.reduce(~0) { crc, byte in table[Int(UInt8(truncatingIfNeeded: crc) ^ byte)] ^ (crc >> 8) }
  }

  private static let table: [UInt32] = (0..<256).map { n in
    (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
  }

  private static func littleEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian, Array.init)
  }
}
