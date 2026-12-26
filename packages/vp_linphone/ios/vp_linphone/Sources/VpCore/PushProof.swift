import Foundation

/// The record of a push proof on a real iPhone (tool/ios/push_proof.py):
/// what came, what CallKit said to our report, and when the app started again. It
/// is what shows whether iOS ends the app for a report that CallKit refuses.
///
/// Only a debug build makes one, and only with a mode file in its Documents. It
/// isn't the call log. It holds no number, name, account or whole token: of a
/// push its type and the first 8 characters of its random id, so that the sender
/// can find it, and of a token the last 4.

/// What the app does with a push that has nothing new to show.
public enum PushProofMode: Equatable, Sendable {
  case report(PushRepeatReport)
  /// The control: one push is left unreported on purpose. iOS must end the app for
  /// it. If it doesn't, iOS isn't checking, and the rest of the run shows nothing.
  case unreportedOnce

  /// The mode file's text. Anything else, "off" too, is no proof at all.
  public static func parse(_ text: String) -> PushProofMode? {
    let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if word == "unreported" { return .unreportedOnce }
    return PushRepeatReport(rawValue: word).map { .report($0) }
  }
}

/// One JSON object to a line, each written at once: iOS may end the app right after.
@MainActor public final class PushProofLog {
  public static let maxBytes = 4_000_000

  private let file: URL
  private let run: String
  private let now: () -> Date
  private let time = ISO8601DateFormatter()

  /// `run` is this start of the app.
  public init(file: URL, run: String, now: @escaping () -> Date = { Date() }) {
    self.file = file
    self.run = run
    self.now = now
    time.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  }

  public func add(_ event: String, _ values: [String: Any] = [:]) {
    var line = values
    line["event"] = event
    line["run"] = run
    line["at"] = time.string(from: now())
    guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
    data.append(0x0a)
    if !FileManager.default.fileExists(atPath: file.path) {
      FileManager.default.createFile(atPath: file.path, contents: nil, attributes: Self.readableAlways)
    }
    guard let handle = try? FileHandle(forWritingTo: file) else { return }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd(), size < Self.maxBytes else { return }
    try? handle.write(contentsOf: data)
  }

  /// A push can start the app before the phone's first unlock after a restart.
  public nonisolated static var readableAlways: [FileAttributeKey: Any] {
    #if os(iOS)
    return [.protectionKey: FileProtectionType.none]
    #else
    return [:]
    #endif
  }
}

/// Sits between PushKit and the coordinator, and between that and CallKit. It
/// changes nothing on the way, except for the control's one push.
@MainActor public final class PushProofRecorder: CallKitPresenting {
  /// iOS checks once when the push returns and again about 7 s later.
  public static let looks: [TimeInterval] = [3, 9]

  private let kit: CallKitPresenting
  private let log: PushProofLog
  private let scheduler: VpScheduling
  private let state: () -> [String: Any]
  private let clock = PushCallClock()
  private let uptime = PushCallClock.sinceNow()
  /// Turns the control off again, where a new start of the app reads it. False if
  /// that failed: then the push is reported like any other.
  private let controlUsed: () -> Bool
  private var leavesOneOut: Bool

  private var count = 0
  /// The push being handed over now, and whether it has been reported.
  private var current: (number: Int, at: TimeInterval, reported: Bool)?
  /// Reported and not ended by us.
  private var shown: Set<UUID> = []

  public init(
    kit: CallKitPresenting, log: PushProofLog, scheduler: VpScheduling, mode: PushProofMode,
    controlUsed: @escaping () -> Bool, state: @escaping () -> [String: Any]
  ) {
    self.kit = kit
    self.log = log
    self.scheduler = scheduler
    self.controlUsed = controlUsed
    self.state = state
    leavesOneOut = mode == .unreportedOnce
  }

  // ---- from PushKit

  public func token(_ data: Data) {
    log.add("token", ["last4": String(PushCallToken.hex(data).suffix(4))])
  }

  /// `handle` is what the app does with every push: the coordinator's `pushArrived`.
  public func push(
    _ payload: [AnyHashable: Any], handle: (PushCallPayload, @escaping () -> Void) -> Void,
    done: @escaping () -> Void
  ) {
    count += 1
    let (number, start) = (count, uptime())
    var values = state()
    values["push"] = number
    let type = payload["type"] as? String ?? ""
    values["type"] = ["incoming_call", "call_cancelled"].contains(type) ? type : "other"
    values["id"] = Self.short(payload["pushId"])
    if let age = clock.age(sentAt: PushCallPayload.text(payload["sentAt"])) { values["sentMsAgo"] = Int(age * 1000) }
    log.add("push", values)
    for seconds in Self.looks {
      _ = scheduler.after(seconds) { [weak self] in self?.log.add("alive", ["push": number, "after": Int(seconds)]) }
    }
    if leavesOneOut, controlUsed() {
      leavesOneOut = false
      log.add("control", ["push": number])
      return done()
    }
    current = (number, start, false)
    handle(PushCallPayload.parse(payload)) { [log, uptime] in
      log.add("done", ["push": number, "ms": Int((uptime() - start) * 1000)])
      done()
    }
    log.add("returned", ["push": number, "reported": current?.reported ?? false, "ms": Int((uptime() - start) * 1000)])
    current = nil
  }

  /// Only what the platform's ids look like: anything else could be anything.
  static func short(_ id: Any?) -> String {
    guard let id = PushCallPayload.text(id) else { return "none" }
    let start = id.prefix(8)
    return start.count == 8 && start.allSatisfy({ "0123456789abcdef".contains($0) }) ? String(start) : "odd"
  }

  // ---- to CallKit

  public func reportIncoming(
    _ call: UUID, _ display: CallKitDisplay, _ done: @escaping @MainActor (CallKitRefusal?) -> Void
  ) {
    let start = uptime()
    var values: [String: Any] = ["call": Self.short(call), "own": shown.contains(call)]
    if let push = current {
      values["push"] = push.number
      values["ms"] = Int((start - push.at) * 1000)
      current?.reported = true
    }
    // CallKit's half of the order: the report goes first, its line after.
    kit.reportIncoming(call, display) { [weak self, log, uptime] refusal in
      if refusal == nil { self?.shown.insert(call) }
      var answer = values
      answer["ms"] = Int((uptime() - start) * 1000)
      // CXErrorCodeIncomingCallError: 2 is callUUIDAlreadyExists. -1: iOS took it.
      answer["code"] = refusal?.rawValue ?? -1
      log.add("answer", answer)
      done(refusal)
    }
    log.add("report", values)
  }

  public func reportEnded(_ call: UUID, _ reason: CallKitEndReason) {
    kit.reportEnded(call, reason)
    shown.remove(call)
    log.add("ended", ["call": Self.short(call), "why": "\(reason)"])
  }

  static func short(_ call: UUID) -> String { String(call.uuidString.suffix(4)) }

  public func update(_ call: UUID, _ display: CallKitDisplay) { kit.update(call, display) }
  public func reportOutgoingConnecting(_ call: UUID) { kit.reportOutgoingConnecting(call) }
  public func reportOutgoingConnected(_ call: UUID) { kit.reportOutgoingConnected(call) }
  public func request(_ request: CallKitRequest, _ done: @escaping @MainActor (Bool) -> Void) {
    kit.request(request, done)
  }
  public func keepAwake(_ on: Bool) { kit.keepAwake(on) }
}
