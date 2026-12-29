import XCTest

@testable import VpCore

/// A second random-order test, written by the reviewer from Apple's
/// documentation and the contract, not from CallCoordinator:
/// - PushKit: every push is reported, then completed, once.
///   https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit
/// - CallKit: a request is performed later, through the delegate; an action is
///   completed once and never after a reset or a timeout; the session is ours
///   only between didActivate and didDeactivate.
///   https://developer.apple.com/documentation/callkit/cxproviderdelegate
/// - The platform: one push and one INVITE for a call, in either order; either
///   may never come; the caller may give up at any time. A push may be repeated.
///   A cancel push may come too: before the call's own, after its INVITE, twice
///   or never.
///
/// CallCoordinatorFuzzTests checks that nothing is left over. This one keeps the
/// truth outside the coordinator and compares: is it the right call, and do the
/// screen, the engine, the microphone and the session agree?
@MainActor final class CallCoordinatorModelTests: XCTestCase {
  /// `SEED=n` for one, `SEEDS=n` for more than the usual 3,000.
  private var seeds: ClosedRange<Int> {
    let env = ProcessInfo.processInfo.environment
    return env["SEED"].flatMap(Int.init).map { $0...$0 } ?? 1...(env["SEEDS"].flatMap(Int.init) ?? 3000)
  }

  /// Every other seed has the push's id in the INVITE.
  func testScreenAndEngineAgreeInAnyOrderAtAll() {
    var faults: [String: (Int, UInt64)] = [:]
    var minutes = 0
    defer { if seeds.count >= 3000 { XCTAssertGreaterThan(minutes, 50, "iOS hardly ever ended a call") } }
    for seed in seeds {
      let world = World(seed: UInt64(seed), header: seed % 2 == 0)
      defer { minutes += world.minutes }
      for fault in world.run() {
        let old = faults[fault] ?? (0, UInt64(seed))
        faults[fault] = (old.0 + 1, old.1)
      }
    }
    XCTAssertTrue(faults.isEmpty, faults.map { "\($0.value.0)x (first seed \($0.value.1)) \($0.key)" }.sorted().joined(separator: "\n"))
  }
}

private struct Dice: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    // xorshift64*
    state ^= state >> 12
    state ^= state << 25
    state ^= state >> 27
    return state &* 0x2545_f491_4f6c_dd1d
  }
}

@MainActor private final class World: CallKitPresenting, VpCallControlling {
  /// A call as the platform knows it.
  final class Call {
    enum State { case notHere, ringing, up, over }
    let id: String
    let pushId: String
    /// Copies still to come: one, none or a repeat.
    var pushesDue: Int
    var pushed = false
    /// Cancel pushes still to come. Lost, repeated, early and late.
    var cancelsDue = 0
    var cancelledAt: TimeInterval?
    var inviteDue: Bool
    var state = State.notHere
    var held = false
    /// What its own push put on the screen, if anything.
    var pushScreen: UUID?
    /// The push put that there itself; it didn't find it there.
    var madeScreen = false
    /// When its push came, and whether that was an old one.
    var pushedAs = 0
    var sentOld = false
    /// iOS refused it for a Focus, so it rings and nobody sees it.
    var silent = false
    /// iOS has ended it, because nobody answered in time.
    var ringsOut = false
    /// The user said no to it, or iOS says they have blocked it.
    var mayDecline = false
    /// Its INVITE replaces this call: answering it ends that one.
    var replaces: Call?
    init(_ n: Int, pushes: Int, invite: Bool) {
      id = "call\(n)"
      pushId = "push\(n)"
      pushesDue = pushes
      inviteDue = invite
    }
  }

  /// A call as the phone's screen shows it.
  final class Screen {
    let id: UUID
    let outgoing: Bool
    var answered: Bool
    var answering = false
    var muted = false
    var held = false
    /// When iOS was told of it.
    var since: TimeInterval?
    init(_ id: UUID, outgoing: Bool) {
      self.id = id
      self.outgoing = outgoing
      answered = outgoing
    }
  }

  private var dice: Dice
  private let header: Bool
  private let clock = FakeClock()
  private var coordinator: CallCoordinator!
  private var faults: [String] = []

