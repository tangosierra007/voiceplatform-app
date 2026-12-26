import XCTest

@testable import VpCore

/// liblinphone's sound unit, as msiounit.mm (5.5.49) has it: au_audio_session_activated
/// and check_audio_unit_is_up. With the worst that may be true: a unit made in a
/// session that iOS has closed since never makes a sound again (`oldUnitsAreDead`).
@MainActor private final class SoundUnit: EngineEarlyCloseHost {
  enum State { case none, made, started, failed }
  let clock = EngineTestClock()
  private(set) lazy var early = EngineEarlyClose(host: self, scheduler: clock, clock: { [clock] in clock.now })
  var oldUnitsAreDead = true

  private(set) var state = State.none { willSet { count() } }
  /// What liblinphone thinks of the session.
  private(set) var thinksOpen = false
  private var isZombie = false
  private(set) var made = 0
  private var isDead = false { willSet { count() } }
  private(set) var isAudioActive = false { willSet { count() } }
  var isAudioInterrupted = false { willSet { count() } }
  /// Which call has the sound; nil on hold.
  var call: String? = "a"
  var hasLiveCall = true
  private(set) var log: [String] = []

  private var counted = Date.distantPast
  private var seconds: TimeInterval = 0
  private func count() {
    if hasSound, counted != .distantPast { seconds += clock.now.timeIntervalSince(counted) }
    counted = clock.now
  }
  var hasSound: Bool { state == .started && !isDead && isAudioActive && !isAudioInterrupted }
  var packetsSent: (call: String, count: UInt64)? {
    count()
    // The first call has sent a lot already.
    return call.map { ($0, UInt64(seconds * 50) + ($0 == "a" ? 500 : 0)) }
  }
  func log(_ message: String, level: String) { log.append(message) }

  private func make() {
    (state, isZombie, isDead) = (.made, false, false)
    made += 1
  }
  private func start() {
    guard state == .made else { return }
    state = isAudioActive && !isAudioInterrupted ? .started : .failed
  }
  /// A call's stream starts.
  func streamStarts(_ name: String) {
    call = name
    if state == .none { make() }
    if thinksOpen { start() }
  }
  func tellLiblinphone(audioActive: Bool) {
    var again = false
    if thinksOpen, audioActive, state != .none {
      make()
    } else if !thinksOpen, !audioActive {
      return
    } else if isZombie {
      (state, isZombie, again) = (.none, false, true)
    }
    thinksOpen = audioActive
    if audioActive {
      if again { make() }
      start()
    } else {
      if state == .started { state = .made }
      if state != .none { isZombie = true }
    }
  }

  func breaks() { isDead = true }

  func iOSCloses() {
    guard isAudioActive else { return }
    (isAudioActive, isAudioInterrupted) = (false, false)
    if state != .none, oldUnitsAreDead { isDead = true }
    tellLiblinphone(audioActive: false)
    early.closed()
  }
  func iOSOpens() {
    guard !isAudioActive else { return }
    (isAudioActive, isAudioInterrupted) = (true, false)
    tellLiblinphone(audioActive: true)
    early.opened()
  }

  /// One call is up. Its stream goes, unit and all, when it is put on hold.
  func holdAndAccept() {
    streamStarts("a")
    iOSOpens()
    clock.advance(5)
    accept("b")
  }
  func accept(_ name: String) {
    state = .none
    call = nil
    early.say()
    streamStarts(name)
  }
  /// The far end's re-INVITE: a new stream, which counts its packets from nothing.
  func countsAnew() {
    count()
    seconds = 0
  }
}

/// A second call answered on iOS's screen: liblinphone hears early that iOS closes
/// the audio session (IOS-70).
@MainActor final class EngineEarlyCloseTests: XCTestCase {
  // MARK: The unit

  func testAQuickChangeMakesTheUnitOnce() {
    let u = SoundUnit()
    u.oldUnitsAreDead = false
    u.holdAndAccept()
    let made = u.made
    u.clock.advance(0.08)
    u.iOSCloses()
    u.clock.advance(0.08)
    u.iOSOpens()
    XCTAssertTrue(u.hasSound)
    u.clock.advance(10)
    XCTAssertEqual(u.made, made, "nothing made again")
    XCTAssertEqual(u.log.count, 1)
    XCTAssertEqual(u.clock.pending, 0)
  }

