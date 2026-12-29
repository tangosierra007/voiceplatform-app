import XCTest

@testable import VpCore

/// Thousands of random orders of pushes, INVITEs, answers, ends, holds, resets
/// and restarts, checked against what must hold in every one of them. The seed
/// is in each failure message.
@MainActor final class CallCoordinatorFuzzTests: XCTestCase {
  func testNoOrderBreaksTheRules() {
    for seed in 1...3000 {
      run(UInt64(seed))
    }
  }

  func testNoOrderBreaksTheRulesWithFreshReports() {
    for seed in 1...1000 {
      run(UInt64(seed), .freshWhileRinging)
      run(UInt64(seed), .alwaysFresh)
    }
  }

  /// With sign-outs and pushes that aren't calls.
  func testEveryPushIsReportedBeforeItReturns() {
    for seed in 1...1500 {
      run(UInt64(seed), PushRepeatReport.allCases[seed % 3], anyPush: true)
    }
  }

  private func run(_ seed: UInt64, _ repeats: PushRepeatReport = .callsOwn, anyPush: Bool = false) {
    var random = Random(state: seed)
    var signedIn = true
    let kit = CheckingKit()
    let engine = SimpleEngine()
    let clock = FakeClock()
    let coordinator = CallCoordinator(
      kit: kit, scheduler: clock, emergencyNumber: { _ in nil }, isSignedIn: { signedIn })
    coordinator.repeatReport = repeats
    kit.coordinator = coordinator
    coordinator.control = engine
    engine.reporter = coordinator
    var pushes = 0
    var pushesDone = 0
    var nextCall = 0
    func push(_ push: PushCallPayload) {
      pushes += 1
      let before = kit.reported
      let up = engine.calls.filter { $0.value == .up }
      coordinator.pushArrived(push) { pushesDone += 1 }
      XCTAssertGreaterThan(kit.reported, before, "a push that wasn't reported, seed \(seed)")
      XCTAssertEqual(engine.calls.filter { $0.value == .up }, up, "a push ended a call that is up, seed \(seed)")
    }

    for _ in 0..<40 {
      let system = kit.onScreen.randomElement(using: &random)
      let call = engine.calls.keys.sorted().randomElement(using: &random)
      switch Int.random(in: 0..<17, using: &random) {
      case 0, 1:
        if anyPush {
          signedIn = Int.random(in: 0..<4, using: &random) > 0
          if Bool.random(using: &random) { push(.notACall) }
        }
        if Int.random(in: 0..<4, using: &random) == 0 { coordinator.registered() }
        let id = Bool.random(using: &random) ? "p\(Int.random(in: 0..<6, using: &random))" : "q\(pushes)"
        push(.incomingCall(pushId: id, sentAt: Int.random(in: 0..<10, using: &random) == 0 ? "2020-01-01T00:00:00Z" : nil))
        if Int.random(in: 0..<3, using: &random) == 0 {
          push(.callCancelled(pushId: id))
        }
      case 2, 3:
        nextCall += 1
        engine.calls["c\(nextCall)"] = .ringing
        coordinator.incomingInvite(callId: "c\(nextCall)", caller: VpCallerDisplay(number: "201", name: nil),
          pushId: Bool.random(using: &random) ? "p\(Int.random(in: 0..<6, using: &random))" : nil)
      case 4:
        nextCall += 1
        engine.calls["c\(nextCall)"] = .asked
        coordinator.outgoingStarted(callId: "c\(nextCall)", number: "202")
      case 5: if let system { kit.user(.answer(system)) }
      case 6: if let system { kit.userEnds(system) }
      case 7: if let system { kit.user(.hold(system, Bool.random(using: &random))) }
      case 8: if let system { kit.user(.mute(system, Bool.random(using: &random))) }
      case 9: if let call { engine.end(call, .remote) }
      case 10: if let call { engine.connect(call) }
      case 11: if let call { coordinator.held(callId: call, held: Bool.random(using: &random)) }
      case 12: coordinator.muteChanged(Bool.random(using: &random))
      case 13: clock.advance(TimeInterval.random(in: 0...12, using: &random))
      case 14: kit.holdReports.toggle()
      case 15: kit.completeReports()
      default:
        switch Int.random(in: 0..<12, using: &random) {
        case 0:
          kit.reset()
        case 1:
          engine.calls = [:]
          coordinator.engineStopped(restarting: Bool.random(using: &random))
        case 2: kit.refusal = [nil, .focus, .blocked][Int.random(in: 0..<3, using: &random)]
        default: kit.performRequests()
        }
      }
    }

    // Let everything finish.
    kit.completeReports()
    for _ in 0..<4 { kit.performRequests() }
    XCTAssertTrue(kit.isQuiet, "still asking CallKit for things, seed \(seed)")
    for call in engine.calls.keys.sorted() { engine.end(call, .remote) }
    clock.advance(CallCoordinator.answeredInviteTimeout)

    XCTAssertEqual(pushesDone, pushes, "push completions, seed \(seed)")
    XCTAssertEqual(kit.onScreen, [], "calls left on screen, seed \(seed)")
    XCTAssertEqual(kit.openActions, 0, "actions never completed, seed \(seed)")
    XCTAssertEqual(kit.faults, [], "seed \(seed)")
    XCTAssertEqual(engine.faults, [], "seed \(seed)")
    XCTAssertEqual(clock.pending, 0, "seed \(seed)")
  }
}

/// SplitMix64: the same orders on every run.
private struct Random: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }
}

