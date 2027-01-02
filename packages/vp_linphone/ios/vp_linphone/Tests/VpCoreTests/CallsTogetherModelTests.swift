import XCTest

@testable import VpCore

/// Random orders of everything at once: taps in the app and on iOS's screen, far
/// ends that answer, refuse, hold and hang up, pushes, sign-outs, new Cores, a
/// forced update and emergency numbers, with the real rules on both sides
/// (`CallsTogether`). After each step:
/// - nobody hears the microphone while the user's last word on that call was Hold,
///   while the app shows it as on hold or over, or after a Mute;
/// - nothing goes out once the phone's dialler has an emergency number, and iOS isn't
///   asked to resume, answer or start a call of ours;
/// - a call the user answers is not declined.
/// And when all is quiet, a call shown as connected has its sound, the app and iOS's screen show the same calls, each
/// on hold, muted and merged alike, each ended once, and no timer is left.
@MainActor final class CallsTogetherModelTests: XCTestCase {
  /// `SEED=n` for one, `SEEDS=n` for more than the usual 3,000, `FROM=n` for others,
  /// `TRACE=1` to read its story.
  func testAnyOrder() { tell(more: false) }

  /// The same, and with it what goes wrong around a call: media that isn't SRTP, an
  /// end or an answer liblinphone refuses, a start iOS refuses, CallKit starting
  /// over, cancel pushes, repeated pushes, an audio session that opens late or is
  /// interrupted, and a sign-out in the middle of any of it with a new sign-in straight after.
  func testAnyOrderWithTroubles() {
    tell(more: true, Self.troubles)
  }

  /// And with one number for every call, in and out: a company's line.
  /// Nothing may be taken for another call by its number, and a merge that
  /// liblinphone would end a call for is refused.
  func testAnyOrderWithOneNumber() {
    tell(more: true, oneNumber: "0491570156", Self.troubles + ["merge refused"])
  }

  private static let troubles = [
    "plain", "reset", "signed out", "signed out in a call", "cancelled", "late session", "refused end", "interrupted",
    "rang out", "mobile call",
  ]

  private func tell(more: Bool, oneNumber: String? = nil, _ kinds: [String] = []) {
    let env = ProcessInfo.processInfo.environment
    let from = env["FROM"].flatMap(Int.init) ?? 1
    let seeds = env["SEED"].flatMap(Int.init).map { $0...$0 } ?? from...(from - 1 + (env["SEEDS"].flatMap(Int.init) ?? 3000))
    var faults: [String: (count: Int, first: Int)] = [:]
    var seen: [String: Int] = [:]
    for seed in seeds {
      let story = Story(seed: UInt64(seed), more: more, oneNumber: oneNumber)
      for fault in story.run() { faults[fault] = ((faults[fault]?.count ?? 0) + 1, faults[fault]?.first ?? seed) }
      for what in story.seen { seen[what, default: 0] += 1 }
    }
    XCTAssertTrue(
      faults.isEmpty,
      "\n" + faults.map { "\($0.value.count)x (first seed \($0.value.first)) \($0.key)" }.sorted().joined(separator: "\n"))
    // A model that never gets anywhere finds nothing.
    guard seeds.count >= 3000 else { return }
    for what in ["two up", "merged", "transferred", "emergency", "new core", "answered", "answered early", "push", "refusing", "muted", "early"] + kinds {
      XCTAssertGreaterThan(seen[what] ?? 0, 100, what)
    }
  }
}

private struct StoryDice: RandomNumberGenerator {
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

@MainActor private final class Story {
  private let phone = CallsTogether()
  private var calls: EngineCalls { phone.calls }
  private var dice: StoryDice
  private(set) var seen: Set<String> = []
  private var numbers = 200
  /// The user's last word: on hold.
  private var held: Set<String> = []
  /// Muted by the user, and the calls that were there then.
  private var muted: Set<String>?
  /// Answered by the user, and not ended by them.
  private var answered: Set<String> = []
  private var answeredAt: [String: Date] = [:]
  /// The user has merged two calls, and that may still wait.
  private var isMerging = false
  private var pushes = 0
  private var refusing = false
  private let tracing = ProcessInfo.processInfo.environment["TRACE"] != nil

  private let more: Bool
  /// For a part of the story: iOS holds ours for it, or not, as in any other.
  private let hasMobileCall: Bool
  private let refusesResumes: Bool
  /// Pushes whose call may still come.
  private var pushed: [String] = []
  /// And how much each had been told before.
  private var rangOut: [(leg: CallsTogether.Leg, did: Int)] = []