  /// Whatever iOS does and whenever, with the worst that may be true of the unit.
  func testThereIsSoundInTheEndWhateverIOSDoes() {
    let never = -1.0
    for closes in [never, 0.01, 0.08, 0.29, 0.31, 0.9, 1.5, 8] {
      for opens in [0.0, 0.08, 0.5, 0.95, 3, 60] {
        for onHold in [false, true] {
          for interrupted in [never, 0.0, 0.2, 2] {
            let what = "closes \(closes), opens \(opens), on hold \(onHold), interrupted \(interrupted)"
            let u = SoundUnit()
            u.holdAndAccept()
            if interrupted >= 0 { u.isAudioInterrupted = true }
            if closes >= 0 {
              u.clock.advance(closes)
              u.iOSCloses()
              XCTAssertFalse(u.thinksOpen, what)
              u.clock.advance(opens)
              u.iOSOpens()
            }
            if interrupted >= 0 {
              u.clock.advance(interrupted)
              u.isAudioInterrupted = false
            }
            if onHold {
              // A hold, or the far end's offer, just when the sound is looked for.
              u.clock.advance(0.3)
              u.call = nil
              u.clock.advance(4)
              u.call = "b"
            }
            u.clock.advance(3)
            XCTAssertTrue(u.thinksOpen, what)
            XCTAssertTrue(u.hasSound, what)
            XCTAssertEqual(u.clock.pending, 0, what)
          }
        }
      }
    }
  }

  func testIOSNeverClosesTheSession() {
    let u = SoundUnit()
    u.holdAndAccept()
    u.clock.advance(EngineEarlyClose.closeWait - 0.01)
    XCTAssertFalse(u.hasSound)
    u.clock.advance(0.01)
    XCTAssertTrue(u.hasSound)
    u.clock.advance(5)
    XCTAssertEqual(u.log.count, 2, "\(u.log)")
  }

  /// A mobile call has had the session meanwhile, for example.
  func testOpenedLateTheUnitIsReplacedAtOnce() {
    for (wait, replaced) in [(EngineEarlyClose.quickly - 0.01, false), (EngineEarlyClose.quickly, true)] {
      let u = SoundUnit()
      u.holdAndAccept()
      let made = u.made
      u.iOSCloses()
      u.clock.advance(wait)
      u.iOSOpens()
      XCTAssertEqual(u.made, made + (replaced ? 1 : 0), "\(wait)")
      XCTAssertEqual(u.hasSound, replaced, "\(wait)")
    }
  }

  func testASilentUnitIsReplacedOnce() {
    let u = SoundUnit()
    u.holdAndAccept()
    u.iOSCloses()
    u.iOSOpens()
    let made = u.made
    u.clock.advance(EngineEarlyClose.soundWait - 0.01)
    XCTAssertEqual(u.made, made)
    XCTAssertFalse(u.hasSound)
    u.clock.advance(0.01)
    XCTAssertTrue(u.hasSound)
    u.clock.advance(30)
    XCTAssertEqual(u.made, made + 1)
  }

  /// The first call is taken back so soon that its own packets could pass for sound.
  func testAnotherCallsPacketsProveNothing() {
    let u = SoundUnit()
    u.holdAndAccept()
    u.iOSCloses()
    u.iOSOpens()
    u.clock.advance(0.1)
    u.call = "a"
    u.clock.advance(EngineEarlyClose.soundWait * 2)
    XCTAssertTrue(u.hasSound)
  }

  /// Started in an interruption, the unit fails, and nobody would start it again.
  func testTheWordIsNotTakenBackDuringAnInterruption() {
    let u = SoundUnit()
    u.holdAndAccept()
    u.isAudioInterrupted = true
    u.clock.advance(3)
    XCTAssertFalse(u.thinksOpen)
    u.isAudioInterrupted = false
    u.clock.advance(EngineEarlyClose.closeWait)
    XCTAssertTrue(u.hasSound)
  }

