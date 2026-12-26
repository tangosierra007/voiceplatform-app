import XCTest

@testable import VpCore

/// What the far end hears of the keys pressed, with liblinphone's own behaviour
/// (`EngineTestTones`). A menu acts on every one of them.
@MainActor final class EngineTonesTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var calls: EngineCalls!
  private var leg: EngineFakeLeg!
  private var tones: EngineTestTones!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    calls = EngineCalls(host: host, scheduler: clock, clock: { [clock] in clock!.now }, newId: { "c1" })
    leg = EngineFakeLeg(incoming: true)
    tones = EngineTestTones(clock)
    leg.tones = tones
    go(.incomingReceived, .connected, .streamsRunning)
  }

  private func go(_ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
    }
  }

  private func press(_ keys: String) throws { try calls.sendDtmf("c1", keys) }

  /// The main thread does nothing for so long.
  private func mainIsLate(by seconds: TimeInterval) {
    clock.suspended = true
    clock.advance(seconds)
    clock.suspended = false
    clock.advance(0)
  }

  func testASequenceIsHeardInOrder() throws {
    try press("159*0#")
    clock.advance(3)
    XCTAssertEqual(tones.heard, "159*0#")
  }

  func testKeysPressedQuicklyAreAllHeard() throws {
    for key in ["4", "4", "7", "#"] {
      try press(key)
      clock.advance(0.09)
    }
    clock.advance(3)
    XCTAssertEqual(tones.heard, "447#")
  }

  func testALateMainThreadLosesNoTone() throws {
    for late in [0.12, 0.25, 0.45, 0.9] {
      let before = tones.heard
      try press("159*0#")
      clock.advance(0.15)
      mainIsLate(by: late)
      clock.advance(3)
      XCTAssertEqual(tones.heard, before + "159*0#", "late by \(late) s")
    }
    XCTAssertEqual(tones.dropped, 0)
  }

  func testALateAudioThreadLosesNoTone() throws {
    for late in [0.12, 0.25, 0.45, 0.9] {
      let before = tones.heard
      try press("159*0#")
      clock.advance(0.15)
      tones.audioIsLate(by: late)
      clock.advance(4)
      XCTAssertEqual(tones.heard, before + "159*0#", "late by \(late) s")
    }
    XCTAssertEqual(tones.dropped, 0)
  }

  func testSoundThatPiledUpBeforeATonesTurnIsNotTakenForTheTone() throws {
    for keys in ["15", "11"] {
      let before = tones.heard
      tones.pileBeforeSend = 9
      try press(keys)
      clock.advance(0.005)
      tones.audioIsLate(by: 0.5)
      clock.advance(4)
      XCTAssertEqual(tones.heard, before + keys)
    }
    XCTAssertEqual(tones.dropped, 0)
  }

  func testTheLogSaysHowManyWentOutAndNeverWhich() throws {
    try press("159")
    clock.advance(0.3)
    try press("0#")
    clock.advance(3)
    XCTAssertEqual(host.logs.filter { $0.contains("tone") }, ["ENGINE call c1: 5 keypad tones sent"])
    try press("7")
    clock.advance(3)
    XCTAssertEqual(host.logs.filter { $0.contains("tone") }.last, "ENGINE call c1: 1 keypad tone sent")
  }

  func testTheSameKeyTwiceHasSilenceBetween() throws {
    try press("11")
    clock.advance(0.02)
    var asked: [Date] = []
    for _ in 0..<60 {
      if leg.did.filter({ $0 == "dtmf 1" }).count > asked.count { asked.append(clock.now) }
      clock.advance(0.01)
    }
    XCTAssertEqual(asked.count, 2)
    XCTAssertGreaterThan(asked[1].timeIntervalSince(asked[0]), 0.2)
    XCTAssertEqual(tones.heard, "11")
  }

  func testMutedOnlyTonesAreSentAndAllAreHeard() throws {
    tones.muted = true
    try press("159*0#")
    clock.advance(3)
    XCTAssertEqual(tones.heard, "159*0#")
  }

  /// A key pressed as the call is answered: the sound hasn't started.
  func testKeysWaitForTheSound() throws {
    leg = EngineFakeLeg(incoming: true)
    leg.tones = tones
    calls = EngineCalls(host: host, scheduler: clock, clock: { [clock] in clock!.now }, newId: { "c1" })
    go(.incomingReceived, .connected)
    try press("12")
    clock.advance(0.5)
    XCTAssertEqual(leg.did, [])
    go(.streamsRunning)
    clock.advance(1)
    XCTAssertEqual(tones.heard, "12")
  }

  /// liblinphone would cancel the rest.
  func testAnOfferFromTheFarEndLosesNoTone() throws {
    try press("159*0#")
    clock.advance(0.5)
    go(.updatedByRemote)
    clock.advance(0.3)
    go(.streamsRunning)
    clock.advance(3)
    XCTAssertEqual(tones.heard, "159*0#")
  }

  /// The sound isn't running, or its thread is stuck: the counter stands still.
  func testAToneThatIsNeverConfirmedDoesNotHoldUpTheRest() throws {
    tones.audioIsLate(by: 60)
    try press("12")
    clock.advance(1.9)
    XCTAssertEqual(leg.did, ["dtmf 1"], "it may only be late")
    XCTAssertEqual(host.logs.filter { $0.contains("tone") }, [])
    clock.advance(0.4)
    XCTAssertEqual(leg.did, ["dtmf 1", "dtmf 2"])
    clock.advance(3)
    let said = "ENGINE call c1: a keypad tone was not confirmed as sent"
    XCTAssertEqual(host.logs.filter { $0.contains("tone") }, [said, said], "and never which")
    XCTAssertEqual(leg.did, ["dtmf 1", "dtmf 2"], "none twice")
    // Sound again: the next key is as usual.
    clock.advance(60)
    try press("3")
    clock.advance(1)
    XCTAssertTrue(tones.heard.hasSuffix("3"))
    XCTAssertEqual(host.logs.filter { $0.contains("tone") }, [said, said, "ENGINE call c1: 1 keypad tone sent"])
  }

  func testANewStreamDoesNotStopTheTones() throws {
    try press("159*0#")
    // While the 5 goes out, and it goes with the old stream.
    clock.advance(0.27)
    tones.replaceStream()
    // At once: not after the wait for a counter that stands still.
    clock.advance(1.5)
    XCTAssertEqual(tones.heard, "19*0#")
    XCTAssertEqual(
      host.logs.filter { $0.contains("tone") },
      ["ENGINE call c1: a keypad tone was not confirmed as sent", "ENGINE call c1: 5 keypad tones sent"])
  }

  /// On hold nobody is there to act on them, and they mustn't come out later.
  func testAHoldDropsTheRestAndSaysHowManyOnly() throws {
    for hold in [LpCallState.paused, .pausedByRemote] {
      host.logs = []
      let before = tones.heard
      try press("159*0#")
      clock.advance(0.3)
      go(hold)
      clock.advance(1)
      go(.streamsRunning)
      clock.advance(3)
      XCTAssertEqual(tones.heard, before + "15")
      XCTAssertEqual(host.logs.filter { $0.contains("tones") }, ["ENGINE call c1: 4 keypad tones not sent"])
      try press("7")
      clock.advance(1)
      XCTAssertEqual(tones.heard, before + "157", "the next key works")
    }
  }

  func testNothingRunsOnAfterTheCall() throws {
    try press("159*0#")
    clock.advance(0.3)
    go(.end)
    XCTAssertEqual(clock.pending, 0)
    clock.advance(3)
    XCTAssertEqual(leg.did, ["dtmf 1", "dtmf 5"])
  }

  func testNothingRunsOnAfterTheEngineStops() throws {
    try press("159*0#")
    clock.advance(0.3)
    calls.engineStopped()
    XCTAssertEqual(clock.pending, 0)
  }

  func testNothingRunsOnAfterTheLastTone() throws {
    let idle = clock.pending
    try press("1")
    clock.advance(1)
    XCTAssertEqual(clock.pending, idle)
  }

  func testARefusalStopsTheRestAndTheCallGoesOn() throws {
    leg.refuses = ["dtmf"]
    try press("12")
    clock.advance(1)
    XCTAssertEqual(leg.did, ["dtmf 1"])
    XCTAssertEqual(calls.state(of: "c1"), .connected)
  }

  /// Why `EngineTones` is there. If this changes with a new liblinphone, the model
  /// has to be read against its source again.
  func testLiblinphonesOwnSequenceLosesTones() throws {
    try tones.sendSequence("159*0#")
    XCTAssertThrowsError(try tones.sendSequence("1"), "a second key within 200 ms")
    clock.advance(0.15)
    mainIsLate(by: 0.45)
    clock.advance(3)
    XCTAssertEqual(tones.heard, "1*0#")
  }
}
