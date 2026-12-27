import XCTest

@testable import VpCore

/// Random orders of taps, answers and refusals by CallKit, hang ups, lost
/// registrations and far ends, with the real engine rules and coordinator:
/// - an INVITE only goes out while CallKit performs the start, at most one for
///   each tap, and never after a refusal, a hang up or five seconds;
/// - the app hears one end for each call, and one answer from `whenSent`;
/// - no call is left in CallKit, and an emergency number never gets there.
@MainActor final class OutgoingCallModelTests: XCTestCase {
  /// `SEED=n` for one, `SEEDS=n` for more than the usual 3,000.
  func testAnyOrder() {
    let env = ProcessInfo.processInfo.environment
    let seeds = env["SEED"].flatMap(Int.init).map { $0...$0 } ?? 1...(env["SEEDS"].flatMap(Int.init) ?? 3000)
    var faults: [String: (Int, Int)] = [:]
    var seen: [String: Int] = [:]
    for seed in seeds {
      let story = OutgoingStory(seed: UInt64(seed))
      for fault in story.run() { faults[fault] = ((faults[fault]?.0 ?? 0) + 1, faults[fault]?.1 ?? seed) }
      for what in story.seen { seen[what, default: 0] += 1 }
    }
    XCTAssertTrue(
      faults.isEmpty, faults.map { "\($0.value.0)x (first seed \($0.value.1)) \($0.key)" }.sorted().joined(separator: "\n"))
    // A model that never gets anywhere finds nothing.
    guard seeds.count >= 3000 else { return }
    for what in ["sent", "refused", "hung up first", "no answer", "lost registration", "from the phone", "answered", "reset"] {
      XCTAssertGreaterThan(seen[what] ?? 0, 100, what)
    }
  }
}

private struct OutgoingDice: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    // SplitMix64
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }
}

@MainActor private final class OutgoingStory: CallKitPresenting {
  /// One tap on Call, known by its number: no two are the same.
  final class Tap {
    let number: String
    let fromPhone: Bool
    var id: String?
    var invites = 0
    /// Nothing may be sent for it any more.
    var over: String?
    var askedAt: Date?
    var ends = 0
    /// Answers from `whenSent`, or outcomes of a call from the phone.
    var answers = 0
    init(_ number: String, fromPhone: Bool) {
      self.number = number
      self.fromPhone = fromPhone
    }
  }

  private(set) var seen: Set<String> = []
  private var dice: OutgoingDice
  private let clock = EngineTestClock()
  private let engine: OutgoingEngine
  private var coordinator: CallCoordinator!
  private var faults: [String] = []
  private var taps: [Tap] = []
  private var legs: [EngineFakeLeg] = []
  private var eventsRead = 0

  // CallKit
  private var questions: [(request: CallKitRequest, done: @MainActor (Bool) -> Void)] = []
  private var accepted: [CallKitRequest] = []
  private var screens: Set<UUID> = []
  private var asked: [UUID: Tap] = [:]
  private var performingStart = false

  init(seed: UInt64) {
    dice = OutgoingDice(state: seed)
    engine = OutgoingEngine(clock)
    coordinator = CallCoordinator(
      kit: self, scheduler: clock, emergencyNumber: { EmergencyNumbers.emergencyNumber(in: $0) }, isSignedIn: { true })
    engine.connect(coordinator)
    engine.host.registrationMayCome = true
    engine.host.onInvite = { [unowned self] in self.invited() }
  }

  private func roll(_ n: Int) -> Int { Int.random(in: 0..<n, using: &dice) }
  private func fault(_ what: String) { if !faults.contains(what) { faults.append(what) } }

  func run() -> [String] {
    for _ in 0..<60 {
      act()
      sweep()
    }
    finish()
    return faults
  }

  private func act() {
    switch roll(20) {
    case 0, 1, 2: tap()
    case 3: tapFromPhone()
    case 4, 5, 6: answerQuestion()
    case 7, 8, 9: performOne()
    case 10: hangUpInApp()
    case 11: hangUpInCallKit()
    case 12: clock.advance([0, 0.5, 1, 3, 6][roll(5)])
    case 13: registration(engine.host.isRegistered ? roll(3) != 0 : true)
    case 14, 15, 16, 17, 18: farEnd()
    default:
      switch roll(6) {
      case 0: reset()
      case 1: emergency()
      case 2: newCore()
      case 3: engine.host.microphoneGranted.toggle()
      // The button is on the call screen.
      default: if engine.calls.hasLiveCall { try? engine.calls.setMuted(roll(2) == 0) }
      }
    }
  }

  // MARK: The user

  private func newTap(fromPhone: Bool) -> Tap {
    let tap = Tap("2\(100 + taps.count)", fromPhone: fromPhone)
    taps.append(tap)
    return tap
  }

