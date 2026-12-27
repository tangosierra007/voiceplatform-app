import XCTest

@testable import VpCore

// MARK: Caller ID

@MainActor final class EngineCallerIdTests: XCTestCase {
  func testWithheldOrE164() {
    for good in ["withheld", "+61355501234", "+123456", "+123456789012345"] {
      XCTAssertEqual(EngineCallerId(good)?.value, good)
    }
  }

  private let bad: [String] = [
    "", " ", "Withheld", "WITHHELD", "withheld ", " withheld", "anonymous", "200", "0355501234", "61355501234", "+",
    "+0355501234", "+12345", "+1234567890123456", "+61 355501234", "+61-355-501-234", "++61355501234", "+61355501234;x=1",
    // Another header.
    "withheld\r\nX-Evil: 1", "withheld\r\n", "withheld\n", "withheld\r", "\r\nwithheld", "+61355501234\r\n",
    "+61355501234\nRoute: <sip:x>", "+6135550\r\n1234", "+61355501234\r\n\r\nv=0", "withheld%0d%0aX-Evil: 1",
    // What some code takes for a line break or an end.
    "withheld\u{0}", "+61355501234\u{0}", "withheld\u{B}", "withheld\u{C}", "withheld\u{85}", "withheld\u{2028}",
    "withheld\u{2029}", "withheld\t",
    // What looks right and isn't.
    "+６１３５５５０１２３４", "+٦١٣٥٥٥٠١٢٣٤", "＋61355501234", "+6135550123\u{0661}", "with\u{200B}held", "withh\u{435}ld",
    "+61355501234\u{301}", "+6\u{20E3}1355501234", "\u{FEFF}withheld", "\u{202E}withheld", "+61355501234\u{200D}",
    // U+560D and U+560A end in CR and LF when cut to a byte.
    "withheld\u{560D}\u{560A}X-Evil: 1",
  ]

  func testAnythingElseIsRefused() {
    for text in bad { XCTAssertNil(EngineCallerId(text), text.debugDescription) }
  }

  func testARefusedOneBuildsNoInviteAndIsNotQuoted() {
    let host = EngineFakeHost()
    let calls = EngineCalls(host: host, scheduler: EngineTestClock())
    for text in bad {
      XCTAssertThrowsError(try calls.place(number: "200", callerId: text)) {
        XCTAssertEqual($0 as? VpEngineError, .invalidState("Not a caller ID"))
      }
    }
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(host.order, [], "no audio session either")
    XCTAssertEqual(host.logs, [])
  }

  func testNoneMeansTheExtensionsOwn() throws {
    XCTAssertNil(try EngineCallerId.checked(nil))
  }
}

// MARK: Codecs

private final class FakeCodec: EngineCodec {
  let mimeType: String
  let clockRate: Int
  var isOn: Bool
  let stuck: Bool
  init(_ mimeType: String, _ clockRate: Int = 8000, on: Bool = true, stuck: Bool = false) {
    (self.mimeType, self.clockRate, isOn, self.stuck) = (mimeType, clockRate, on, stuck)
  }
  func turn(on: Bool) { if !stuck { isOn = on } }
}

final class EngineCodecsTests: XCTestCase {
  /// What 5.5.49 offers on iPhone, all switched on.
  private func offered() -> [FakeCodec] {
    [
      FakeCodec("speex", 32000), FakeCodec("speex", 16000), FakeCodec("speex"), FakeCodec("GSM"), FakeCodec("BV16"),
      FakeCodec("L16", 44100), FakeCodec("L16", 44100), FakeCodec("mpeg4-generic", 16000),
      FakeCodec("mpeg4-generic", 44100), FakeCodec("PCMU"), FakeCodec("PCMA"), FakeCodec("G722"),
      FakeCodec("opus", 48000, on: false),
    ]
  }

  func testOnlyOursStayOn() {
    let order = EngineCodecs.apply(to: offered())
    XCTAssertEqual(EngineCodecs.summary(of: order), "opus/48000,G722/8000,PCMA/8000,PCMU/8000")
    XCTAssertEqual(order.count, offered().count, "the rest are switched off, not dropped: the Core puts them back")
    XCTAssertTrue(EngineCodecs.unwanted(in: order).isEmpty)
    XCTAssertEqual(order.filter { !$0.isOn }.map(\.mimeType).sorted(),
      ["BV16", "GSM", "L16", "L16", "mpeg4-generic", "mpeg4-generic", "speex", "speex", "speex"])
  }