  func testNoNewUnitIsMadeDuringAnInterruption() {
    let u = SoundUnit()
    u.holdAndAccept()
    u.iOSCloses()
    u.iOSOpens()
    let made = u.made
    u.isAudioInterrupted = true
    u.clock.advance(3)
    XCTAssertEqual(u.made, made)
    u.isAudioInterrupted = false
    u.clock.advance(EngineEarlyClose.soundWait * 2)
    XCTAssertTrue(u.hasSound)
  }

  /// A re-INVITE in the moment the sound is looked for. The new stream's count is
  /// lower than the one before, and it is no sound yet.
  func testANewStreamCountsFromNothing() {
    let u = SoundUnit()
    u.oldUnitsAreDead = false
    u.accept("a")
    u.streamStarts("a")
    u.iOSOpens()
    u.clock.advance(5)
    u.accept("a")
    u.iOSCloses()
    u.iOSOpens()
    u.clock.advance(EngineEarlyClose.soundWait - 0.01)
    u.countsAnew()
    let made = u.made
    u.clock.advance(5)
    XCTAssertTrue(u.hasSound)
    XCTAssertEqual(u.made, made, "it has sound, so it is left alone")
    XCTAssertEqual(u.clock.pending, 0)
  }

  /// iOS kept the session, and the unit made while liblinphone thought it closed
  /// makes no sound: nobody waits 3 to 6 seconds for that.
  func testASilentUnitIsReplacedWhenIOSKeptTheSession() {
    let u = SoundUnit()
    u.holdAndAccept()
    u.clock.advance(EngineEarlyClose.closeWait)
    let made = u.made
    u.breaks()
    u.clock.advance(EngineEarlyClose.soundWait)
    XCTAssertEqual(u.made, made + 1)
    XCTAssertTrue(u.hasSound)
  }

  /// A mobile call straight after the change. This time liblinphone hears of the
  /// close from iOS and makes the unit again by itself; once more would be a hole
  /// in the sound.
  func testAnOrdinaryCloseAfterwardsIsLeftToLiblinphone() {
    for (keeps, at) in [(false, 0.1), (false, 0.5), (true, 0.1), (true, 0.5), (true, 5)] {
      let u = SoundUnit()
      u.oldUnitsAreDead = false
      u.holdAndAccept()
      if keeps {
        u.clock.advance(EngineEarlyClose.closeWait)
      } else {
        u.iOSCloses()
        u.iOSOpens()
      }
      u.clock.advance(at)
      u.iOSCloses()
      u.clock.advance(60)
      let made = u.made
      u.iOSOpens()
      u.clock.advance(5)
      XCTAssertTrue(u.hasSound)
      XCTAssertEqual(u.made, made + 1, "keeps \(keeps), at \(at)")
    }
  }

  /// "Hold & Accept" once more, at any moment of the first change: the second one is
  /// as fast, and there is sound in the end.
  func testTwoChangesInARow() {
    let never = -1.0
    for first in [never, 0.05, 0.4] {
      for gap in [0.0, 0.05, 0.2, 0.29, 0.31, 0.7, 5] {
        for second in [never, 0.05, 0.4, 3] {
          for opens in [0.0, 0.1, 3] {
            let what = "closes \(first), gap \(gap), closes \(second), opens \(opens)"
            let u = SoundUnit()
            u.holdAndAccept()
            if first >= 0 {
              u.clock.advance(first)
              u.iOSCloses()
              u.iOSOpens()
            }
            u.clock.advance(gap)
            u.accept("c")
            XCTAssertFalse(u.thinksOpen, what)
            if second >= 0 {
              u.clock.advance(second)
              u.iOSCloses()
              u.clock.advance(opens)
              u.iOSOpens()
            }
            u.clock.advance(5)
            XCTAssertTrue(u.thinksOpen, what)
            XCTAssertTrue(u.hasSound, what)
            XCTAssertEqual(u.clock.pending, 0, what)
          }
        }
      }
    }
  }