  init(seed: UInt64, more: Bool, oneNumber: String?) {
    self.more = more
    phone.oneNumber = oneNumber
    phone.countsTaps = true
    dice = StoryDice(state: seed)
    phone.keepsSession = seed % 4 == 0
    hasMobileCall = seed % 3 == 0
    refusesResumes = seed % 5 == 0
    phone.listsDialler = seed % 2 == 0
    phone.onFailure = { [unowned self] id, command in
      self.note("failed: \(id) \(command)")
      if command == .hold { self.held.remove(id) }
      if command == .resume { self.held.insert(id) }
    }
    phone.onDecline = { [unowned self] leg in
      // The call before it hasn't settled in all the time an answer waits.
      let waited = self.phone.id(leg).flatMap { self.answeredAt[$0] }.map { self.phone.clock.now.timeIntervalSince($0) } ?? 0
      if let id = self.phone.id(leg), self.answered.contains(id), !self.refusing, !leg.refusesAnswer, waited < EngineCalls.answerWait {
        self.fault(Self.declined)
      }
    }
  }

  private func note(_ what: @autoclosure () -> String) {
    if !tracing { return }
    let legs = phone.legs.map { leg in
      let screen = phone.screen(leg).map { "iOS\($0.active ? "" : " ringing")\($0.held ? " held" : "")" } ?? "no iOS"
      return "\(name(leg)) \(leg.state)\(leg.microphoneOff ? " mic off" : "") \(leg.merged): "
        + "\(phone.state(leg).map { "\($0)" } ?? "-"), \(screen)"
    }
    print("T", what(), "   ", legs.joined(separator: " | "))
  }
  private func roll(_ n: Int) -> Int { Int.random(in: 0..<n, using: &dice) }
  private func pick<T>(_ from: [T]) -> T? { from.randomElement(using: &dice) }
  private func fault(_ what: String) {
    note("FAULT \(what)")
    phone.fault(what)
  }
  private func name(_ leg: CallsTogether.Leg) -> String { phone.id(leg) ?? "?\(leg.number)" }

  func run() -> [String] {
    for step in 0..<40 {
      // Not by the dice, or every seed would tell another story than before.
      if hasMobileCall, step == 12 || step == 28 {
        note("a mobile call \(step == 12)")
        seen.insert("mobile call")
        phone.mobileCall = step == 12
      }
      if refusesResumes, step == 18 || step == 30 {
        note("iOS refuses resumes \(step == 18)")
        phone.refusesResumes = step == 18
      }
      act()
      phone.turn()
      check()
      if isLost { return phone.faults }
      if roll(8) == 0 {
        quiet()
        if isLost { return phone.faults }
      }
    }
    mergesAgain()
    if isLost { return phone.faults }
    end()
    return phone.faults
  }

  /// iOS's screen still shows two calls merged that aren't. Merged again, held and resumed.
  private func mergesAgain() {
    let up = live
    guard up.count == 2, up.allSatisfy({ $0.conference == nil && phone.screen($0)?.group != nil }) else { return }
    seen.insert("merged again")
    merge()
    quiet()
    for on in [true, false] where !isLost {
      guard let id = up.first.flatMap(phone.id), up.allSatisfy({ $0.conference != nil }) else { return }
      user()
      note("\(on ? "hold" : "resume") \(id), merged again")
      if on {
        if (try? calls.hold(id)) != nil { held.formUnion(merges(id)) }
      } else {
        held.subtract(merges(id))
        tapsResume(merges(id))
        try? calls.resume(id)
      }
      phone.turn()
      check()
      quiet()
    }
  }

  /// What follows from a fault is no fault of its own. A lost call is only lost.
  private var isLost: Bool { phone.faults.contains { $0 != Self.declined } }
  private static let declined = "a call the user answered was declined"

  private var live: [CallsTogether.Leg] { phone.legs.filter { !$0.isOver && !$0.isRinging && phone.id($0) != nil } }
  private var ringing: [CallsTogether.Leg] { phone.legs.filter { $0.isRinging && phone.id($0) != nil } }