  func testTelephoneEventIsAllowedWhereItIsListed() {
    let order = EngineCodecs.apply(to: [FakeCodec("telephone-event"), FakeCodec("opus", 48000)])
    XCTAssertEqual(EngineCodecs.summary(of: order), "opus/48000,telephone-event/8000")
  }

  func testWhateverComesNextIsOff() {
    let names = [
      "AAC", "AAC-LD", "MP4A-LATM", "AMR", "AMR-WB", "iLBC", "iSAC", "SILK", "G729", "G723", "G726-32", "G7221",
      "G722.1", "opus-red", "multiopus", "red", "CN", "CODEC2", "PCMA-WB", "PCMU-WB", "telephone-event2", "opus ", "",
      "öpus", "ｏｐｕｓ", "lyra", "EVS",
    ]
    let order = EngineCodecs.apply(to: names.map { FakeCodec($0) })
    XCTAssertEqual(EngineCodecs.summary(of: order), "")
  }

  func testACodecThatStaysOnIsFound() {
    let order = EngineCodecs.apply(to: [FakeCodec("GSM", stuck: true), FakeCodec("opus", 48000)])
    XCTAssertEqual(EngineCodecs.unwanted(in: order).map(\.mimeType), ["GSM"])
  }
}

// MARK: Proximity

final class EngineProximityTests: XCTestCase {
  private func wanted(_ calls: [VpCallState], _ route: VpAudioRoute = .earpiece, front: Bool = true) -> Bool {
    EngineProximity.isWanted(calls: calls, route: route, inFront: front)
  }

  func testByCallState() {
    for state in [VpCallState.dialling, .ringing, .connected, .heldByRemote] { XCTAssertTrue(wanted([state])) }
    for state in [VpCallState.incoming, .heldByMe, .transferring, .ended] { XCTAssertFalse(wanted([state])) }
    XCTAssertFalse(wanted([]))
    XCTAssertTrue(wanted([.heldByMe, .connected]), "talking to the second one")
    XCTAssertTrue(wanted([.connected, .incoming]), "a second call rings: the phone is still at the ear")
  }

  func testOnlyOnTheEarpieceAndInFront() {
    for route in VpAudioRoute.allCases { XCTAssertEqual(wanted([.connected], route), route == .earpiece) }
    XCTAssertFalse(wanted([.connected], front: false))
  }
}

// MARK: The app's end

@MainActor final class EngineExitTests: XCTestCase {
  func testStopsWhenTheFarEndHasAnswered() {
    var now = 100.0
    var turns = 0
    let told = EngineExit.drain(
      now: { now }, isDone: { turns == 3 },
      turn: {
        turns += 1
        now += 0.01
      })
    XCTAssertTrue(told)
    XCTAssertEqual(turns, 3)
  }

  func testNeverPastItsLimit() {
    var now = 100.0
    XCTAssertFalse(EngineExit.drain(now: { now }, isDone: { false }, turn: { now += 0.01 }))
    XCTAssertEqual(now, 102, accuracy: 0.02)
    XCTAssertLessThan(EngineExit.limit, 5, "iOS's own limit, shared with everything else")
  }

  func testNothingToSay() {
    XCTAssertTrue(EngineExit.drain(now: { 0 }, isDone: { true }, turn: { XCTFail("no turn") }))
  }