  private var platform: [Call] = []
  private var screens: [Screen] = []
  private var pendingReports: [() -> Void] = []
  private var requests: [CallKitRequest] = []
  private var failed: [UUID] = []
  private var names: [UUID: String] = [:]
  private var slowReports = false
  private var refusing: CallKitRefusal?
  private var generation = 0
  private var openActions = 0
  private var sessionActive = false
  private var engineHasSession = false
  private var micMuted = false
  private var pushesSent = 0
  private var pushesDone = 0
  private var reportsInPush: [UUID] = []
  private var inPush = false
  private var reported: Set<UUID> = []
  private var newsAt: [UUID: TimeInterval] = [:]
  private var mustNotStay: Set<UUID> = []
  /// The user ended a call before anyone knew whose it was.
  private var endedNameless = false
  private var step = 0
  /// How often iOS ended a call that nobody answered.
  private(set) var minutes = 0

  init(seed: UInt64, header: Bool) {
    dice = Dice(state: seed &* 0x9e37_79b9_7f4a_7c15 | 1)
    self.header = header
    coordinator = CallCoordinator(
      kit: self, scheduler: clock, emergencyNumber: { EmergencyNumbers.emergencyNumber(in: $0) }, isSignedIn: { true },
      clock: PushCallClock(uptime: { [clock] in MainActor.assumeIsolated { clock.now } }))
    coordinator.control = self
  }

  /// `TRACE=1 SEED=n` prints one story.
  private let tracing = ProcessInfo.processInfo.environment["TRACE"] != nil
  private func note(_ what: @autoclosure () -> String) { if tracing { print("T", step, what()) } }
  private func fault(_ what: String) {
    note("FAULT \(what)")
    if !faults.contains(what) { faults.append(what) }
  }
  private func roll(_ n: Int) -> Int { Int.random(in: 0..<n, using: &dice) }
  private func pick<T>(_ from: [T]) -> T? { from.randomElement(using: &dice) }
  private func screen(_ id: UUID) -> Screen? { screens.first { $0.id == id } }
  private func call(_ id: String) -> Call? { platform.first { $0.id == id } }

  // ---- the story

  func run() -> [String] {
    for _ in 0..<45 {
      step += 1
      act()
      settleSession()
      if engineHasSession != sessionActive { fault("the engine and CallKit disagree about the audio session") }
      if requests.isEmpty { checkMute() }
      checkRinging()
    }
    finish()
    return faults
  }

  private func act() {
    switch roll(20) {
    case 0, 1:
      if platform.filter({ $0.state != .over }).count >= 2 { return }
      let kind = roll(10)
      // Mostly both; a caller who gives up early leaves only the push; an app in
      // front may get only the INVITE.
      let new = Call(platform.count + 1, pushes: kind == 0 ? 0 : kind == 3 ? 2 : 1, invite: kind > 2 || kind == 0)
      // The caller gave up; or, rarely, the INVITE is on its way all the same.
      if !new.inviteDue || roll(8) == 0 { new.cancelsDue = roll(3) }
      platform.append(new)
    case 2, 3: if let c = pick(platform.filter { $0.pushesDue > 0 }) { push(c) }
    case 4: if let c = pick(platform.filter { $0.cancelsDue > 0 }) { cancelPush(c) }
    case 5, 6, 7: if let c = pick(platform.filter { $0.inviteDue }) { invite(c) }
    case 8:
      if let c = pick(platform.filter { $0.state == .ringing || $0.state == .up }) {
        if c.state == .ringing || roll(8) == 0 { c.cancelsDue += roll(3) }
        // Sometimes SIP's own CANCEL is lost, or late.
        if c.cancelsDue == 0 || roll(3) > 0 { ends(c, .remote) }
      }
    case 9, 10: if let s = pick(screens.filter { !$0.answered && !$0.answering }) { userAnswers(s) }
    case 11: if let s = pick(screens) { userEnds(s) }
    case 12:
      if let s = pick(screens.filter(\.answered)) { user(.mute(s.id, !s.muted)) }
    case 13: if let s = pick(screens.filter(\.answered)) { user(.hold(s.id, !s.held)) }
    case 14: inTheApp()
    case 15:
      if roll(3) == 0 { coordinator.registered() }
      clock.advance([0, 1, 2, 3, 3, 5, 11, 61][roll(8)])
    case 16: performRequests()
    case 17:
      if roll(2) == 0 { slowReports.toggle() } else { answerReports() }
    case 18: if roll(4) == 0 { refusing = refusing == nil ? [.focus, .blocked][roll(2)] : nil }
    default:
      switch roll(8) {
      case 0: reset()
      case 1: restart()
      default: performRequests()
      }
    }
  }