  private func act() {
    if more, roll(10) == 0 { return trouble() }
    // Calls end sooner here, so two are up together less often.
    if more, live.count == 2, roll(5) == 0 { return merge() }
    switch roll(30) {
    case 0, 1, 2: comesIn()
    case 3: push()
    case 4, 5: calling()
    case 6, 7, 8: answer()
    case 9, 10: hold()
    case 11, 12: resume()
    case 13, 14: onScreen()
    case 15: mute()
    case 16: merge()
    case 17: transfer()
    case 18: hangUp()
    case 19, 20, 21, 22, 23: farEnd()
    case 24, 25: phone.performOne()
    case 26: phone.clock.advance([0.5, 1, 4, 11][roll(4)])
    default:
      switch roll(8) {
      case 0, 1: emergency()
      case 2: newCore()
      case 3:
        refusing.toggle()
        if refusing { seen.insert("refusing") }
        note("refuse new calls \(refusing)")
        calls.refuseNewCalls(refusing)
      case 4: registration()
      default: farEnd()
      }
    }
  }

  // MARK: Troubles

  private func trouble() {
    switch roll(16) {
    case 14, 15: minute()
    case 0, 1:
      // From the start, or with an offer in the middle of the call.
      guard let leg = pick(phone.legs.filter { !$0.isOver }) else { return }
      note("\(name(leg)) has plain media")
      seen.insert("plain")
      if roll(3) == 0 {
        seen.insert("refused end")
        phone.refusesEnds = true
      }
      leg.encryption = .none
      phone.theyHold(leg, leg.heldByThem)
    case 2:
      guard let leg = pick(ringing) else { return }
      note("\(name(leg)) can't be answered")
      leg.refusesAnswer = true
    case 3:
      note("iOS refuses starts")
      phone.refusesStart.toggle()
    case 4:
      note("CallKit starts over")
      seen.insert("reset")
      answered = []
      phone.resets()
    case 5, 6:
      guard let id = pick(pushed) else { return }
      note("cancel \(id)")
      seen.insert("cancelled")
      phone.coordinator.pushArrived(.callCancelled(pushId: id)) {}
    case 7:
      guard let id = pick(pushed) else { return }
      note("push \(id) again")
      phone.coordinator.pushArrived(.incomingCall(pushId: id, sentAt: nil)) {}
    case 8:
      note("the session opens late")
      seen.insert("late session")
      phone.opensLater = true
    case 9:
      guard let leg = pick(phone.legs.filter { !$0.isOver }) else { return }
      note("\(name(leg)) fails")
      phone.over(leg, .error)
    case 10, 11:
      note("something else has the sound")
      seen.insert("interrupted")
      phone.isAudioInterrupted = true
    default: signOut()
    }
  }

  /// One that nobody answers, and iOS ends it.
  private func minute() {
    phone.performRequests()
    let unanswered = ringing.filter { leg in phone.id(leg).map { !answered.contains($0) } ?? false }
    guard let leg = pick(unanswered), let screen = phone.screen(leg), !screen.active else { return }
    phone.minuteIsUp(screen)
    guard phone.legs.contains(where: { $0 === leg }), phone.screen(leg) == nil, !leg.isOver else { return }
    note("\(name(leg)) rang for its minute")
    seen.insert("rang out")
    rangOut.append((leg, leg.did.count))
    if phone.state(leg) != .ended { fault("a call that rang out is still in the app") }
  }

  private func signOut() {
    note("sign-out")
    seen.insert("signed out")
    if !live.isEmpty { seen.insert("signed out in a call") }
    answered = []
    phone.signsOut { [unowned self] in
      for _ in 0..<roll(4) {
        switch roll(4) {
        case 0: phone.performRequests()
        case 1: farEnd()
        case 2: comesIn()
        default: phone.clock.advance(1)
        }
      }
    }
    if calls.hasLiveCall { fault("a call goes on after the sign-out") }
    if !phone.screens.isEmpty { fault("a call on iOS's screen after the sign-out") }
    if phone.shown.values.contains(where: { $0.state != .ended }) { fault("a call in the app after the sign-out") }
    phone.isSignedIn = true
    held = []
    note("signed in again")
  }

  // MARK: The platform

  private func number() -> String {
    numbers += 1
    return "\(numbers)"
  }

  private func comesIn() {
    guard phone.legs.filter({ !$0.isOver }).count < 2 else { return }
    let number = number()
    note("INVITE from \(number)")
    phone.invited(number, push: roll(2) == 0 ? "p\(pushes)" : nil)
  }

  private func push() {
    guard phone.legs.filter({ !$0.isOver }).count < 2 else { return }
    pushes += 1
    seen.insert("push")
    pushed.append("p\(pushes)")
    note("push p\(pushes)")
    phone.coordinator.pushArrived(.incomingCall(pushId: "p\(pushes)", sentAt: nil)) {}
  }

