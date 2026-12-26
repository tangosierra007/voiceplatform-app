import Foundation

/// liblinphone's own lines on their way to the call log. It logs from any thread,
/// Apple's audio thread among them, which must never wait for the scrubbing or a
/// file. So a line is only stamped and put in a list there, and a queue does the
/// rest.
///
/// What still waits when it matters is written first (`drain`): before a password
/// is forgotten that it has to be scrubbed of, and by `CallLogFile` itself before
/// an export, a sign-out and the end of a call's log. A fatal line is written
/// before `hand` returns, with all before it: the app is about to end.
public final class CallLogQueue: @unchecked Sendable {
  /// More than liblinphone writes in a bad call. Past it something is wrong, and
  /// the first lines say what.
  public static let limit = 500

  private struct Line {
    let message: String
    let level: String
    let stamp: CallLogFile.Stamp
  }

  private let log: CallLogFile
  private let limit: Int
  private let queue: DispatchQueue
  private let onQueue = DispatchSpecificKey<Bool>()

  /// Held for a few instructions only, never while anything is scrubbed or written.
  private let lock = NSLock()
  private var waiting: [Line] = []
  private var scheduled = false
  /// Those that found the list full, stamped as the first of them.
  private var lost: (count: Int, stamp: CallLogFile.Stamp)?

  public init(
    log: CallLogFile, limit: Int = CallLogQueue.limit,
    queue: DispatchQueue = DispatchQueue(label: "au.com.voiceplatform.app.log", qos: .utility)
  ) {
    self.log = log
    self.limit = limit
    self.queue = queue
    waiting.reserveCapacity(limit)
    queue.setSpecific(key: onQueue, value: true)
    log.settle = { [weak self] in self?.drain() }
  }

  /// From any thread.
  public func hand(_ message: String, level: String) {
    // Nobody is signed in.
    guard let stamp = log.stamp() else { return }
    let fatal = level == "FATAL"
    let schedule: Bool = lock.withLock {
      if waiting.count >= limit, !fatal {
        lost = (count: (lost?.count ?? 0) + 1, stamp: lost?.stamp ?? stamp)
        return false
      }
      waiting.append(Line(message: message, level: level, stamp: stamp))
      if scheduled || fatal { return false }
      scheduled = true
      return true
    }
    if fatal { return drain() }
    if schedule { queue.async { [weak self] in self?.write() } }
  }

  /// Everything handed over so far is in the log when this returns. `last` then
  /// runs before any later line can come in, so keep it short.
  public func drain(_ last: () -> Void = {}) {
    if DispatchQueue.getSpecific(key: onQueue) == true { return write(last) }
    queue.sync { write(last) }
  }

  private func write(_ last: () -> Void = {}) {
    while true {
      let (lines, lost): ([Line], (count: Int, stamp: CallLogFile.Stamp)?) = lock.withLock {
        scheduled = false
        if waiting.isEmpty, self.lost == nil { last() }
        defer {
          waiting.removeAll(keepingCapacity: true)
          self.lost = nil
        }
        return (waiting, self.lost)
      }
      if lines.isEmpty, lost == nil { return }
      for line in lines { log.append(line.message, level: line.level, stamp: line.stamp) }
      if let lost { log.append("\(lost.count) log lines lost, too many at once", level: "ERROR", stamp: lost.stamp) }
    }
  }
}