  func testEveryCallEnds() throws {
    let host = EngineFakeHost()
    let calls = EngineCalls(host: host, scheduler: EngineTestClock())
    func leg(_ incoming: Bool, _ states: LpCallState...) -> EngineFakeLeg {
      let leg = EngineFakeLeg(incoming: incoming)
      for s in states {
        leg.state = s
        calls.legChanged(leg, s)
      }
      return leg
    }
    let up = leg(true, .incomingReceived, .connected, .streamsRunning)
    let held = leg(true, .incomingReceived, .connected, .streamsRunning, .paused)
    let dialling = EngineFakeLeg(incoming: false)
    host.onInvite = { dialling }
    _ = try calls.place(number: "200", callerId: nil)
    dialling.state = .outgoingProgress
    calls.legChanged(dialling, .outgoingProgress)
    let ringing = leg(true, .incomingReceived)
    let stubborn = leg(true, .incomingReceived)
    stubborn.refuses = ["486"]
    let over = leg(true, .incomingReceived, .end)
    calls.endAll()
    XCTAssertEqual([up, held, dialling].map(\.did), [["terminate"], ["terminate"], ["terminate"]])
    XCTAssertEqual(ringing.did, ["486"], "the user's other phones keep ringing")
    XCTAssertEqual(stubborn.did, ["486", "terminate"])
    XCTAssertEqual(over.did, [])
    XCTAssertTrue(calls.hasLegs)
    for l in [up, held, dialling, ringing, stubborn, over] {
      l.state = .released
      calls.legChanged(l, .end)
      calls.legChanged(l, .released)
    }
    XCTAssertFalse(calls.hasLegs, "every BYE has been answered")
  }
}

// MARK: Hold music

@MainActor private final class FakeHoldSettings: EngineHoldSettings {
  var holdMusicFile: String? = "/bundle/dont_wait_too_long.mkv"
  var playFile: String?
}

@MainActor private final class StuckHoldSettings: EngineHoldSettings {
  var holdMusicFile: String? {
    get { "/bundle/toy-mono.wav" }
    set {}
  }
  var playFile: String?
}

@MainActor final class EngineHoldTests: XCTestCase {
  func testNobodyHearsLiblinphonesSample() {
    let core = FakeHoldSettings()
    core.playFile = "/x.wav"
    XCTAssertTrue(EngineHold.silence(core))
    XCTAssertNil(core.holdMusicFile)
    XCTAssertNil(core.playFile)
    XCTAssertFalse(EngineHold.silence(StuckHoldSettings()))
  }
}

// MARK: The audio session

@MainActor private final class FakeAudioSession: EngineAudioSession {
  var did: [String] = []
  var refuses = ""
  private func act(_ what: String) throws {
    did.append(what)
    if what == refuses { throw EngineRefused() }
  }
  func useCallCategory() throws { try act("category") }
  func setPreferredSampleRate(_ rate: Double) throws { try act("rate \(Int(rate))") }
  func clearPreferredInput() throws { try act("input") }
}

@MainActor final class EngineAudioSessionTests: XCTestCase {
  func testEverythingARecordingLeftIsTakenBackBeforeACall() {
    let session = FakeAudioSession()
    XCTAssertEqual(EngineAudio.prepareForCall(session, active: false), [])
    XCTAssertEqual(session.did, ["category", "rate 48000", "input"])
  }

  func testARefusalDoesNotStopTheRest() {
    let session = FakeAudioSession()
    session.refuses = "category"
    XCTAssertEqual(EngineAudio.prepareForCall(session, active: false), ["category"])
    XCTAssertEqual(session.did.count, 3)
  }

  func testNeverUnderACall() {
    let session = FakeAudioSession()
    XCTAssertEqual(EngineAudio.prepareForCall(session, active: true), [])
    XCTAssertEqual(session.did, [])
  }
}

// MARK: The microphone request

@MainActor private final class FakeInboxMemory: EngineInboxMemory { var microphoneNeeded = false }

@MainActor final class EngineMicrophoneRequestTests: XCTestCase {
  func testItOutlivesTheCallAndTheApp() {
    let memory = FakeInboxMemory()
    let box = EngineInbox(memory: memory)
    box.keepMicrophoneRequest()
    box.callEnded("c1")
    XCTAssertNil(box.takeUiRequest(), "no call screen for a call that is over")
    let next = EngineInbox(memory: memory)
    XCTAssertTrue(next.takeMicrophoneRequest(microphoneGranted: false))
    XCTAssertFalse(next.takeMicrophoneRequest(microphoneGranted: false), "once")
  }

  func testNotWhenItHasBeenTurnedOnSince() {
    let box = EngineInbox()
    box.keepMicrophoneRequest()
    XCTAssertFalse(box.takeMicrophoneRequest(microphoneGranted: true))
    XCTAssertFalse(box.takeMicrophoneRequest(microphoneGranted: false), "and forgotten")
  }