  private func tap() {
    let tap = newTap(fromPhone: false)
    do {
      let id = try engine.calls.place(number: tap.number, callerId: nil, waits: roll(3) != 0)
      tap.id = id
      engine.calls.whenSent(id) { error in
        tap.answers += 1
        if error == nil, tap.invites == 0, tap.over != "hung up" { self.fault("said to be sent, and wasn't") }
        if error != nil, tap.invites > 0 { self.fault("said to have failed, and was sent") }
      }
    } catch {
      tap.over = tap.over ?? "refused by the engine"
      if (error as? VpEngineError) == .emergencyUseDialler { fault("an ordinary number taken for an emergency") }
    }
  }

  private func tapFromPhone() {
    let tap = newTap(fromPhone: true)
    coordinator.startFromSystem(tap.number) { outcome in
      tap.answers += 1
      if case .placed = outcome {
        if tap.invites == 0, tap.over != "hung up" { self.fault("placed, and never sent") }
      } else {
        if tap.invites > 0 { self.fault("a call from the phone failed, and was sent") }
        tap.over = tap.over ?? "failed"
      }
    }
  }

  private func hangUpInApp() {
    let live = engine.host.events.map(\.id).filter { engine.calls.state(of: $0).map { $0 != .ended } ?? false }
    guard let id = live.randomElement(using: &dice) else { return }
    hungUp(engine.host.events.first { $0.id == id }?.number)
    try? engine.calls.hangUp(id)
  }

  private func hangUpInCallKit() {
    // Also one that CallKit hasn't started yet.
    let all = Array(asked.keys).sorted { $0.uuidString < $1.uuidString }
    guard let id = all.randomElement(using: &dice) else { return }
    if asked[id]?.over == nil { hungUp(asked[id]?.number) }
    screens.remove(id)
    asked[id] = nil
    coordinator.performEnd(id) { if !$0 { self.fault("an End refused") } }
  }

  private func hungUp(_ number: String?) {
    guard let tap = taps.first(where: { $0.number == number }) else { return }
    if tap.invites == 0 { seen.insert("hung up first") }
    tap.over = tap.over ?? "hung up"
  }

  private func emergency() {
    let (questions, invites) = (questions.count, engine.host.invites.count)
    do {
      _ = try engine.calls.place(number: "000", callerId: nil, waits: true)
      fault("an emergency number was placed")
    } catch {
      if (error as? VpEngineError) != .emergencyUseDialler { fault("an emergency number refused for another reason") }
    }
    coordinator.startFromSystem("tel:000") {
      if $0 != .useDialler(emergencyNumber: "000") { self.fault("an emergency number from the phone went elsewhere") }
    }
    if self.questions.count != questions || engine.host.invites.count != invites { fault("an emergency number got through") }
    // The app drops what waits before the dialler opens.
    for tap in taps where tap.invites == 0 { tap.over = tap.over ?? "hung up" }
    engine.calls.cancelWaiting()
  }

  // MARK: liblinphone

  private func invited() -> EngineFakeLeg? {
    readEvents()
    guard let uri = engine.host.invites.last, let tap = taps.first(where: { uri.hasPrefix("sip:\($0.number)@") }) else {
      fault("an INVITE nobody asked for")
      return nil
    }
    tap.invites += 1
    seen.insert("sent")
    if tap.fromPhone { seen.insert("from the phone") }
    if tap.invites > 1 { fault("two INVITEs for one tap") }
    if let over = tap.over { fault("an INVITE after: \(over)") }
    if !performingStart { fault("an INVITE before CallKit's start") }
    if !engine.host.isRegistered { fault("an INVITE with no registration") }
    if let at = tap.askedAt, clock.now.timeIntervalSince(at) > 5 { fault("an INVITE after CallKit's time") }
    let leg = EngineFakeLeg(incoming: false)
    leg.remoteUser = tap.number
    leg.remoteName = nil
    legs.append(leg)
    engine.calls.legChanged(leg, .outgoingInit)
    if roll(8) == 0 { move(leg, .error) }
    return leg
  }

  private func move(_ leg: EngineFakeLeg, _ states: LpCallState...) {
    for s in states {
      leg.state = s
      engine.calls.legChanged(leg, s)
    }
  }

  private func farEnd() {
    guard let leg = legs.filter({ ![.end, .error, .released].contains($0.state) }).randomElement(using: &dice) else { return }
    switch leg.state {
    case .outgoingInit: move(leg, .outgoingProgress)
    case .outgoingProgress: move(leg, .outgoingRinging)
    case .outgoingRinging where roll(3) != 0:
      seen.insert("answered")
      move(leg, .connected, .streamsRunning)
    default: move(leg, .end)
    }
  }

  private func registration(_ up: Bool) {
    engine.host.isRegistered = up
    if up { engine.calls.registrationChanged(.ok, canRetry: false) }
    if !up, !accepted.isEmpty || !questions.isEmpty { seen.insert("lost registration") }
  }

  private func newCore() {
    for leg in legs { leg.state = .released }
    legs = []
    engine.calls.engineStopped(restarting: true)
    coordinator.engineStopped(restarting: true)
    coordinator.engineStarted()
  }

