import Foundation
import XCTest

@testable import VpCore

/// CallKit, the engine and time, all in one `log` so tests can check order.
@MainActor final class Harness {
  let log = Log()
  let kit: FakeKit
  let engine: FakeEngine
  let clock = FakeClock()
  let coordinator: CallCoordinator
  var signedIn = true

  init(merging: Bool = false) {
    kit = FakeKit(log)
    engine = merging ? MergingEngine(log) : FakeEngine(log)
    var count = 0
    let emergency: @MainActor (String) -> String? = { dialled in
      // The real rule has its own tests; here only that it is asked.
      let digits = dialled.filter(\.isNumber)
      return ["000", "112", "106"].contains(digits) ? digits : nil
    }
    var signedInNow: @MainActor () -> Bool = { true }
    let time = clock
    coordinator = CallCoordinator(
      kit: kit, scheduler: clock, emergencyNumber: emergency, isSignedIn: { signedInNow() },
      clock: PushCallClock(
        now: { MainActor.assumeIsolated { time.date } }, uptime: { MainActor.assumeIsolated { time.now } }),
      newId: {
        count += 1
        return Harness.id(count)
      })
    signedInNow = { [weak self] in self?.signedIn ?? false }
    coordinator.control = engine
    engine.reporter = coordinator
    kit.coordinator = coordinator
  }

  nonisolated static func id(_ n: Int) -> UUID {
    UUID(uuidString: "00000000-0000-0000-0000-0000000000" + (n < 10 ? "0\(n)" : "\(n)"))!
  }

  /// A push as PushKit gives it. Its completion handler logs "push done".
  func push(_ id: String? = "p1", type: String = "incoming_call", sentAt: Date? = nil) {
    var payload: [AnyHashable: Any] = ["aps": [String: Any](), "type": type]
    if let id { payload["pushId"] = id }
    if let sentAt { payload["sentAt"] = ISO8601DateFormatter().string(from: sentAt) }
    coordinator.pushArrived(.parse(payload)) { [log] in log.add("push done") }
  }

  func cancel(_ id: String) { push(id, type: "call_cancelled") }

  /// `push`: the push id in the INVITE's header.
  func invite(_ callId: String, from number: String = "+61255501234", name: String? = nil, push: String? = nil) {
    coordinator.incomingInvite(callId: callId, caller: VpCallerDisplay(number: number, name: name), pushId: push)
  }

  func answer(_ n: Int) { coordinator.performAnswer(Self.id(n), log.done("answer\(n)")) }
  func end(_ n: Int) {
    kit.userEnded(Self.id(n))
    coordinator.performEnd(Self.id(n), log.done("end\(n)"))
  }
  func hold(_ n: Int, _ on: Bool) { coordinator.performHold(Self.id(n), on, log.done("hold\(n)")) }
  func mute(_ n: Int, _ on: Bool) { coordinator.performMute(Self.id(n), on, log.done("mute\(n)")) }

  /// A call that came by push, was answered in CallKit and is up.
  func connectedCall(_ callId: String = "a", push id: String = "p1", n: Int = 1) {
    push(id)
    invite(callId)
    answer(n)
    coordinator.connected(callId: callId)
    log.clear()
  }

  /// An outgoing call CallKit has started and the far end has answered.
  func outgoingCall(_ callId: String = "a", n: Int = 1) {
    coordinator.outgoingStarted(callId: callId, number: "+61255501234")
    kit.performRequests()
    coordinator.outgoingConnecting(callId: callId)
    coordinator.connected(callId: callId)
    log.clear()
  }
}

@MainActor final class Log {
  private(set) var lines: [String] = []
  func add(_ line: String) { lines.append(line) }
  func clear() { lines = [] }
  func done(_ what: String) -> @MainActor (Bool) -> Void {
    { ok in self.add("\(what) \(ok ? "fulfilled" : "failed")") }
  }
  func count(_ line: String) -> Int { lines.filter { $0 == line }.count }
  func index(_ line: String) -> Int? { lines.firstIndex(of: line) }
}

@MainActor final class FakeKit: CallKitPresenting {
  let log: Log
  weak var coordinator: CallCoordinator?
  /// iOS answers a report later; hold it back to test what happens in between.
  var holdReports = false
  /// Why iOS refuses each call reported now; nil lets them through.
  var refusal: CallKitRefusal?
  var allowReports: Bool {
    get { refusal == nil }
    set { refusal = newValue ? nil : .blocked }
  }
  var acceptRequests = true
  private var waitingReports: [() -> Void] = []
  private(set) var requests: [CallKitRequest] = []
  private var onScreen: Set<UUID> = []
  private(set) var displays: [UUID: CallKitDisplay] = [:]

  init(_ log: Log) { self.log = log }

  func short(_ id: UUID) -> String { String(Int(id.uuidString.suffix(2)) ?? -1) }

  func reportIncoming(_ call: UUID, _ display: CallKitDisplay, _ done: @escaping @MainActor (CallKitRefusal?) -> Void) {
    displays[call] = display
    log.add("report \(short(call)) \(display.name ?? display.handle.value)")
    let refusal = refusal
    let answer = {
      if self.onScreen.contains(call) { return done(.alreadyExists) }
      if refusal == nil { self.onScreen.insert(call) }
      done(refusal)
    }
    if holdReports { waitingReports.append(answer) } else { answer() }
  }

  /// CallKit takes a call the user ends off the screen before it tells us.
  func userEnded(_ call: UUID) { onScreen.remove(call) }

  func completeReports() {
    let all = waitingReports
    waitingReports = []
    all.forEach { $0() }
  }