  private func farEnd() {
    guard let leg = pick(phone.legs.filter { !$0.isOver }) else { return }
    switch roll(10) {
    case 0:
      note("\(name(leg)) hangs up")
      phone.over(leg)
    case 1, 2:
      let on = !leg.heldByThem
      note("\(name(leg)) holds \(on)")
      phone.theyHold(leg, on)
    case 3:
      note("\(name(leg)) refuses in \(leg.state)")
      phone.answers(leg, false)
    default:
      note("\(name(leg)) answers in \(leg.state)")
      phone.answers(leg)
    }
  }

  private func registration() {
    phone.isRegistered.toggle()
    note("registered \(phone.isRegistered)")
    if phone.isRegistered {
      calls.registrationChanged(.ok, canRetry: false)
      phone.coordinator.registered()
    }
  }

  private func newCore() {
    guard roll(3) == 0 else { return }
    seen.insert("new core")
    let restarting = roll(2) == 0
    note("new core, restarting \(restarting)")
    phone.newCore(restarting: restarting)
  }

  // MARK: The user

  /// Something of the user's own: the emergency call is behind them.
  private func user() { phone.emergency = false }

  private func calling() {
    let number = number()
    user()
    let id = try? phone.place(number, waits: roll(2) == 0)
    note("call \(number): \(id ?? "refused")")
  }

  /// On iOS's screen, before the INVITE is here.
  private func answerEarly() {
    phone.performRequests()
    let waiting = phone.screens.filter { s in !s.active && !phone.legs.contains { $0.number == s.number } }
    guard let screen = pick(waiting) else { return }
    user()
    seen.insert("answered early")
    note("answer \(screen.number) before its INVITE")
    phone.perform(.answer(screen.id))
  }

  private func answer() {
    if roll(4) == 0 { return answerEarly() }
    guard let leg = pick(ringing), let id = phone.id(leg) else { return }
    user()
    // CallKit goes in order: what we asked for before comes first.
    phone.performRequests()
    if let screen = phone.screen(leg), !leg.isOver, roll(3) > 0 {
      note("answer \(id) on iOS's screen")
      answered.insert(id)
      answeredAt[id] = phone.clock.now
      phone.perform(.answer(screen.id))
    } else {
      note("answer \(id) in the app")
      taps([id])
      if (try? calls.answer(id)) != nil {
        answered.insert(id)
        answeredAt[id] = phone.clock.now
      }
    }
    seen.insert("answered")
    if live.count > 1 { seen.insert("two up") }
  }

  private func merges(_ id: String) -> [String] {
    guard let c = phone.leg(id)?.conference else { return [id] }
    return phone.legs.filter { $0.conference === c }.compactMap(phone.id)
  }

  private func hold() {
    guard let leg = pick(live), let id = phone.id(leg) else { return }
    user()
    let all = merges(id)
    let took = (try? calls.hold(id)) != nil
    note("hold \(id): \(took)")
    if took, phone.state(leg) == .heldByMe { held.formUnion(all) }
  }

  private func taps(_ ids: [String]) {
    for leg in ids.compactMap(phone.leg) { phone.screen(leg)?.isTapped = true }
  }
  /// One of a merge that was dropped, too: iOS's screen is put right with it.
  private func tapsResume(_ ids: [String]) {
    taps(ids)
    // On a call that isn't on hold it does nothing.
    let isOnHold = ids.contains { phone.leg($0).flatMap(phone.state) == .heldByMe }
    if !isMerging, isOnHold { phone.screens.forEach { $0.isResumed = true } }
  }

  private func resume() {
    guard let leg = pick(live), let id = phone.id(leg) else { return }
    user()
    let all = merges(id)
    held.subtract(all)
    // Of a merge that waits as well: both come back.
    tapsResume(isMerging ? live.compactMap(phone.id) : all)
    let took = (try? calls.resume(id)) != nil
    note("resume \(id): \(took)")
  }