  /// liblinphone ends what it was told to end, a moment later.
  private func sweep() {
    for leg in legs where leg.did.contains("terminate") && ![.end, .error, .released].contains(leg.state) { move(leg, .end) }
    for leg in legs where [.end, .error].contains(leg.state) { move(leg, .released) }
    legs.removeAll { $0.state == .released }
    readEvents()
  }

  private func readEvents() {
    let events = engine.host.events[eventsRead...]
    eventsRead = engine.host.events.count
    for e in events {
      guard let tap = taps.first(where: { $0.number == e.number }) else { fault("the app hears of an unknown call"); continue }
      if let id = tap.id, id != e.id { fault("a call changed its id") }
      if tap.fromPhone { tap.id = e.id }
      if tap.ends > 0 { fault("news of a call that has ended") }
      if e.state == .ended {
        tap.ends += 1
        tap.over = tap.over ?? "ended \(e.endReason.map { "\($0)" } ?? "-")"
      }
      if e.state != .dialling, e.state != .ended, tap.invites == 0 { fault("\(e.state) with no INVITE") }
    }
  }

  // MARK: CallKit

  private func answerQuestion() {
    guard !questions.isEmpty else { return }
    let (request, done) = questions.removeFirst()
    let yes = roll(4) != 0
    if yes {
      accepted.append(request)
    } else if case .start(let id, _) = request {
      seen.insert("refused")
      if let tap = asked[id], tap.over == nil { tap.over = "refused" }
      asked[id] = nil
    }
    done(yes)
  }

  private func performOne() {
    guard !accepted.isEmpty else { return }
    let request = accepted.removeFirst()
    let ignore: (Bool) -> Void = { _ in }
    switch request {
    case .start(let id, let handle):
      if let at = asked[id]?.askedAt, clock.now.timeIntervalSince(at) >= 5 { seen.insert("no answer") }
      performingStart = true
      var answers = 0
      coordinator.performStart(id, handle.value) { ok in
        answers += 1
        let sent = self.asked[id]?.invites == 1
        if ok != true { self.asked[id] = nil } else { self.screens.insert(id) }
        if ok, !sent { self.fault("CallKit's start fulfilled with nothing sent") }
      }
      performingStart = false
      if answers != 1 { fault("a start answered \(answers) times") }
    case .answer(let id): if screens.contains(id) { coordinator.performAnswer(id, ignore) }
    case .hold(let id, let on): if screens.contains(id) { coordinator.performHold(id, on, ignore) }
    case .mute(let id, let on): if screens.contains(id) { coordinator.performMute(id, on, ignore) }
    case .group: break
    }
  }

  private func reset() {
    seen.insert("reset")
    for id in asked.keys { asked[id]?.over = asked[id]?.over ?? "reset" }
    (questions, accepted, screens, asked) = ([], [], [], [:])
    coordinator.providerReset()
  }

  private func finish() {
    for _ in 0..<200 where !questions.isEmpty || !accepted.isEmpty {
      answerQuestion()
      performOne()
      sweep()
    }
    clock.advance(30)
    sweep()
    for leg in legs { move(leg, .end) }
    sweep()
    for _ in 0..<200 where !questions.isEmpty || !accepted.isEmpty {
      answerQuestion()
      performOne()
      sweep()
    }
    if engine.calls.hasLiveCall || engine.calls.hasLegs { fault("the engine still has a call") }
    if !screens.isEmpty { fault("a call left in CallKit") }
    if engine.host.isMuted { fault("the next call would start muted") }
    for tap in taps {
      if tap.id != nil, tap.ends != 1 { fault("the app heard \(tap.ends) ends for one call") }
      if tap.id == nil, tap.invites > 0 { fault("an INVITE the app never heard of") }
      if tap.id != nil || tap.fromPhone, tap.answers != 1 { fault("\(tap.answers) answers for one call") }
    }
  }

  func reportIncoming(_ call: UUID, _ display: CallKitDisplay, _ done: @escaping @MainActor (CallKitRefusal?) -> Void) {
    fault("an outgoing call reported as incoming")
    done(nil)
  }
  func update(_ call: UUID, _ display: CallKitDisplay) { check(call, "an update") }
  func reportEnded(_ call: UUID, _ reason: CallKitEndReason) {
    check(call, "an end")
    screens.remove(call)
    asked[call] = nil
  }
  func reportOutgoingConnecting(_ call: UUID) { check(call, "connecting") }
  func reportOutgoingConnected(_ call: UUID) { check(call, "connected") }
  func keepAwake(_ on: Bool) {}
  func request(_ request: CallKitRequest, _ done: @escaping @MainActor (Bool) -> Void) {
    if case .start(let id, let handle) = request {
      guard let tap = taps.first(where: { $0.number == handle.value }) else { return fault("CallKit asked for an unknown call") }
      if tap.askedAt != nil { fault("CallKit asked twice for one tap") }
      if tap.invites > 0 { fault("CallKit asked after the INVITE") }
      tap.askedAt = clock.now
      asked[id] = tap
    }
    questions.append((request, done))
  }

  private func check(_ call: UUID, _ what: String) {
    if !screens.contains(call) { fault("\(what) for a call CallKit doesn't have") }
  }
}