  func update(_ call: UUID, _ display: CallKitDisplay) {
    displays[call] = display
    log.add("update \(short(call)) \(display.name ?? display.handle.value)")
  }
  func reportEnded(_ call: UUID, _ reason: CallKitEndReason) {
    onScreen.remove(call)
    log.add("ended \(short(call)) \(reason)")
  }
  func reportOutgoingConnecting(_ call: UUID) { log.add("connecting \(short(call))") }
  func reportOutgoingConnected(_ call: UUID) { log.add("connected \(short(call))") }

  func request(_ request: CallKitRequest, _ done: @escaping @MainActor (Bool) -> Void) {
    log.add("request \(describe(request))")
    if acceptRequests { requests.append(request) }
    done(acceptRequests)
  }

  func describe(_ request: CallKitRequest) -> String {
    switch request {
    case .start(let id, let handle): return "start\(short(id)) \(handle.value)"
    case .answer(let id): return "answer\(short(id))"
    case .hold(let id, let on): return "hold\(short(id)) \(on)"
    case .mute(let id, let on): return "mute\(short(id)) \(on)"
    case .group(let id, let other): return "group\(short(id)) \(other.map(short) ?? "-")"
    }
  }

  func keepAwake(_ on: Bool) { log.add("awake \(on)") }

  /// CallKit performs what it was asked, as the real one does a moment later.
  func performRequests() {
    let all = requests
    requests = []
    for request in all {
      let done = log.done("perform \(describe(request))")
      switch request {
      case .start(let id, let handle):
        coordinator?.performStart(id, handle.value) {
          if $0 { self.onScreen.insert(id) }
          done($0)
        }
      case .answer(let id): coordinator?.performAnswer(id, done)
      case .hold(let id, let on): coordinator?.performHold(id, on, done)
      case .mute(let id, let on): coordinator?.performMute(id, on, done)
      case .group(let id, let other): coordinator?.performGroup(id, with: other, done)
      }
    }
  }
}

@MainActor class FakeEngine: VpCallControlling {
  let log: Log
  weak var reporter: CallCoordinator?
  var failing: VpEngineError?
  var wontRingOut = false
  var onWake: (() -> Void)?
  var onAnswer: ((String) -> Void)?
  var onStart: ((String) -> Void)?
  /// Keep `whenSent`'s answer for the test to give.
  var holdSent = false
  var sent: (@MainActor (VpEngineError?) -> Void)?
  var onEnd: ((String) -> Void)?
  var placeErrors: [VpEngineError] = []

  init(_ log: Log) { self.log = log }

  private func act(_ line: String) throws {
    log.add("engine \(line)")
    if let failing { throw failing }
  }

  func placeCall(number: String, callerId: String?) throws -> String {
    log.add("engine place \(number)")
    if !placeErrors.isEmpty { throw placeErrors.removeFirst() }
    reporter?.outgoingStarted(callId: "out", number: number)
    return "out"
  }
  /// "engine start", the INVITE.
  func startCall(callId: String) throws {
    try act("start \(callId)")
    onStart?(callId)
  }
  func startRefused(callId: String) { log.add("engine refused \(callId)") }
  func whenSent(callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void) {
    if holdSent { sent = done } else { done(nil) }
  }
  func answer(callId: String) throws {
    try act("answer \(callId)")
    onAnswer?(callId)
  }
  func decline(callId: String) throws {
    try act("decline \(callId)")
    onEnd?(callId)
  }
  func hangUp(callId: String) throws {
    try act("hangUp \(callId)")
    onEnd?(callId)
  }
  /// As the real one: the end is reported before this returns.
  func rangOut(callId: String) throws {
    if wontRingOut { throw VpEngineError.invalidState("being answered") }
    try act("rang out \(callId)")
    reporter?.ended(callId: callId, reason: .remote)
  }
  func setHeld(callId: String, held: Bool) throws { try act("hold \(callId) \(held)") }
  func keepOnHold(callId: String) throws { try act("keep on hold \(callId)") }
  func setMuted(_ muted: Bool) { log.add("engine mute \(muted)") }
  func sendDtmf(callId: String, digits: String) throws { try act("dtmf \(callId) \(digits)") }
  var hasLiveCall = false
  func audioSessionActivated() { log.add("engine audio on") }
  func audioSessionDeactivated() { log.add("engine audio off") }
  func wakeForPush(pushId: String?) {
    log.add("engine wake \(pushId ?? "-")")
    onWake?()
  }
}

@MainActor final class MergingEngine: FakeEngine, VpCallMerging {
  func merge(callIdA: String, callIdB: String) throws { log.add("engine merge \(callIdA) \(callIdB)") }
}

@MainActor final class FakeClock: VpScheduling {
  private(set) var now: TimeInterval = 0
  /// The phone's own clock, which a test may set wrong.
  var error: TimeInterval = 0
  var realDate: Date { Date(timeIntervalSince1970: 1_798_000_000 + now) }
  var date: Date { realDate.addingTimeInterval(error) }
  private var next = 0
  private var tasks: [Int: (at: TimeInterval, work: @MainActor () -> Void)] = [:]
  var pending: Int { tasks.count }

  func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
    next += 1
    let id = next
    tasks[id] = (now + seconds, work)
    return { MainActor.assumeIsolated { self.tasks[id] = nil } }
  }

  func advance(_ seconds: TimeInterval) {
    let end = now + seconds
    while let due = tasks.filter({ $0.value.at <= end }).min(by: { ($0.value.at, $0.key) < ($1.value.at, $1.key) }) {
      now = due.value.at
      tasks[due.key] = nil
      due.value.work()
    }
    now = end
  }
}