  private func push(_ c: Call) {
    note("push \(c.id)")
    c.pushesDue -= 1
    let first = !c.pushed
    c.pushed = true
    let isOver = c.cancelledAt.map { clock.now - $0 <= CallCoordinator.endedPushLifetime } ?? false
    pushesSent += 1
    reportsInPush = []
    let before = pushesDone
    let there = platform.compactMap(\.pushScreen)
    let known = reported
    let old = roll(12) == 0
    if first {
      c.pushedAs = pushesSent
      c.sentOld = old
    }
    inPush = true
    defer { inPush = false }
    coordinator.pushArrived(.incomingCall(pushId: c.pushId, sentAt: old ? "2020-01-01T00:00:00Z" : nil)) {
      self.pushesDone += 1
    }
    if reportsInPush.count != 1 { fault("a push reported \(reportsInPush.count) times") }
    if pushesDone > before && !pendingReports.isEmpty && slowReports { fault("push completed before CallKit answered") }
    if let id = reportsInPush.first {
      if isOver, !known.contains(id) { mustNotStay.insert(id) }
      if first, !isOver { newsAt[id] = clock.now }
    }
    if first, let id = reportsInPush.first, screen(id) != nil || !pendingReports.isEmpty {
      c.pushScreen = id
      c.madeScreen = !there.contains(id)
    }
    reportsInPush = []
  }

  private func cancelPush(_ c: Call) {
    note("cancel \(c.id)")
    c.cancelsDue -= 1
    c.cancelledAt = clock.now
    if c.state != .up { c.mayDecline = true }
    let up = platform.filter { $0.state == .up }
    // Shown for this call alone, and nothing has come for it but its push.
    let sharing = platform.filter { $0 !== c && $0.pushScreen != nil && $0.pushScreen == c.pushScreen }
    let shared = !sharing.isEmpty
    let own = c.madeScreen && !shared ? c.pushScreen.flatMap { screen($0) != nil && names[$0] == nil ? $0 : nil } : nil
    pushesSent += 1
    reportsInPush = []
    inPush = true
    defer { inPush = false }
    coordinator.pushArrived(.callCancelled(pushId: c.pushId)) { self.pushesDone += 1 }
    if reportsInPush.count != 1 { fault("a cancel push reported \(reportsInPush.count) times") }
    reportsInPush = []
    if up.contains(where: { $0.state != .up }) { fault("a push ended an answered call") }
    // One screen stood for more than one push: it is the next one's now.
    if let id = c.pushScreen, shared, names[id] == nil {
      if c.madeScreen, let next = sharing.min(by: { $0.pushedAs < $1.pushedAs }) { next.madeScreen = true }
      // An old push may only have been reported there.
      if sharing.contains(where: \.sentOld) { sharing.forEach { $0.mayDecline = true; $0.madeScreen = false } }
      c.madeScreen = false
      c.pushScreen = nil
    }
    if pendingReports.isEmpty, let own, screen(own) != nil { fault("a cancelled call still on screen") }
  }

  /// No INVITE: 10 s at most, or 13 once the user has answered. Another call's push may have found it there, and
  /// starts that again.
  private func checkRinging() {
    for s in screens where names[s.id] == nil && !s.answered {
      let limit = s.answering ? CallCoordinator.answeredInviteTimeout : CallCoordinator.inviteTimeout
      if let at = newsAt[s.id], clock.now - at > limit { fault("rang too long with no INVITE") }
      if pendingReports.isEmpty, mustNotStay.contains(s.id) { fault("a cancelled call rang again") }
    }
  }

