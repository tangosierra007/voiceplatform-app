import XCTest

@testable import VpCore

/// Every order of two commands, and of three, on two calls: from the app, from
/// iOS's screen and from the far ends, each given while the ones before it may
/// still wait. `CallsTogetherModelTests` goes a long way at random; this goes a
/// short way everywhere. Once all is quiet:
/// - at most one call, or one merge, hears us, and one shown as connected does;
/// - no call is on hold that nobody put there, and none is live after a Hold;
/// - the app, iOS's screen and liblinphone have the same calls, held and muted alike;
/// - nothing is said to have failed that has worked;
/// - every call can be ended, and then nothing is left.
@MainActor final class CallsTogetherOrdersTests: XCTestCase {
  /// 52,000 of them, and all of them each time.
  func testEveryOrderOfTwo() {
    if story() { return }
    let all = Order.Command.all
    var found = Found()
    for start in Order.Start.allCases {
      for a in all {
        for b in all {
          for gap in Order.Gap.allCases {
            for last in Order.Last.allCases { found.add(Order(start, [a, b], [gap], last)) }
          }
        }
      }
    }
    XCTAssertGreaterThan(found.tried, 50_000)
    found.tell()
  }

  /// Of the 4.8 million, one in 997; `ORDERS=31` for one in 31.
  func testOrdersOfThree() {
    if story() { return }
    let step = ProcessInfo.processInfo.environment["ORDERS"].flatMap(Int.init) ?? 997
    let all = Order.Command.all
    var found = Found()
    var n = 0
    for start in Order.Start.allCases {
      for a in all {
        for b in all {
          for c in all {
            for first in Order.Gap.allCases {
              for second in Order.Gap.allCases {
                for last in Order.Last.allCases {
                  n += 1
                  if n % step == 0 { found.add(Order(start, [a, b, c], [first, second], last)) }
                }
              }
            }
          }
        }
      }
    }
    found.tell()
  }

  /// `ORDER='two merge1 refusals merge1 yes'` tells the story of that one, or of
  /// several with commas between, and does nothing else.
  private func story() -> Bool {
    guard let names = ProcessInfo.processInfo.environment["ORDER"] else { return false }
    for name in names.split(separator: ",").map(String.init) {
      guard let order = Order(name) else {
        XCTFail("no such order: \(name)")
        continue
      }
      print("T ###", name)
      order.isTracing = true
      XCTAssertEqual(order.run(), [], name)
    }
    return true
  }

  private struct Found {
    var tried = 0
    var faults: [String: (count: Int, first: String)] = [:]
    @MainActor mutating func add(_ order: Order) {
      tried += 1
      for fault in order.run() {
        let known = faults[fault] ?? (0, order.name)
        faults[fault] = (known.count + 1, Self.trouble(order.name) < Self.trouble(known.first) ? order.name : known.first)
      }
    }
    /// The one with the least going wrong is the easiest to read.
    private static func trouble(_ name: String) -> Int {
      name.split(separator: " ").filter { ["refusals", "no", "late"].contains($0) || $0.hasPrefix("far") }.count
    }
    func tell() {
      XCTAssertTrue(
        faults.isEmpty,
        "\n" + faults.map { "\($0.value.count)x \($0.key)   ORDER='\($0.value.first)'" }.sorted().joined(separator: "\n"))
    }
  }
}

@MainActor private final class Order {
  enum Start: String, CaseIterable {
    /// The first on hold and the second live, all settled.
    case two
    /// The second just answered with Hold & Accept: the first's hold is on its way.
    case holding
    /// The first live, and the second rings.
    case rings
    /// The first on hold, and the second rings out.
    case dials
    case merged
    case mergedHeld
  }

  enum Kind: String, CaseIterable {
    case hold, resume, swap, merge, hangUp, blind, attended
    case iosHold, iosResume, iosMerge, iosEnd
    case farHold, farEnd
    // Once, whichever the call.
    case answer, decline, iosAnswer, mute, iosMute
  }

  struct Command: Equatable {
    let kind: Kind
    /// 0 for the first call, 1 for the second.
    let on: Int
    var name: String { "\(kind.rawValue)\(on + 1)" }
    static let all: [Command] = Kind.allCases.flatMap { kind -> [Command] in
      switch kind {
      case .answer, .decline, .iosAnswer: return [Command(kind: kind, on: 1)]
      case .mute, .iosMute: return [Command(kind: kind, on: 0)]
      default: return [Command(kind: kind, on: 0), Command(kind: kind, on: 1)]
      }
    }
  }