/// An engine that keeps its own calls and notices orders that make no sense.
@MainActor private final class SimpleEngine: VpCallControlling {
  enum State { case ringing, asked, up }
  var calls: [String: State] = [:]
  var faults: [String] = []
  weak var reporter: CallCoordinator?

  func end(_ call: String, _ reason: VpEndReason) {
    guard calls.removeValue(forKey: call) != nil else { return }
    reporter?.ended(callId: call, reason: reason)
  }
  func connect(_ call: String) {
    if calls[call] == .asked { return }
    calls[call] = .up
    reporter?.connected(callId: call)
  }
  func placeCall(number: String, callerId: String?) throws -> String { throw VpEngineError.notRegistered }
  func startCall(callId: String) throws {
    if calls[callId] != .asked { faults.append("started \(callId) twice or when gone") }
    calls[callId] = .up
  }
  func startRefused(callId: String) {
    if calls[callId] != .asked { faults.append("refused \(callId) that wasn't asked for") }
    end(callId, .failed)
  }
  func whenSent(callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void) { done(nil) }
  func answer(callId: String) throws {
    if calls[callId] != .ringing { faults.append("answered \(callId) twice or when gone") }
    connect(callId)
  }
  func decline(callId: String) throws {
    if calls[callId] != .ringing { faults.append("declined \(callId) when not ringing") }
    end(callId, .declined)
  }
  func hangUp(callId: String) throws { end(callId, .local) }
  func rangOut(callId: String) {
    if calls[callId] != .ringing { faults.append("\(callId) rang out when not ringing") }
    end(callId, .remote)
  }
  func setHeld(callId: String, held: Bool) throws { reporter?.held(callId: callId, held: held) }
  func keepOnHold(callId: String) throws { try setHeld(callId: callId, held: true) }
  func setMuted(_ muted: Bool) { reporter?.muteChanged(muted) }
  func sendDtmf(callId: String, digits: String) throws {}
  func audioSessionActivated() {}
  func audioSessionDeactivated() {}
  var hasLiveCall: Bool { !calls.isEmpty }
  func wakeForPush(pushId: String?) {}
}

/// CallKit with its rules: nothing about a call before its report is accepted
/// or after it has ended, and every action completed exactly once.
@MainActor private final class CheckingKit: CallKitPresenting {
  weak var coordinator: CallCoordinator?
  var holdReports = false
  var refusal: CallKitRefusal?
  private(set) var onScreen: [UUID] = []
  private(set) var openActions = 0
  private(set) var reported = 0
  var faults: [String] = []
  private var reports: [() -> Void] = []
  private var requests: [CallKitRequest] = []
  private var generation = 0

  var isQuiet: Bool { requests.isEmpty }

  private func check(_ call: UUID, _ what: String) {
    if !onScreen.contains(call) { faults.append("\(what) for a call that isn't there") }
  }

  func reportIncoming(_ call: UUID, _ display: CallKitDisplay, _ done: @escaping @MainActor (CallKitRefusal?) -> Void) {
    reported += 1
    let refusal = refusal
    let work = {
      if self.onScreen.contains(call) { return done(.alreadyExists) }
      if refusal == nil { self.onScreen.append(call) }
      done(refusal)
    }
    if holdReports { reports.append(work) } else { work() }
  }

  func completeReports() {
    let all = reports
    reports = []
    all.forEach { $0() }
  }

  func update(_ call: UUID, _ display: CallKitDisplay) { check(call, "update") }
  func reportEnded(_ call: UUID, _ reason: CallKitEndReason) {
    check(call, "end")
    onScreen.removeAll { $0 == call }
  }
  func reportOutgoingConnecting(_ call: UUID) { check(call, "connecting") }
  func reportOutgoingConnected(_ call: UUID) { check(call, "connected") }
  func keepAwake(_ on: Bool) {}

  func request(_ request: CallKitRequest, _ done: @escaping @MainActor (Bool) -> Void) {
    if case .start = request {} else { check(id(request), "request") }
    requests.append(request)
    done(true)
  }

  private func id(_ request: CallKitRequest) -> UUID {
    switch request {
    case .start(let id, _), .answer(let id), .hold(let id, _), .mute(let id, _), .group(let id, _): return id
    }
  }

  func performRequests() {
    let all = requests
    requests = []
    for request in all {
      if case .start(let call, let handle) = request {
        openActions += 1
        coordinator?.performStart(call, handle.value) { ok in
          self.openActions -= 1
          if ok { self.onScreen.append(call) }
        }
      } else if onScreen.contains(id(request)) {
        user(request)
      }
    }
  }

  func user(_ request: CallKitRequest) {
    openActions += 1
    var open = true
    let now = generation
    let done: (Bool) -> Void = { _ in
      if !open { self.faults.append("action completed twice") }
      if now != self.generation { self.faults.append("action completed after a reset") }
      if open { self.openActions -= 1 }
      open = false
    }
    switch request {
    case .answer(let call): coordinator?.performAnswer(call, done)
    case .hold(let call, let on): coordinator?.performHold(call, on, done)
    case .mute(let call, let on): coordinator?.performMute(call, on, done)
    case .start, .group: done(false)
    }
  }

  func userEnds(_ call: UUID) {
    onScreen.removeAll { $0 == call }
    openActions += 1
    coordinator?.performEnd(call) { _ in self.openActions -= 1 }
  }

  func reset() {
    onScreen = []
    requests = []
    openActions = 0
    generation += 1
    coordinator?.providerReset()
  }
}