  /// iOS doesn't promise to say that it is over.
  func testAnInterruptionWithNoEndDoesNotKeepTheWordForGood() {
    let u = SoundUnit()
    u.holdAndAccept()
    u.isAudioInterrupted = true
    u.clock.advance(EngineEarlyClose.interruptionWait + 1)
    XCTAssertTrue(u.thinksOpen)
  }

  /// Should iOS keep the session after the last call.
  func testNobodyLooksForSoundWithNoCall() {
    let u = SoundUnit()
    u.holdAndAccept()
    u.iOSCloses()
    u.iOSOpens()
    (u.call, u.hasLiveCall) = (nil, false)
    u.clock.advance(1)
    XCTAssertEqual(u.clock.pending, 0)
  }

  /// The word is taken back all the same: the next call may come in this session.
  func testTheLastCallEndsAndIOSKeepsTheSession() {
    let u = SoundUnit()
    u.holdAndAccept()
    (u.call, u.hasLiveCall) = (nil, false)
    u.early.callsEnded()
    u.clock.advance(EngineEarlyClose.closeWait)
    XCTAssertTrue(u.thinksOpen)
    u.hasLiveCall = true
    u.streamStarts("c")
    u.clock.advance(5)
    XCTAssertTrue(u.hasSound)
    XCTAssertEqual(u.clock.pending, 0)
  }

  func testWithNoSessionNothingIsSaid() {
    let u = SoundUnit()
    u.early.say()
    XCTAssertEqual(u.log, [])
    XCTAssertEqual(u.clock.pending, 0)
  }

  /// The next Core's first call is one like any other.
  func testANewCoreForgets() {
    let u = SoundUnit()
    u.holdAndAccept()
    u.early.forget()
    XCTAssertEqual(u.clock.pending, 0)
    let said = u.log.count
    u.early.opened()
    XCTAssertEqual(u.log.count, said)
    XCTAssertEqual(u.clock.pending, 0)
  }

  // MARK: The calls

  private var phone: CallsTogether!

  /// One call is up and a second one rings.
  private func twoCalls() -> (CallsTogether.Leg, CallsTogether.Leg) {
    phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    return (a, phone.invited("202"))
  }

  @discardableResult
  private func holdAndAccept(_ leg: CallsTogether.Leg) -> [String] {
    let before = phone.story.count
    phone.perform(.answer(phone.screen(leg)!.id))
    return Array(phone.story.dropFirst(before))
  }

  private func quiet() {
    phone.clock.advance(2)
    phone.settle()
    XCTAssertEqual(phone.liblinphoneHasSession, phone.isAudioActive)
    XCTAssertEqual(phone.faults, [])
  }

  func testTheOrder() {
    let (a, b) = twoCalls()
    XCTAssertEqual(
      holdAndAccept(b),
      ["early", "liblinphone told closed", "prepared", "accepted, session closed", "fulfilled", "iOS closes", "iOS opens"])
    quiet()
    XCTAssertEqual(phone.story.last, "iOS opens", "nothing had to be put right")
    XCTAssertEqual(phone.state(a), .heldByMe)
    XCTAssertTrue(b.hearsUs)
  }

  /// The tap counts, not when the first call came up or last changed.
  func testAfterALongFirstCallToo() {
    let (a, b) = twoCalls()
    phone.clock.advance(1800)
    XCTAssertEqual(holdAndAccept(b).first, "early")
    quiet()
    XCTAssertEqual(phone.state(a), .heldByMe)
    XCTAssertTrue(b.hearsUs)
  }

  func testTheHeldCallComesBack() {
    let (a, b) = twoCalls()
    holdAndAccept(b)
    phone.settle()
    phone.perform(.hold(phone.screen(b)!.id, true))
    phone.perform(.hold(phone.screen(a)!.id, false))
    quiet()
    XCTAssertTrue(a.hearsUs)
    XCTAssertFalse(b.hearsUs)
    XCTAssertTrue(phone.liblinphoneHasSession)
  }

  func testAFirstCallIsAsBefore() {
    phone = CallsTogether()
    XCTAssertEqual(
      holdAndAccept(phone.invited("201")), ["prepared", "accepted, session closed", "fulfilled", "iOS opens"])
  }