  private func invite(_ c: Call) {
    note("invite \(c.id)")
    c.inviteDue = false
    c.state = .ringing
    if roll(6) == 0 { c.replaces = platform.first { $0 !== c && $0.state == .up } }
    let own = c.madeScreen ? c.pushScreen.flatMap { screen($0) != nil && names[$0] == nil ? $0 : nil } : nil
    coordinator.incomingInvite(
      callId: c.id, caller: VpCallerDisplay(number: "0491570156", name: "Caller \(c.id)"),
      pushId: header ? c.pushId : nil)
    if header, let own, screen(own) != nil, names[own] != "Caller \(c.id)" { fault("an INVITE left its own push waiting") }
  }

  private func ends(_ c: Call, _ why: VpEndReason) {
    if c.state == .over { return }
    note("ends \(c.id) \(why)")
    c.state = .over
    coordinator.ended(callId: c.id, reason: why)
    if micMuted, !platform.contains(where: { $0.state == .up || $0.state == .ringing }) { setMuted(false) }
  }

  /// The user in our own screen: the engine acts first and then reports.
  private func inTheApp() {
    guard let c = pick(platform.filter { $0.state == .ringing || $0.state == .up }) else { return }
    switch (roll(4), c.state) {
    case (0, .ringing):
      for other in platform where other !== c && other.state == .up && !other.held { hold(other, true) }
      comesUp(c)
    case (1, _): ends(c, c.state == .ringing ? .declined : .local)
    case (2, .up): setMuted(!micMuted)
    case (3, .up): hold(c, !c.held)
    default: break
    }
  }

  /// The engine answers: liblinphone ends the replaced call before or after the
  /// new one is up.
  private func comesUp(_ c: Call) {
    let old = c.replaces.flatMap { $0.state == .up ? $0 : nil }
    let first = roll(2) == 0
    c.state = .up
    if first, let old { ends(old, .remote) }
    if c.state == .up { coordinator.connected(callId: c.id) }
    if !first, let old { ends(old, .remote) }
  }

  private func hold(_ c: Call, _ on: Bool) {
    c.held = on
    coordinator.held(callId: c.id, held: on)
  }

  private func restart() {
    note("restart")
    for c in platform where c.state == .ringing || c.state == .up { c.state = .over }
    coordinator.engineStopped(restarting: true)
    // A new Core: microphone on, no session until it is told.
    micMuted = false
    engineHasSession = false
    coordinator.engineStarted()
  }

  // ---- the phone

  private func userAnswers(_ s: Screen) {
    if let other = screens.first(where: { $0 !== s && $0.answered && !$0.held }) {
      if roll(2) == 0 { user(.hold(other.id, true)) } else { userEnds(other) }
    }
    // Ending the other may have been the last thing this one waited for.
    if screen(s.id) != nil { user(.answer(s.id)) }
  }

  private func userEnds(_ s: Screen) {
    note("user ends \(s.id.uuidString.prefix(4))")
    let its = platform.first { names[s.id] == "Caller \($0.id)" } ?? platform.first { $0.madeScreen && $0.pushScreen == s.id }
    its?.mayDecline = true
    // In the seconds in which iOS does it: it may be taken for that.
    if let at = s.since, clock.now - at > 59, clock.now - at < 65 { its?.ringsOut = true }
    if names[s.id] == nil { endedNameless = true }
    screens.removeAll { $0 === s }
    complete { self.coordinator.performEnd(s.id, $0) } then: { ok in
      if !ok { self.fault("an End refused") }
    }
  }

  /// iOS ends what nobody answers. Not one that it took long to show: no iPhone does.
  private func ringsForAMinute(_ s: Screen, since at: TimeInterval) {
    s.since = at
    let took = clock.now - at
    if took > 4 { return }
    _ = clock.after(60.06 - took) { [weak self, weak s] in
      guard let self, let s, self.screens.contains(where: { $0 === s }), !s.answered, !s.answering else { return }
      self.note("iOS ends \(s.id.uuidString.prefix(4))")
      let its = self.platform.first { self.names[s.id] == "Caller \($0.id)" }
      // Answered in our own screen, and CallKit hasn't caught up: ended as ever.
      if its?.state == .up { its?.mayDecline = true } else { its?.ringsOut = true }
      self.screens.removeAll { $0 === s }
      self.minutes += 1
      self.complete { self.coordinator.performEnd(s.id, $0) } then: { if !$0 { self.fault("an End refused") } }
      if let its, its.ringsOut, its.state != .over { self.fault("a call that rang out is still there") }
    }
  }