  /// Hold, resume, mute and merge as CallKit asks, a mobile call's hold as well.
  private func onScreen() {
    phone.performRequests()
    let up = phone.screens.filter(\.active)
    guard let screen = pick(up) else { return }
    let leg = phone.legs.first { $0.number == screen.number }
    let id = leg.flatMap(phone.id)
    user()
    switch roll(4) {
    case 0, 1:
      let on = !screen.held
      note("iOS: hold \(id ?? "-") \(on)")
      let all = id.map(merges) ?? []
      if !on {
        held.subtract(all)
        tapsResume(isMerging ? live.compactMap(phone.id) : all)
      }
      if phone.perform(.hold(screen.id, on)), on, let leg, phone.state(leg) == .heldByMe { held.formUnion(all) }
    case 2:
      let on = !screen.muted
      note("iOS: mute \(id ?? "-") \(on)")
      if phone.perform(.mute(screen.id, on)) { mutes(on) }
    default:
      guard let other = up.first(where: { $0 !== screen }), screen.group == nil else { return }
      note("iOS: merge")
      held = []
      isMerging = phone.perform(.group(screen.id, with: other.id))
    }
  }

  private func mutes(_ on: Bool) {
    if on { seen.insert("muted") }
    muted = on ? Set(live.compactMap(phone.id)) : nil
  }

  private func mute() {
    guard !live.isEmpty else { return }
    user()
    let on = !phone.isMuted
    note("mute \(on)")
    if (try? calls.setMuted(on)) != nil { mutes(on) }
  }

  private func merge() {
    let up = live
    guard up.count == 2, let a = phone.id(up[0]), let b = phone.id(up[1]), up[0].conference == nil else { return }
    user()
    taps([a, b])
    let took = (try? calls.merge(a, b)) != nil
    note("merge \(a) \(b): \(took)")
    if took {
      isMerging = true
      seen.insert("merged")
      held.subtract([a, b])
    } else {
      seen.insert("merge refused")
    }
  }

  private func transfer() {
    guard let leg = pick(live), let id = phone.id(leg) else { return }
    user()
    seen.insert("transferred")
    if let other = live.first(where: { $0 !== leg }).flatMap(phone.id), roll(2) == 0 {
      let took = (try? calls.transferAttended(id, consultCallId: other)) != nil
      note("transfer \(id) to \(other): \(took)")
    } else {
      let took = (try? calls.transferBlind(id, to: "300")) != nil
      note("transfer \(id): \(took)")
    }
  }

  private func hangUp() {
    user()
    phone.performRequests()
    if let screen = pick(phone.screens), roll(2) == 0 {
      note("iOS: end \(screen.number)")
      if let id = phone.legs.first(where: { $0.number == screen.number }).flatMap(phone.id) { answered.remove(id) }
      return phone.endsInCallKit(screen)
    }
    guard let id = pick(phone.shown.values.filter { $0.state != .ended }.map(\.id).sorted()) else { return }
    note("hang up \(id)")
    answered.remove(id)
    try? calls.hangUp(id)
  }

  private func emergency() {
    seen.insert("emergency")
    note("emergency number")
    // An answer that still waits is dropped for it, on purpose.
    answered.formIntersection(live.compactMap(phone.id))
    phone.opensDiallerForEmergency()
  }

  // MARK: What must be so

  private func check() {
    if phone.legs.contains(where: { $0.conference != nil }) { isMerging = false }
    // Not even when another call is hung up, or the user taps on what is gone.
    if rangOut.contains(where: { $0.leg.did.dropFirst($0.did).contains { $0 != "480" } }) { fault("a call that rang out got an answer") }
    for leg in phone.legs {
      if leg.encryption != .srtp, MediaSecurity.CheckedState(leg.state) != nil {
        if !phone.refusesEnds { fault("a call goes on with plain media") }
        continue
      }
      guard let id = phone.id(leg), let state = phone.shown[id]?.state else {
        if leg.hearsUs { fault("a call nobody was told of hears us") }
        continue
      }
      if leg.hearsUs {
        if held.contains(id) { fault("heard after a tap on Hold") }
        if state == .heldByMe || state == .ended { fault("heard while the app shows \(state)") }
      }
    }
    let asked = phone.requests.compactMap { if case .hold(let id, false) = $0 { return id } else { return nil } }
    // One with plain media is being ended.
    for leg in phone.legs where phone.state(leg) == .connected && leg.encryption == .srtp {
      guard let s = phone.screen(leg), phone.waitsForTap(s), s.held, s.active else { continue }
      // Merged, it has its sound with the other one's.
      let hasSound = leg.conference != nil && phone.screens.contains { $0.active && (!$0.held || asked.contains($0.id)) }
      // The user's merge still waits for a far end, and iOS hears of it all with that,
      // or for iOS, which has been asked.
      let isGrouping = s.isTapped && phone.requests.contains {
        if case .group(let one, let other?) = $0 { return one == s.id || other == s.id } else { return false }
      }
      if !hasSound, !asked.contains(s.id), !isMerging, !isGrouping { fault("live in the app and on hold on iOS's screen, for a moment") }
    }
    if phone.isBeeping, !phone.legs.contains(where: { $0.isRinging && phone.state($0) != .ended }) {
      fault("a beep for a call that nobody can see")
    }
    if let muted, !phone.isMuted {
      if muted.contains(where: { (phone.shown[$0]?.state ?? .ended) != .ended }) { fault("unmuted by itself") }
      self.muted = nil
    }
    for (id, n) in phone.ends where n != 1 { fault("\(n) ends for a call"); note(id) }
  }