  /// CallKit hears of it only once the call is up, so iOS may never close the session.
  func testAnAnswerInOurAppIsAsBefore() throws {
    let (_, b) = twoCalls()
    try phone.calls.answer(try XCTUnwrap(phone.id(b)))
    XCTAssertFalse(phone.story.contains("early"))
    quiet()
    XCTAssertTrue(b.hearsUs)
  }

  /// Also straight after Hold there.
  func testHoldAndThenAnswerInOurAppIsAsBefore() throws {
    let (a, b) = twoCalls()
    try a.pause()
    phone.turn()
    try phone.calls.answer(try XCTUnwrap(phone.id(b)))
    XCTAssertTrue(phone.isAudioActive)
    XCTAssertTrue(b.did.contains("accept"))
    XCTAssertFalse(phone.story.contains("early"))
  }

  /// Held for a while, iOS has closed the session already, or keeps it.
  func testACallHeldBeforeIsAsBefore() throws {
    for closed in [true, false] {
      let (a, b) = twoCalls()
      if closed {
        phone.perform(.hold(phone.screen(a)!.id, true))
      } else {
        try a.pause()
        phone.turn()
      }
      phone.answers(a)
      phone.clock.advance(EngineCalls.sameTap)
      XCTAssertEqual(phone.isAudioActive, !closed)
      holdAndAccept(b)
      XCTAssertFalse(phone.story.contains("early"), "\(closed)")
      XCTAssertTrue(b.did.contains("accept"), "\(closed)")
    }
  }

  /// The mobile call has the session, and ours is on hold for it.
  func testAnsweredDuringAMobileCallIsAsBefore() {
    let (a, b) = twoCalls()
    phone.perform(.hold(phone.screen(a)!.id, true))
    XCTAssertFalse(phone.isAudioActive)
    holdAndAccept(b)
    XCTAssertFalse(phone.story.contains("early"))
    quiet()
    XCTAssertTrue(b.hearsUs)
  }

  /// iOS closes the session for the new call, and gives it to the mobile call.
  func testAMobileCallInTheMiddleOfTheChange() {
    let (_, b) = twoCalls()
    phone.opensLater = true
    holdAndAccept(b)
    phone.perform(.hold(phone.screen(b)!.id, true))
    phone.clock.advance(60)
    XCTAssertFalse(phone.isAudioActive)
    XCTAssertFalse(phone.liblinphoneHasSession, "no unit may start in the mobile call")
    phone.opensLate()
    phone.perform(.hold(phone.screen(b)!.id, false))
    XCTAssertEqual(phone.story.suffix(2), ["iOS opens", "liblinphone told open"], "a new unit, at once")
    quiet()
    XCTAssertTrue(b.hearsUs)
  }

  func testTheFirstCallEndsInTheSameMoment() {
    for before in [true, false] {
      let (a, b) = twoCalls()
      if before { phone.over(a) }
      holdAndAccept(b)
      XCTAssertEqual(phone.story.contains("early"), !before)
      if !before { phone.over(a) }
      quiet()
      XCTAssertTrue(b.hearsUs)
      XCTAssertTrue(phone.liblinphoneHasSession)
    }
  }

  func testHungUpStraightAfterTheAnswer() {
    for byCaller in [true, false] {
      let (a, b) = twoCalls()
      phone.opensLater = true
      holdAndAccept(b)
      if byCaller { phone.over(b) } else { phone.endsInCallKit(phone.screen(b)!) }
      phone.clock.advance(5)
      phone.opensLate()
      phone.perform(.hold(phone.screen(a)!.id, false))
      XCTAssertEqual(phone.story.suffix(2), ["iOS opens", "liblinphone told open"], "\(byCaller)")
      quiet()
      XCTAssertTrue(a.hearsUs, "\(byCaller)")
    }
  }