  /// What comes back before the next command.
  enum Gap: String, CaseIterable {
    case nothing, replies, refusals
  }

  /// And after the last.
  enum Last: String, CaseIterable {
    case yes, no, late
  }

  let name: String
  private let start: Start, commands: [Command], gaps: [Gap], last: Last
  private let phone = CallsTogether()
  private var calls: EngineCalls { phone.calls }
  private var legs: [CallsTogether.Leg] = []
  var isTracing = false
  /// The user's last word made it live, and nothing since should hold it.
  private var isWantedLive = [false, false]
  /// The user's last word on it was Hold.
  private var isWantedHeld = [false, false]
  private var isMuted = false

  init(_ start: Start, _ commands: [Command], _ gaps: [Gap], _ last: Last) {
    (self.start, self.commands, self.gaps, self.last) = (start, commands, gaps, last)
    var words = [start.rawValue]
    for (i, c) in commands.enumerated() {
      words.append(c.name)
      if i < gaps.count { words.append(gaps[i].rawValue) }
    }
    name = (words + [last.rawValue]).joined(separator: " ")
  }

  convenience init?(_ name: String) {
    let words = name.split(separator: " ").map(String.init)
    guard words.count >= 3, let start = Start(rawValue: words[0]), let last = Last(rawValue: words.last!) else { return nil }
    var commands: [Command] = [], gaps: [Gap] = []
    for word in words.dropFirst().dropLast() {
      if let gap = Gap(rawValue: word) { gaps.append(gap) } else if let c = Command.all.first(where: { $0.name == word }) {
        commands.append(c)
      } else { return nil }
    }
    self.init(start, commands, gaps, last)
  }

  private func note(_ what: @autoclosure () -> String) {
    guard isTracing else { return }
    let all = legs.map { leg -> String in
      let screen = phone.screen(leg).map { "iOS\($0.active ? "" : " ringing")\($0.held ? " held" : "")\($0.group == nil ? "" : " merged")" }
      return "\(leg.number) \(leg.state) \(leg.merged)\(leg.microphoneOff ? " mic off" : ""), app "
        + "\(phone.state(leg).map { "\($0)" } ?? "-"), \(screen ?? "no iOS")"
    }
    print("T", what(), "  ", all.joined(separator: " | "), phone.requests.map(asked), phone.failures)
  }

  private func asked(_ request: CallKitRequest) -> String {
    let number = { (id: UUID?) in self.phone.screens.first { $0.id == id }?.number ?? "nobody" }
    switch request {
    case .start: return "start"
    case .answer(let id): return "answer \(number(id))"
    case .hold(let id, let on): return "hold \(number(id)) \(on)"
    case .mute(let id, let on): return "mute \(number(id)) \(on)"
    case .group(let id, let other): return "group \(number(id)) with \(number(other))"
    }
  }

  private func fault(_ what: String) {
    note("FAULT \(what)")
    phone.fault(what)
  }

  func run() -> [String] {
    begin()
    phone.onFailure = { [unowned self] id, command in
      // Said, so the user knows how it stands. A refused hold leaves that call live,
      // and then the other one goes on hold.
      self.isWantedLive = [false, false]
      for i in 0...1 where id == self.phone.id(self.legs[i]) && command == .hold { self.isWantedHeld[i] = false }
    }
    note(start.rawValue)
    for (i, command) in commands.enumerated() {
      give(command)
      note(command.name)
      phone.turn()
      check()
      if i < gaps.count { between(gaps[i]) }
    }
    settle()
    quiet()
    if phone.faults.isEmpty { end() }
    return phone.faults
  }

  // MARK: The start

  private func begin() {
    let a = phone.up("201")
    legs = [a, a]
    quieten()
    let b: CallsTogether.Leg
    if start == .dials {
      _ = try? calls.place(number: "202", callerId: nil)
      phone.performRequests()
      phone.turn()
      b = phone.legs.last!
      phone.answers(b)
      phone.answers(a)
      phone.performRequests()
    } else {
      b = phone.invited("202")
      if start != .rings { phone.perform(.answer(phone.screen(b)!.id)) }
    }
    legs = [a, b]
    isWantedLive = start == .rings ? [true, false] : [false, true]
    if [.rings, .dials, .holding].contains(start) { return }
    quieten()
    if start == .two { return }
    try? calls.merge(phone.id(a)!, phone.id(b)!)
    quieten()
    isWantedLive = [true, true]
    if start == .merged { return }
    try? calls.hold(phone.id(a)!)
    quieten()
    (isWantedLive, isWantedHeld) = ([false, false], [true, true])
  }