  private func user(_ request: CallKitRequest) { perform(request) }

  private func perform(_ request: CallKitRequest) {
    note("perform \(request)")
    switch request {
    case .start(let id, let handle):
      complete { self.coordinator.performStart(id, handle.value, $0) } then: { ok in
        if ok { self.screens.append(Screen(id, outgoing: true)) }
      }
    case .answer(let id):
      guard let s = screen(id) else { return }
      s.answering = true
      complete { self.coordinator.performAnswer(id, $0) } then: { ok in
        s.answering = false
        // A failed answer ends the call, but an end reported at the same moment
        // is not a fault.
        if ok { s.answered = true } else { self.failed.append(id); self.screens.removeAll { $0 === s } }
      }
    case .hold(let id, let on):
      guard let s = screen(id) else { return }
      complete { self.coordinator.performHold(id, on, $0) } then: { if $0 { s.held = on } }
    case .mute(let id, let on):
      guard let s = screen(id) else { return }
      complete { self.coordinator.performMute(id, on, $0) } then: { if $0 { s.muted = on } }
    case .group: break
    }
  }

  private func complete(_ action: (@escaping (Bool) -> Void) -> Void, then: @escaping (Bool) -> Void) {
    openActions += 1
    var completed = false
    let mine = generation
    action { ok in
      if completed { return self.fault("an action completed twice") }
      completed = true
      if mine != self.generation { return self.fault("an action completed after a reset") }
      self.openActions -= 1
      then(ok)
    }
  }

  private func performRequests() {
    let all = requests
    requests = []
    all.forEach(perform)
  }

  private func answerReports() {
    while !pendingReports.isEmpty { pendingReports.removeFirst()() }
  }

  private func reset() {
    note("reset")
    generation += 1
    openActions = 0
    screens = []
    requests = []
    // The session goes with the provider's calls, with no didDeactivate.
    sessionActive = false
    for c in platform where !c.silent { c.mayDecline = true }
    coordinator.providerReset()
  }

  /// didActivate once an answered call isn't held; didDeactivate after the last.
  private func settleSession() {
    let wanted = screens.contains { $0.answered && !$0.held }
    guard wanted != sessionActive else { return }
    sessionActive = wanted
    if wanted { coordinator.audioActivated() } else { coordinator.audioDeactivated() }
  }

  private func finish() {
    refusing = nil
    slowReports = false
    answerReports()
    for c in platform where c.inviteDue { invite(c) }
    clock.advance(30)
    for _ in 0..<6 { performRequests() }
    settleSession()

    if !requests.isEmpty { fault("still asking CallKit for things") }
    if openActions != 0 { fault("an action never completed") }
    if pushesDone != pushesSent { fault("a push never completed, or twice") }
    if engineHasSession != sessionActive { fault("the engine and CallKit disagree about the audio session") }
    let live = platform.filter { ($0.state == .ringing && !$0.silent) || $0.state == .up }
    if live.count > screens.count { fault("a real call with no screen") }
    if live.count < screens.count { fault("a call on screen that isn't there") }
    let up = screens.filter(\.answered)
    if up.count != platform.filter({ $0.state == .up }).count { fault("answered on one side only") }
    checkMute()
    if up.filter(\.held).count != platform.filter({ $0.state == .up && $0.held }).count { fault("held on one side only") }
  }

  private func checkMute() {
    for s in screens where s.answered && s.muted != micMuted {
      fault("CallKit shows \(s.muted ? "muted" : "not muted") and the microphone is \(micMuted ? "off" : "on")")
    }
  }

  // ---- CallKitPresenting