  /// Both calls end before iOS opens the session again. The next call, whenever it
  /// comes, has a sound unit of its own.
  func testTheNextCallHasNothingLeftOfTheLastOnes() {
    let (a, b) = twoCalls()
    phone.opensLater = true
    holdAndAccept(b)
    phone.over(b)
    phone.endsInCallKit(phone.screen(a)!)
    phone.turn()
    XCTAssertFalse(phone.calls.hasLiveCall)
    phone.clock.advance(3600)
    phone.opensLater = false
    let c = phone.invited("203")
    holdAndAccept(c)
    XCTAssertEqual(phone.story.last, "iOS opens", "its unit is made once")
    quiet()
    XCTAssertTrue(c.hearsUs)
  }

  /// A swap or a merge in the middle of the change, with a session that iOS closes
  /// or keeps.
  func testASwapOrAMergeInTheSameMoment() throws {
    for keeps in [true, false] {
      for at in [0, 0.1, 0.29, 0.31, 0.5, 0.7] {
        for merges in [true, false] {
          let (a, b) = twoCalls()
          phone.keepsSession = keeps
          holdAndAccept(b)
          phone.clock.advance(at)
          if merges {
            try phone.calls.merge(try XCTUnwrap(phone.id(a)), try XCTUnwrap(phone.id(b)))
          } else {
            phone.perform(.hold(phone.screen(b)!.id, true))
            phone.perform(.hold(phone.screen(a)!.id, false))
          }
          quiet()
          let what = "keeps \(keeps), at \(at), merges \(merges)"
          XCTAssertTrue(a.hearsUs, what)
          XCTAssertEqual(b.hearsUs, merges, what)
          XCTAssertTrue(phone.liblinphoneHasSession, what)
        }
      }
    }
  }

  /// liblinphone has heard "closed" by then, and iOS may leave the session open.
  func testAnAnswerThatLiblinphoneRefuses() {
    let (a, b) = twoCalls()
    b.refusesAnswer = true
    phone.keepsSession = true
    holdAndAccept(b)
    quiet()
    XCTAssertEqual(phone.screens.map(\.number), [a.number])
  }

  /// One held earlier and one held by this tap: nobody has measured that.
  func testAThirdCallIsAsBefore() throws {
    let (a, b) = twoCalls()
    holdAndAccept(b)
    quiet()
    let before = phone.story.count
    let c = phone.invited("203")
    try b.pause()
    phone.turn()
    XCTAssertTrue(phone.isAudioActive)
    try phone.calls.answer(try XCTUnwrap(phone.id(c)), fromSystem: true)
    XCTAssertTrue(c.did.contains("accept"))
    XCTAssertFalse(phone.story.dropFirst(before).contains("early"))
    XCTAssertEqual(phone.state(a), .heldByMe)
  }

  func testMuteIsKept() throws {
    for keeps in [true, false] {
      let (a, b) = twoCalls()
      phone.keepsSession = keeps
      try phone.calls.setMuted(true)
      phone.settle()
      holdAndAccept(b)
      XCTAssertTrue(phone.story.contains("early"))
      quiet()
      XCTAssertTrue(phone.isMuted)
      XCTAssertFalse(a.hearsUs)
      XCTAssertFalse(b.hearsUs)
      XCTAssertEqual(phone.state(b), .connected)
    }
  }

  /// No microphone, or no SRTP: refused before liblinphone hears anything.
  func testARefusedAnswerSaysNothing() {
    for refuse in [{ (h: EngineFakeHost) in h.microphoneGranted = false }, { $0.isSrtpOnly = false }] {
      let host = EngineFakeHost()
      host.isAudioActive = true
      let rules = EngineCalls(host: host, scheduler: EngineTestClock(), newId: { "c" })
      rules.legChanged(EngineFakeLeg(incoming: true), .incomingReceived)
      refuse(host)
      XCTAssertThrowsError(try rules.answer("c", fromSystem: true))
      XCTAssertFalse(host.order.contains("sayAudioClosed"))
    }
  }

  func testNoTimerIsLeftByANewCore() {
    let (_, b) = twoCalls()
    holdAndAccept(b)
    phone.newCore(restarting: false)
    phone.clock.advance(60)
    XCTAssertEqual(phone.clock.pending, 0)
  }
}