  // MARK: The commands

  private func together() -> Bool { legs[0].conference != nil && legs[0].conference === legs[1].conference }

  private func held(_ i: Int) {
    // Merged calls are held together, and a merge that waited is off.
    for n in 0...1 where n == i || together() { (isWantedLive[n], isWantedHeld[n]) = (false, true) }
    mergeWaits = false
  }

  private var hasResumed = false
  private func live(_ i: Int) {
    hasResumed = true
    for n in 0...1 {
      // One whose far end won't come back for the merge has been said, and has a
      // Resume of its own.
      isWantedLive[n] = n == i || together() && legs[n].state != .paused
      if n == i || together() { isWantedHeld[n] = false }
    }
  }

  /// It counts from when it is made: until then each call is as it was.
  private var mergeWaits = false
  private var failuresBefore = 0
  private func merged() {
    failuresBefore = phone.failures.count
    mergeWaits = true
    seeMerge()
  }
  private func seeMerge() {
    guard mergeWaits, together() else { return }
    mergeWaits = false
    (isWantedLive, isWantedHeld) = ([true, true], [false, false])
  }

  private func give(_ command: Command) {
    let i = command.on
    let (leg, other) = (legs[i], legs[1 - i])
    guard let id = phone.id(leg), let otherId = phone.id(other) else { return }
    // iOS does what we asked for in a few milliseconds, so before the next tap. The
    // far end can come first.
    if command.kind != .farHold && command.kind != .farEnd { phone.performRequests() }
    let screen = phone.screen(leg)
    let took = { (body: () throws -> Void) -> Bool in (try? body()) != nil }
    switch command.kind {
    case .hold: if took({ try calls.hold(id) }) { held(i) }
    case .resume: if took({ try calls.resume(id) }) { live(i) }
    case .swap:
      // As the app's bar for the other call does it.
      if phone.state(other) == .connected {
        guard took({ try calls.hold(otherId) }) else { return }
        held(1 - i)
      }
      if phone.state(leg) == .heldByMe, took({ try calls.resume(id) }) { live(i) }
    case .merge: if took({ try calls.merge(id, otherId) }) { merged() }
    case .hangUp: _ = took { try calls.hangUp(id) }
    case .blind: _ = took { try calls.transferBlind(id, to: "300") }
    case .attended: _ = took { try calls.transferAttended(id, consultCallId: otherId) }
    case .answer: if took({ try calls.answer(id) }) { live(i) }
    case .decline: _ = took { try calls.decline(id) }
    // The app has no such button without a call.
    case .mute: if calls.hasLiveCall, took({ try calls.setMuted(!phone.isMuted) }) { isMuted = phone.isMuted }
    case .iosHold:
      guard let screen, screen.active, !screen.held else { return }
      if phone.perform(.hold(screen.id, true)) { held(i) }
    case .iosResume:
      guard let screen, screen.active, screen.held else { return }
      // iOS holds the other one first, whatever comes of this.
      hasResumed = true
      if !together() { isWantedLive[1 - i] = false }
      if phone.perform(.hold(screen.id, false)) { live(i) }
    case .iosMerge:
      guard let screen, let second = phone.screen(other), screen.active, second.active, screen.group == nil else { return }
      if phone.perform(.group(screen.id, with: second.id)) { merged() }
    case .iosEnd: if let screen { phone.endsInCallKit(screen) }
    case .iosAnswer:
      guard let screen, !screen.active else { return }
      isWantedLive[1 - i] = false
      if phone.perform(.answer(screen.id)) { live(i) }
    case .iosMute:
      guard let screen, screen.active else { return }
      if phone.perform(.mute(screen.id, !screen.muted)) { isMuted = screen.muted }
    case .farHold: if !leg.isOver { phone.theyHold(leg, !leg.heldByThem) }
    case .farEnd: if !leg.isOver { phone.over(leg) }
    }
  }

  // MARK: The replies

  private func waits(_ leg: CallsTogether.Leg) -> Bool {
    !leg.isOver && !leg.isRinging && (leg.referring || EngineHoldPlan.isBusy(leg.state))
  }

