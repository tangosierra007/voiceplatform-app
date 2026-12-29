import XCTest

@testable import VpCore

/// A review of the speaker after a merge: what must not turn it on.
@MainActor final class SpeakerReviewTests: XCTestCase {
  private func two(speaker: Bool = true) -> (CallsTogether, CallsTogether.Leg, CallsTogether.Leg) {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    phone.isOnSpeaker = speaker
    return (phone, a, b)
  }
  private func merge(_ p: CallsTogether, _ a: CallsTogether.Leg, _ b: CallsTogether.Leg) throws {
    try p.calls.merge(try XCTUnwrap(p.id(a)), try XCTUnwrap(p.id(b)))
  }

  /// A headset connects while liblinphone merges: iOS has moved the sound there.
  func testAHeadsetThatConnectsInThatMomentKeepsTheSound() throws {
    let (phone, a, b) = two()
    phone.insideMerge = {
      phone.isOnSpeaker = false
      phone.devices.insert("bluetooth headset")
    }
    try merge(phone, a, b)
    XCTAssertEqual(phone.speakerAgains, 0, "the sound goes from the headset to the room")
  }

  /// It was there, and the person chose the speaker all the same.
  func testAHeadsetThatWasThereDoesntKeepTheSpeakerOff() throws {
    let (phone, a, b) = two()
    phone.devices = ["bluetooth headset", "car"]
    // One that goes changes nothing.
    phone.insideMerge = { phone.devices = ["bluetooth headset"] }
    try merge(phone, a, b)
    XCTAssertTrue(phone.isOnSpeaker)
  }

  /// A mobile call has the sound, on speaker perhaps, before the merge or since.
  func testWhileAMobileCallHasTheSoundNothingIsTouched() throws {
    for before in [true, false] {
      let (phone, a, b) = two()
      phone.isInterrupted = before
      phone.insideMerge = { phone.isInterrupted = !before }
      try merge(phone, a, b)
      XCTAssertEqual(phone.speakerAgains, 0, "before: \(before)")
    }
  }

  func testWhichPortsAreOneDevice() {
    let name = EngineSound.device
    for port in [VpAudioPort.builtInMic, .builtInReceiver, .builtInSpeaker] { XCTAssertNil(name(port, "iPhone")) }
    XCTAssertEqual(name(.headphones, "Headphones"), name(.headsetMic, "Headset Microphone"))
    XCTAssertEqual(name(.bluetoothHFP, "Buds"), name(.bluetoothA2DP, "Buds"))
    XCTAssertNotEqual(name(.bluetoothHFP, "Buds"), name(.bluetoothHFP, "Other buds"))
    XCTAssertNotNil(name(.airPlay, "Room"))
  }

  /// Held with the speaker on, and Speaker turned off in another call.
  func testARouteChosenWhileTheMergeIsHeldCounts() {
    var route = EngineMergeRoute()
    route.left("Speaker")
    XCTAssertEqual(route.back(), "Speaker")
    XCTAssertNil(route.back())
    route.left("Speaker")
    route.chosen()
    XCTAssertNil(route.back())
  }

  /// And the app's own route code doesn't stop it: the speaker is always offered.
  func testTheRouteCodeTakesItFromAHeadset() {
    for port in [VpAudioPort.bluetoothHFP, .headphones, .carAudio] {
      let now = EngineAudio.state(outputs: [port], inputs: [.builtInMic, port], hasReceiver: true, active: true)
      XCTAssertNotEqual(now.route, .speaker)
      XCTAssertTrue(now.available.contains(.speaker))
      XCTAssertEqual(EngineAudioMoves.steps(from: now.route, to: .speaker, active: true).first, .speakerOn)
    }
  }

  func testTappedOffWhileTheMergeWaits() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    phone.isOnSpeaker = true
    let id = try XCTUnwrap(phone.id(b))
    try phone.calls.hold(id)  // on its way: the merge waits for it
    try merge(phone, a, b)
    phone.isOnSpeaker = false
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
    XCTAssertFalse(phone.isOnSpeaker)
    XCTAssertEqual(phone.speakerAgains, 0)
  }

  func testARefusedMergeNeverTurnsItOn() throws {
    for way in 0...1 {
      let host = EngineFakeHost(), clock = EngineTestClock()
      var n = 0
      let calls = EngineCalls(host: host, scheduler: clock, clock: { clock.now }) { n += 1; return "c\(n)" }
      for i in 0...1 {
        let leg = EngineFakeLeg(incoming: true)
        if way == 1 { leg.party = EngineMergeParty(user: "+61355501234", host: "x.example.com", contact: "a@192.0.2.1:5061") }
        for s: LpCallState in [.incomingReceived, .connected, .streamsRunning] { leg.state = s; calls.legChanged(leg, s) }
        if i == 0 { leg.state = .paused; calls.legChanged(leg, .paused) }
      }
      host.isOnSpeaker = true
      host.mergeRefused = way == 0
      XCTAssertThrowsError(try calls.merge("c1", "c2"))
      clock.advance(60)
      XCTAssertFalse(host.order.contains("speakerAgain"))
    }
  }

  /// A mobile call is answered while the merge waits: ours go on hold.
  func testAHoldThatComesFirst() throws {
    let (phone, a, b) = two()
    let id = try XCTUnwrap(phone.id(b))
    try phone.calls.hold(id)
    try merge(phone, a, b)
    try phone.calls.setHeld(id, true)
    phone.settle()
    XCTAssertEqual(phone.speakerAgains, 0)
    XCTAssertFalse(a.hearsUs || b.hearsUs)
  }

  /// One goes while the merge waits, and in the same moment as it.
  func testOneCallEnds() throws {
    let (phone, a, b) = two()
    try phone.calls.hold(try XCTUnwrap(phone.id(b)))
    try merge(phone, a, b)
    try phone.calls.hangUp(try XCTUnwrap(phone.id(a)))
    phone.settle()
    XCTAssertEqual(phone.speakerAgains, 0)
  }

  /// A third into the merge: liblinphone's conference is there already.
  func testASecondMerge() throws {
    for speaker in [true, false] {
      let host = EngineFakeHost(), clock = EngineTestClock()
      var n = 0
      let calls = EngineCalls(host: host, scheduler: clock, clock: { clock.now }) { n += 1; return "c\(n)" }
      func up() -> EngineFakeLeg {
        let leg = EngineFakeLeg(incoming: true)
        for s: LpCallState in [.incomingReceived, .connected, .streamsRunning] { leg.state = s; calls.legChanged(leg, s) }
        return leg
      }
      _ = up(); _ = up()
      try calls.merge("c1", "c2")
      try calls.hold("c1")
      _ = up()
      host.isOnSpeaker = speaker
      host.order = []
      try calls.merge("c1", "c3")
      XCTAssertEqual(host.order.filter { $0 == "merge" || $0 == "speakerAgain" }, speaker ? ["merge", "speakerAgain"] : ["merge"])
      host.order = []
      try calls.hold("c1"); clock.advance(0); try calls.resume("c1"); clock.advance(60)
      XCTAssertFalse(host.order.contains("speakerAgain"))
    }
  }
}