  func testSigningOutForgetsIt() {
    let box = EngineInbox()
    box.keepMicrophoneRequest()
    box.clear()
    XCTAssertFalse(box.takeMicrophoneRequest(microphoneGranted: false))
  }
}

// MARK: Renewing in the background

@MainActor private final class FakeRefreshHost: EngineRefreshHost {
  var hasStoredAccount = true
  var asked: [Date] = []
  var forgotten = 0
  var renewals: [(Bool) -> Void] = []
  func askForRefresh(notBefore: Date) { asked.append(notBefore) }
  func forgetRefresh() { forgotten += 1 }
  func renewRegistration(_ done: @escaping (Bool) -> Void) { renewals.append(done) }
}

@MainActor final class EngineRefreshTests: XCTestCase {
  private let day: TimeInterval = 86_400
  private var clock: EngineTestClock!
  private var host: FakeRefreshHost!
  private var refresh: EngineRefresh!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = FakeRefreshHost()
    refresh = EngineRefresh(host: host, clock: { [clock] in clock!.now })
  }

  private func inSeconds(_ s: TimeInterval) -> Date { clock.now.addingTimeInterval(s) }

  func testTheGapSuitsAnyExpiry() {
    XCTAssertEqual(EngineRefresh.gap(expires: 60), 30)
    XCTAssertEqual(EngineRefresh.gap(expires: 600), 300)
    XCTAssertEqual(EngineRefresh.gap(expires: 86_400), 43_200)
    XCTAssertEqual(EngineRefresh.gap(expires: 604_800), day)
    XCTAssertEqual(EngineRefresh.gap(expires: 30 * 86_400), day)
    for expires in stride(from: 60, through: 60 * 86_400, by: 9_973) {
      let gap = EngineRefresh.gap(expires: expires)
      XCTAssertGreaterThan(gap, 0)
      XCTAssertLessThanOrEqual(gap, Double(expires) / 2, "time for another try")
      XCTAssertLessThanOrEqual(gap, day)
    }
  }

  func testAskedForWhenTheAppGoesToTheBackground() {
    refresh.registered(expires: 30 * 86_400, inFront: true)
    XCTAssertEqual(host.asked, [])
    let due = inSeconds(day)
    clock.advance(3600)
    refresh.enteredBackground()
    XCTAssertEqual(host.asked, [due], "from the registration, not from now")
  }

  func testAnOverdueOneIsAskedForNow() {
    refresh.registered(expires: 600, inFront: true)
    clock.advance(4000)
    refresh.enteredBackground()
    XCTAssertEqual(host.asked, [clock.now])
  }

  func testARegistrationInTheBackgroundMovesIt() {
    refresh.registered(expires: 604_800, inFront: false)
    XCTAssertEqual(host.asked, [inSeconds(day)], "a push did the work")
  }

  func testATaskAsksAgainFirstThenRenews() {
    var done: [Bool] = []
    refresh.run { done.append($0) }
    XCTAssertEqual(host.asked, [inSeconds(900)], "in case the app is ended half way")
    XCTAssertEqual(done, [])
    refresh.registered(expires: 604_800, inFront: false)
    host.renewals[0](true)
    XCTAssertEqual(done, [true])
    XCTAssertEqual(host.asked.last, inSeconds(day))
  }

  func testAFailedTaskIsTriedAgainSoon() {
    refresh.registered(expires: 604_800, inFront: false)
    clock.advance(day)
    var done: [Bool] = []
    refresh.run { done.append($0) }
    host.renewals[0](false)
    XCTAssertEqual(done, [false])
    XCTAssertEqual(host.asked.last, inSeconds(900))
  }

  func testNothingWithNobodySignedIn() {
    host.hasStoredAccount = false
    var done: [Bool] = []
    refresh.enteredBackground()
    refresh.run { done.append($0) }
    refresh.signedOut()
    XCTAssertEqual(done, [true])
    XCTAssertEqual(host.asked, [])
    XCTAssertEqual(host.renewals.count, 0)
    XCTAssertEqual(host.forgotten, 1)
  }
}