  /// One reply to each call that waits for one.
  private func replies(_ yes: Bool) {
    for leg in legs where waits(leg) {
      phone.answers(leg, yes)
      seeMerge()
    }
  }

  private func between(_ gap: Gap) {
    switch gap {
    case .nothing: return
    case .replies: replies(true)
    case .refusals: replies(false)
    }
    note(gap.rawValue)
    check()
  }

  /// `phone.settle()`, only for as long as it takes.
  private func quieten() {
    for _ in 0..<50 {
      replies(true)
      phone.performRequests()
      phone.turn()
      seeMerge()
      if phone.requests.isEmpty, !legs.contains(where: waits) { return }
    }
    fault("never quiet")
  }

  private func settle() {
    if last == .no { replies(false) }
    if last == .late {
      phone.performRequests()
      phone.clock.advance(EngineCalls.answerWait + 1)
    }
    note(last.rawValue)
    quieten()
    phone.clock.advance(1)
    quieten()
    note("quiet")
  }

  // MARK: What must be so

  private var up: [CallsTogether.Leg] { legs.filter { !$0.isOver } }

  /// At any time.
  private func check() {
    seeMerge()
    for (i, leg) in legs.enumerated() where leg.hearsUs {
      if isWantedHeld[i] { fault("heard after a Hold") }
      if phone.state(leg) == .heldByMe { fault("heard while the app shows it on hold") }
    }
  }

  private func quiet() {
    check()
    let heard = up.filter(\.hearsUs)
    if heard.count > 1, !together() { fault("two calls hear us at once") }
    for (i, leg) in legs.enumerated() {
      let state = phone.state(leg)
      if leg.isOver {
        if state != .ended { fault("over, and the app shows \(state.map { "\($0)" } ?? "nothing")") }
        if phone.screen(leg) != nil { fault("over, and still on iOS's screen") }
        continue
      }
      if state == .ended { fault("the app shows it over, and it is up") }
      guard let screen = phone.screen(leg) else {
        fault("a call that iOS doesn't show")
        continue
      }
      if leg.isRinging { continue }
      if state == .dialling || state == .ringing { continue }
      if state == .transferring { fault("transferring for good") }
      let isHeld = state == .heldByMe
      if state == .connected, !leg.hearsUs, !phone.isMuted { fault("connected, and not heard") }
      if isHeld, isWantedLive[i] { fault("on hold, and nobody put it there") }
      if !isHeld, isWantedHeld[i] { fault("live after a Hold") }
      if screen.held != isHeld { fault(isHeld ? "on hold here, live on iOS's screen" : "live here, on hold on iOS's screen") }
      if screen.muted != phone.isMuted { fault("iOS's screen says muted \(screen.muted), and it is \(phone.isMuted)") }
      if (screen.group != nil) != (leg.conference != nil) {
        fault(screen.group == nil ? "merged, and two calls on iOS's screen" : "merged on iOS's screen only")
      }
    }
    // Unless one was to come back and couldn't, which is said: for the merge or the
    // transfer if it is in one.
    if up.count == 2, legs.allSatisfy({ phone.state($0) == .heldByMe }), isWantedHeld == [false, false],
      !hasResumed || phone.failures.isEmpty, !phone.failures.contains(where: { $0.hasSuffix(" resume") })
    {
      fault("both on hold, and nobody asked for that")
    }
    if !up.isEmpty, phone.isMuted != isMuted { fault("muted \(phone.isMuted), and the user wanted \(isMuted)") }
    if together(), phone.failures.dropFirst(failuresBefore).contains(where: { $0.hasSuffix(" merge") }) { fault("merged, and said to have failed") }
  }

  private func end() {
    for (i, leg) in legs.enumerated() where !leg.isOver {
      if i == 0, let id = phone.id(leg) {
        if (try? calls.hangUp(id)) == nil { fault("can't be hung up") }
      } else if let screen = phone.screen(leg) {
        phone.endsInCallKit(screen)
      }
      quieten()
      if !leg.isOver { fault("can't be ended") }
    }
    phone.clock.advance(60)
    quieten()
    if calls.hasLiveCall || calls.hasLegs { fault("the engine still has a call") }
    if !phone.screens.isEmpty { fault("a call left on iOS's screen") }
    if phone.isMuted { fault("the next call would start muted") }
    if phone.clock.pending > 0 { fault("a timer is left") }
    for call in phone.shown.values where call.state != .ended { fault("the app still shows a call: \(call.state)") }
  }
}