  func reportIncoming(_ id: UUID, _ display: CallKitDisplay, _ done: @escaping @MainActor (CallKitRefusal?) -> Void) {
    reportsInPush.append(id)
    reported.insert(id)
    note("report \(id.uuidString.prefix(4)) \(display.name ?? "-")")
    names[id] = display.name
    let refusal = refusing
    let at = clock.now
    // Inside a push only a repeat has a name, and what iOS says to that decides
    // nothing about the call.
    let its = inPush ? nil : platform.first { display.name == "Caller \($0.id)" }
    let answer = {
      if self.screen(id) != nil { return done(.alreadyExists) }
      if refusal == nil {
        let s = Screen(id, outgoing: false)
        self.screens.append(s)
        self.ringsForAMinute(s, since: at)
      }
      its?.silent = refusal == .focus
      if refusal == .blocked { its?.mayDecline = true }
      done(refusal)
    }
    // CallKit answers in the order it was asked.
    if slowReports || !pendingReports.isEmpty { pendingReports.append(answer) } else { answer() }
  }

  func update(_ id: UUID, _ display: CallKitDisplay) {
    names[id] = display.name
    if screen(id) == nil { fault("an update for no call") }
  }
  func reportEnded(_ id: UUID, _ reason: CallKitEndReason) {
    note("ended \(id.uuidString.prefix(4)) \(reason)")
    if screen(id) == nil, !failed.contains(id) { fault("an end for no call") }
    if screen(id)?.answering == true, names[id] == nil, reason == .remoteEnded, !platform.contains(where: { $0.cancelledAt != nil }) {
      fault("hung up on somebody who had answered")
    }
    screens.removeAll { $0.id == id }
  }
  func reportOutgoingConnecting(_ id: UUID) {}
  func reportOutgoingConnected(_ id: UUID) {}
  func keepAwake(_ on: Bool) {}
  func request(_ request: CallKitRequest, _ done: @escaping @MainActor (Bool) -> Void) {
    requests.append(request)
    done(true)
  }

  // ---- VpCallControlling

  // OutgoingCallModelTests has these.
  func placeCall(number: String, callerId: String?) throws -> String { throw VpEngineError.notRegistered }
  func startCall(callId: String) throws { fault("started a call nobody made") }
  func startRefused(callId: String) { fault("refused a call nobody made") }
  func whenSent(callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void) { done(nil) }

  func answer(callId: String) throws {
    guard let c = call(callId), c.state == .ringing else {
      fault("answered a call that isn't ringing")
      throw VpEngineError.invalidState("not ringing")
    }
    comesUp(c)
  }

  func decline(callId: String) throws {
    guard let c = call(callId), c.state == .ringing else {
      fault("declined a call that isn't ringing")
      throw VpEngineError.invalidState("not ringing")
    }
    // Its own push's screen, unless another call's INVITE has taken that one.
    let named = screens.first { names[$0.id] == "Caller \(callId)" }
    let nameless = c.pushScreen.flatMap(screen).flatMap { names[$0.id] == nil ? $0 : nil }
    // The user may have ended this call while another, that its push was reported
    // as, is still waiting.
    if named != nil || (nameless != nil && !c.mayDecline) { fault("declined a call that is still ringing on screen") }
    if (header || c.silent || !endedNameless) && !c.mayDecline { fault("declined a call nobody declined") }
    ends(c, .declined)
  }

  func hangUp(callId: String) throws { if let c = call(callId) { ends(c, .local) } }

  func rangOut(callId: String) {
    guard let c = call(callId), c.state == .ringing else { return fault("let a call ring out that isn't ringing") }
    // Only for the one iOS has just ended.
    if !c.ringsOut { fault("a call rings out that iOS didn't end") }
    ends(c, .remote)
  }

  func keepOnHold(callId: String) throws { try setHeld(callId: callId, held: true) }
  func setHeld(callId: String, held: Bool) throws {
    guard let c = call(callId), c.state == .up else { throw VpEngineError.invalidState("not up") }
    if c.held != held { hold(c, held) }
  }

  func setMuted(_ muted: Bool) {
    note("engine mute \(muted)")
    micMuted = muted
    coordinator.muteChanged(muted)
  }

  func sendDtmf(callId: String, digits: String) throws {}
  func audioSessionActivated() { engineHasSession = true }
  func audioSessionDeactivated() { engineHasSession = false }
  var hasLiveCall: Bool { platform.contains { $0.state == .up || $0.state == .ringing } }
  func wakeForPush(pushId: String?) {}
}