  /// Nothing is on its way any more: the two screens agree.
  private func quiet() {
    if phone.opensLater { phone.opensLate() }
    phone.isAudioInterrupted = false
    phone.settle()
    if phone.refusesEnds {
      phone.refusesEnds = false
      phone.clock.advance(MediaSecurity.retryAfter)
      phone.settle()
    }
    phone.clock.advance(1)
    phone.settle()
    if phone.liblinphoneHasSession != phone.isAudioActive { fault("liblinphone has the audio session's state wrong") }
    if phone.story.contains("early") { seen.insert("early") }
    isMerging = false
    check()
    for leg in phone.legs where phone.state(leg) == .connected {
      if leg.soundStopped { fault("connected, and no sound") }
      if leg.microphoneOff { fault("connected, and not heard") }
    }
    let app = phone.shown.values.filter { $0.state != .ended }
    // Held by iOS while it still rings out, for a mobile call: only iOS shows that,
    // and the call goes on hold here once it is up.
    for call in app where call.state == .dialling || call.state == .ringing {
      guard let leg = phone.leg(call.id) else { continue }
      if call.state == .ringing, phone.screen(leg) == nil { fault("a call ringing out that iOS doesn't show") }
      if let screen = phone.screen(leg), screen.held != leg.microphoneOff {
        fault("ringing out, and the microphone isn't as iOS's hold says")
      }
    }
    for call in app where ![.incoming, .dialling, .ringing].contains(call.state) {
      guard let screen = phone.screens.first(where: { $0.number == call.number }) else {
        fault("a call that iOS doesn't show")
        continue
      }
      // Merged meanwhile: it has its sound with the other one's.
      let isLeft = (phone.waitsForTap(screen) || screen.wasLeft) && phone.leg(call.id)?.conference != nil && phone.screens.contains { !$0.held && $0.active }
      if screen.held != (call.state == .heldByMe), !isLeft {
        fault(call.state == .heldByMe ? "on hold here, live on iOS's screen" : "live here, on hold on iOS's screen")
      }
      if screen.muted != phone.isMuted { fault("iOS's screen says muted \(screen.muted), and it is \(phone.isMuted)") }
      // One that was dropped meanwhile is undone there with the next Resume.
      let isDropped = (phone.waitsForTap(screen) || screen.wasLeft) && !screen.isResumed
      if screen.group != nil, !isDropped, app.count == 2, phone.leg(call.id)?.conference == nil {
        fault("merged on iOS's screen only")
      }
    }
    for leg in phone.legs {
      guard let c = leg.conference, let other = phone.legs.first(where: { $0 !== leg && $0.conference === c }),
        let a = phone.screen(leg), let b = phone.screen(other)
      else { continue }
      if a.group == nil || a.group != b.group { fault("merged in the app only") }
    }
    for screen in phone.screens where screen.active && !app.contains(where: { $0.number == screen.number }) {
      if phone.legs.contains(where: { $0.number == screen.number }) || screen.outgoing { fault("a call only iOS shows") }
    }
    if phone.legs.filter(\.hearsUs).count > 1, !phone.legs.contains(where: { $0.conference != nil }) {
      fault("two calls hear us at once")
    }
    note("quiet")
  }

  private func end() {
    quiet()
    if isLost { return }
    for leg in phone.legs where !leg.isOver { phone.over(leg) }
    phone.turn()
    phone.performRequests()
    phone.clock.advance(60)
    phone.turn()
    phone.performRequests()
    if calls.hasLiveCall || calls.hasLegs { fault("the engine still has a call") }
    if !phone.screens.isEmpty { fault("a call left on iOS's screen") }
    if phone.isMuted { fault("the next call would start muted") }
    if phone.clock.pending > 0 { fault("a timer is left") }
    for call in phone.shown.values where call.state != .ended { fault("the app still shows a call: \(call.state)") }
  }
}
