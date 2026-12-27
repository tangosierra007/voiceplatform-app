import XCTest

@testable import VpCore

@MainActor final class EngineCallsTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    kit.host = host
    var n = 0
    calls = EngineCalls(
      host: host, scheduler: clock, clock: { [clock] in clock!.now },
      newId: {
        n += 1
        return "c\(n)"
      })
    calls.reporting = kit
    kit.calls = calls
  }

  /// liblinphone's state callback.
  private func go(_ leg: EngineFakeLeg, _ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
    }
  }

  private func incoming() -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived)
    return leg
  }

  private func incomingUp() -> EngineFakeLeg {
    let leg = incoming()
    go(leg, .connected, .streamsRunning)
    return leg
  }

  private func outgoing(_ number: String = "0355501234") throws -> (EngineFakeLeg, String) {
    let leg = EngineFakeLeg(incoming: false)
    host.onInvite = { leg }
    return (leg, try calls.place(number: number, callerId: nil))
  }

  private func assertThrows(_ want: VpEngineError, _ body: () throws -> Void, line: UInt = #line) {
    XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? VpEngineError, want, line: line) }
  }

  private func assertCode(_ want: String, _ body: () throws -> Void, line: UInt = #line) {
    XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual(($0 as? VpEngineError)?.code, want, line: line) }
  }

  // MARK: Emergency numbers and the gate

  func testEmergencyIsRefusedFirstWhateverStateTheEngineIsIn() {
    host.isRunning = false
    host.domain = nil
    host.isRegistered = false
    host.microphoneGranted = false
    host.isSrtpOnly = false
    for number in ["000", "112", "106", "+61 000", "1831 000", "1832 112", "#31#106"] {
      assertThrows(.emergencyUseDialler) { _ = try calls.place(number: number, callerId: nil) }
      // Before the call id is even looked at.
      assertThrows(.emergencyUseDialler) { try calls.transferBlind("none", to: number) }
    }
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(kit.told, [])
    XCTAssertFalse(host.logs.contains { $0.contains("000") || $0.contains("112") }, "the number is not logged")
  }

  func testNoTransferOrRedirectToAnEmergencyNumber() {
    let leg = incomingUp()
    assertThrows(.emergencyUseDialler) { try calls.transferBlind("c1", to: "1831 000") }
    let second = incoming()
    assertThrows(.emergencyUseDialler) { try calls.toVoicemail("c2", voicemailUser: "112") }
    XCTAssertEqual(leg.did + second.did, [])
  }

  func testTheGateInOrder() {
    host.isRunning = false
    assertThrows(.notRegistered) { _ = try calls.place(number: "200", callerId: nil) }
    host.isRunning = true
    host.isRegistered = false
    host.microphoneGranted = false
    assertThrows(.notRegistered) { _ = try calls.place(number: "200", callerId: nil) }
    host.isRegistered = true
    assertThrows(.microphoneDenied) { _ = try calls.place(number: "200", callerId: nil) }
    host.microphoneGranted = true
    host.isSrtpOnly = false
    assertCode("invalid_state") { _ = try calls.place(number: "200", callerId: nil) }
    host.isSrtpOnly = true
    assertCode("invalid_state") { _ = try calls.place(number: "Mia", callerId: nil) }
    XCTAssertEqual(host.invites, [])
  }

  // MARK: Outgoing

  func testAnOutgoingCall() throws {
    let (leg, id) = try outgoing("03 5550 1234")
    XCTAssertEqual(host.invites, ["sip:0355501234@democo.sip.example.com"])
    XCTAssertEqual(host.order.prefix(3), ["emit dialling", "callkit outgoing c1 0355501234", "prepareAudio"])
    go(leg, .outgoingProgress, .outgoingRinging, .outgoingRinging, .connected, .streamsRunning)
    leg.ending = EngineCallEnding(logStatus: .success)
    go(leg, .end, .released)
    XCTAssertEqual(
      kit.told, ["outgoing \(id) 0355501234", "connecting \(id)", "connected \(id)", "ended \(id) remote"])
    XCTAssertEqual(host.events.map(\.state).last, .ended)
    XCTAssertEqual(host.events.last?.endReason, .remote)
    XCTAssertFalse(calls.hasLiveCall)
    XCTAssertNil(calls.state(of: id))
  }

  func testTheCallerIdGoesWithTheInvite() throws {
    _ = try calls.place(number: "200", callerId: "withheld")
    XCTAssertEqual(host.callerIds, ["withheld"])
  }

  func testFirstStateCalledBackFromInsideTheInvite() throws {
    let leg = EngineFakeLeg(incoming: false)
    host.onInvite = { [calls] in
      calls!.legChanged(leg, .outgoingInit)
      return leg
    }
    let id = try calls.place(number: "200", callerId: nil)
    XCTAssertEqual(id, "c1")
    XCTAssertEqual(Set(host.events.map(\.id)), ["c1"], "one call, not two")
    XCTAssertEqual(kit.told, ["outgoing c1 200"])
  }

  func testACallThatFailsInsideTheInviteIsStartedThenEndedForCallKit() throws {
    let leg = EngineFakeLeg(incoming: false)
    host.onInvite = { [calls] in
      calls!.legChanged(leg, .error)
      return leg
    }
    _ = try calls.place(number: "200", callerId: nil)
    XCTAssertEqual(kit.told, ["outgoing c1 200", "ended c1 failed"])
  }

  func testARefusedInviteIsAnError() throws {
    host.onInvite = { nil }
    let id = try calls.place(number: "200", callerId: nil)
    XCTAssertFalse(calls.hasLiveCall)
    XCTAssertEqual(kit.told, ["outgoing c1 200"], "CallKit hears it from the start that fails")
    XCTAssertEqual(host.events.last?.endReason, .failed)
    var code: String?
    calls.whenSent(id) { code = $0?.code }
    XCTAssertEqual(code, "invalid_state")
  }

  func testTheAppliedCallerIdIsTheFirstOneSaid() throws {
    let (leg, _) = try outgoing()
    go(leg, .outgoingRinging)
    XCTAssertNil(host.events.last?.callerApplied)
    leg.headers["X-VP-Caller-Applied"] = "withheld"
    go(leg, .connected)
    leg.headers["X-VP-Caller-Applied"] = "+61355501299"
    go(leg, .streamsRunning)
    XCTAssertEqual(host.events.last?.callerApplied, "withheld")
  }

  // MARK: Incoming

  func testAnIncomingCallWithItsHeaders() throws {
    let leg = EngineFakeLeg(incoming: true)
    leg.headers = [
      "X-VP-Called": "+61355501201;label=\"Sales\"", "X-VP-Also-Ringing": "\"Front desk\"", "X-VP-Repeat": "3",
      "X-VP-Last-Answered": "\"Mia\"",
    ]
    go(leg, .incomingReceived)
    XCTAssertEqual(kit.told, ["incoming c1 +61355501234 Mia Chen"])
    XCTAssertEqual(host.order, ["callArrived", "callkit incoming c1 +61355501234 Mia Chen", "emit incoming"])
    let call = try XCTUnwrap(host.events.last)
    XCTAssertEqual(call.called, "+61355501201;label=\"Sales\"", "raw")
    XCTAssertEqual(call.alsoRinging, "\"Front desk\"")
    XCTAssertEqual(call.repeatCount, "3")
    XCTAssertEqual(call.lastAnswered, "\"Mia\"")
    XCTAssertFalse(call.encrypted, "not before it connects")

    try calls.answer("c1")
    XCTAssertEqual(leg.did, ["accept"])
    XCTAssertTrue(host.order.contains("prepareAudio"))
    clock.advance(3)
    go(leg, .connected, .streamsRunning)
    let up = try XCTUnwrap(host.events.last)
    XCTAssertEqual(up.connectedAt, clock.now)
    XCTAssertTrue(up.encrypted)
    XCTAssertTrue(up.hdAudio)
    XCTAssertEqual(kit.told.last, "connected c1")
  }

  func testAWithheldCaller() {
    let leg = EngineFakeLeg(incoming: true)
    leg.remoteUser = " "
    leg.remoteName = ""
    go(leg, .incomingReceived)
    XCTAssertEqual(kit.told, ["incoming c1 anonymous -"])
    XCTAssertNil(host.events.last?.name)
  }

  func testAnswerIsRefusedWithoutTheMicrophoneAndTheCallStillRings() {
    let leg = incoming()
    host.microphoneGranted = false
    assertThrows(.microphoneDenied) { try calls.answer("c1") }
    XCTAssertEqual(leg.did, [])
    XCTAssertEqual(calls.state(of: "c1"), .incoming)
  }

  func testOnlyAnAnswerOnTheSystemsScreenLeavesAMicrophoneRequest() {
    _ = incoming()
    host.microphoneGranted = false
    assertThrows(.microphoneDenied) { try calls.answer("c1") }
    XCTAssertFalse(host.order.contains("answerNeededMicrophone"), "the app says so itself")
    assertThrows(.microphoneDenied) { try calls.answer("c1", fromSystem: true) }
    XCTAssertEqual(host.order.filter { $0 == "answerNeededMicrophone" }.count, 1)
  }

  func testAnsweredBeforeTheInviteCameWithTheMicrophoneOff() {
    host.microphoneGranted = false
    kit.onInvite = { [calls] in try? calls!.answer($0, fromSystem: true) }
    let leg = incoming()
    clock.advance(1)
    XCTAssertEqual(leg.did, [])
    XCTAssertTrue(host.order.contains("answerNeededMicrophone"))
  }

  func testAnsweredBeforeTheInviteCame() {
    // CallKit answers from inside incomingInvite, in liblinphone's callback.
    let leg = EngineFakeLeg(incoming: true)
    kit.onInvite = { [calls] in try? calls!.answer($0) }
    go(leg, .incomingReceived)
    XCTAssertEqual(leg.did, [], "not from inside the callback")
    clock.advance(0)
    XCTAssertEqual(leg.did, ["accept"])
  }

  func testAnAnswerThatFailsLateEndsTheCall() {
    let leg = EngineFakeLeg(incoming: true)
    leg.refuses = ["accept"]
    kit.onInvite = { [calls] in try? calls!.answer($0) }
    go(leg, .incomingReceived)
    clock.advance(0)
    XCTAssertEqual(leg.did, ["accept", "486"], "the user's other phones go on ringing")
  }

  func testALateCommandForACallThatEndedDoesNothing() {
    let leg = EngineFakeLeg(incoming: true)
    kit.onInvite = { [calls] in try? calls!.answer($0) }
    go(leg, .incomingReceived, .end)
    clock.advance(0)
    XCTAssertEqual(leg.did, [])
  }

  func testDeclineIs486AndVoicemailIs302() throws {
    let a = incoming()
    try calls.decline("c1")
    go(a, .end)
    let b = incoming()
    try calls.toVoicemail("c2", voicemailUser: "*97")
    go(b, .end)
    XCTAssertEqual(a.did, ["486"])
    XCTAssertEqual(b.did, ["302 sip:*97@democo.sip.example.com"])
    XCTAssertEqual(host.events.compactMap(\.endReason), [.declined, .toVoicemail])
  }

  func testAnsweredElsewhere() {
    let leg = incoming()
    leg.ending = EngineCallEnding(proto: "SIP", protocolCode: 200)
    go(leg, .end)
    XCTAssertEqual(kit.told.last, "ended c1 answeredElsewhere")
  }

  func testOnlyARingingCallCanBeAnsweredDeclinedOrSentToVoicemail() {
    _ = incomingUp()
    assertCode("invalid_state") { try calls.answer("c1") }
    assertCode("invalid_state") { try calls.decline("c1") }
    assertCode("invalid_state") { try calls.toVoicemail("c1", voicemailUser: "*97") }
    assertThrows(.noSuchCall("x")) { try calls.answer("x") }
  }

  // MARK: In a call

  func testHoldAndResume() throws {
    let leg = incomingUp()
    try calls.hold("c1")
    go(leg, .pausing, .paused)
    try calls.hold("c1")
    try calls.setHeld("c1", true)
    try calls.resume("c1")
    go(leg, .resuming, .streamsRunning)
    try calls.setHeld("c1", false)
    XCTAssertEqual(leg.did, ["pause", "resume"], "each once, however often it is asked for")
    XCTAssertEqual(kit.told.suffix(2), ["held c1 true", "held c1 false"])
    assertCode("invalid_state") { try calls.resume("c1") }
  }

  func testTheFarEndsHoldIsNotOurs() {
    let leg = incomingUp()
    go(leg, .pausedByRemote)
    XCTAssertEqual(host.events.last?.state, .heldByRemote)
    XCTAssertFalse(kit.told.contains { $0.hasPrefix("held") })
  }

  func testMuteIsOneForAllCallsAndTheNextCallStartsUnmuted() throws {
    let leg = incomingUp()
    host.events = []
    try calls.setMuted(true)
    XCTAssertEqual(host.events.map(\.muted), [true])
    XCTAssertTrue(host.order.contains("muted true"))
    go(leg, .end)
    XCTAssertFalse(host.isMuted)
    XCTAssertTrue(host.order.contains("muted false"))
  }

  func testDtmf() throws {
    let leg = incomingUp()
    try calls.sendDtmf("c1", "12a#")
    clock.advance(1)
    XCTAssertEqual(leg.did, ["dtmf 1", "dtmf 2", "dtmf A", "dtmf #"])
    assertCode("invalid_state") { try calls.sendDtmf("c1", "x") }
    go(leg, .paused)
    assertCode("invalid_state") { try calls.sendDtmf("c1", "1") }
  }

  func testHangUpTwiceIsFine() throws {
    let leg = incomingUp()
    leg.refuses = ["terminate"]
    try calls.hangUp("c1")
    leg.refuses = []
    try calls.hangUp("c1")
    go(leg, .end)
    try calls.hangUp("c1")
    XCTAssertEqual(leg.did, ["terminate", "terminate"])
    XCTAssertEqual(host.events.last?.endReason, .local)
  }

  func testANewNameAfterATransferReachesCallKit() {
    let leg = incomingUp()
    leg.remoteUser = "201"
    leg.remoteName = "Front desk"
    go(leg, .updatedByRemote, .streamsRunning)
    XCTAssertEqual(kit.told.last, "updated c1 201 Front desk")
  }

  // MARK: Transfer and merge

  func testBlindTransfer() throws {
    let leg = incomingUp()
    try calls.transferBlind("c1", to: "201")
    XCTAssertEqual(leg.did, ["refer sip:201@democo.sip.example.com"])
    go(leg, .end)
    XCTAssertEqual(host.events.last?.endReason, .local)
  }

  func testABlindTransferThatIsRefusedLeavesTheCallAsItWas() {
    let leg = incomingUp()
    leg.refuses = ["refer"]
    assertCode("invalid_state") { try calls.transferBlind("c1", to: "201") }
    go(leg, .end)
    XCTAssertEqual(host.events.last?.endReason, .remote)
  }

  func testABlindTransferTheFarEndRefusesIsSaidOnceAndNotAfterTheCall() throws {
    let leg = incomingUp()
    try calls.transferBlind("c1", to: "201")
    calls.transferChanged(leg, .error)
    XCTAssertEqual(host.failures, ["c1 transfer"])
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    go(leg, .end)
    calls.transferChanged(leg, .error)
    XCTAssertEqual(host.failures, ["c1 transfer"])
  }

  func testAttendedTransferAndItsFailure() throws {
    let held = incomingUp()
    go(held, .paused)
    let (consult, id) = try outgoing("201")
    assertCode("invalid_state") { try calls.transferAttended("c1", consultCallId: id) }
    go(consult, .connected, .streamsRunning)
    assertCode("invalid_state") { try calls.transferAttended("c1", consultCallId: "c1") }
    try calls.transferAttended("c1", consultCallId: id)
    XCTAssertEqual(held.did, ["replaces"])
    XCTAssertEqual(calls.state(of: "c1"), .transferring)
    go(held, .paused)
    XCTAssertEqual(calls.state(of: "c1"), .transferring, "until it ends or fails")
    calls.transferChanged(held, .error)
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertEqual(kit.told.filter { $0.hasPrefix("held") }, ["held c1 true"], "on hold all along")
    XCTAssertEqual(host.failures, ["c1 transfer"], "the user hears of it")
  }

  func testMergeTellsCallKitBeforeLiblinphone() throws {
    let a = incomingUp()
    go(a, .paused)
    _ = incomingUp()
    host.mergeRefused = true
    assertCode("invalid_state") { try calls.merge("c1", "c2") }
    host.mergeRefused = false
    host.order = []
    try calls.merge("c1", "c2")
    XCTAssertEqual(Array(host.order.prefix(2)), ["merging c1 c2", "merge"])
    assertCode("invalid_state") { try calls.merge("c1", "c1") }
  }

  // MARK: SRTP (APP13)

  func testPlainMediaEndsTheCallAndIsNeverShown() {
    for (state, posted) in [(LpCallState.streamsRunning, false), (.pausedByRemote, false), (.outgoingEarlyMedia, true)] {
      let leg = EngineFakeLeg(incoming: false)
      host.onInvite = { leg }
      let id = try! calls.place(number: "200", callerId: nil)
      leg.encryption = .none
      host.events = []
      go(leg, state)
      XCTAssertEqual(host.events.isEmpty, !posted, "\(state)")
      if posted {
        XCTAssertEqual(leg.did, [], "judged after the callback")
        clock.advance(0)
      }
      XCTAssertEqual(leg.did, ["terminate"], "\(state)")
      go(leg, .end)
      XCTAssertEqual(host.events.last?.endReason, .failed)
      XCTAssertNil(host.events.last?.callerApplied)
      XCTAssertEqual(calls.state(of: id), .ended)
    }
  }

  /// What the first real call showed: SDES reads None in liblinphone's Connected.
  func testAGoodCallIsNeverShownAsUnencrypted() throws {
    let (leg, id) = try outgoing()
    go(leg, .outgoingProgress, .outgoingRinging)
    host.events = []
    leg.encryption = .none
    go(leg, .connected)
    XCTAssertEqual(host.events, [], "the app waits for the media")
    XCTAssertEqual(kit.told.last, "connected \(id)", "CallKit doesn't")
    try calls.setMuted(true)
    XCTAssertEqual(host.events, [])
    XCTAssertEqual(calls.state(of: id), .connected)
    let answered = clock.now
    leg.encryption = .srtp
    go(leg, .streamsRunning)
    XCTAssertEqual(host.events.map(\.encrypted), [true])
    XCTAssertEqual(host.events.last?.connectedAt, answered)
    clock.advance(5)
    XCTAssertEqual(host.events.count, 1)
  }

  func testTheWaitForMediaNeverHoldsUpAnEnd() throws {
    let leg = incoming()
    host.events = []
    leg.encryption = .none
    go(leg, .connected, .streamsRunning)
    XCTAssertEqual(leg.did, ["terminate"], "no SRTP: ended at once")
    go(leg, .end)
    XCTAssertEqual(host.events.map(\.state), [.ended])
    XCTAssertEqual(host.events.last?.endReason, .failed)

    let second = incoming()
    host.events = []
    second.encryption = .none
    go(second, .connected, .end)
    XCTAssertEqual(host.events.map(\.state), [.ended])
  }

  func testAConnectedCallWithNoMediaYetIsShownAfterASecond() {
    let leg = incoming()
    host.events = []
    leg.encryption = .none
    go(leg, .connected)
    clock.advance(1)
    XCTAssertEqual(host.events.map(\.state), [.connected])
    XCTAssertEqual(host.events.last?.encrypted, false)
  }

  func testOurOwnHoldIsCheckedToo() throws {
    let leg = incomingUp()
    try calls.hold("c1")
    leg.encryption = .none
    go(leg, .pausing)
    XCTAssertEqual(leg.did, ["pause"], "judged once it is paused")
    go(leg, .paused)
    XCTAssertEqual(leg.did, ["pause", "terminate"])
    go(leg, .end)
    XCTAssertEqual(host.events.last?.endReason, .failed)
  }

  /// A normal hold has no audio on it from us (EngineHold), and with both ends on
  /// hold no stream at all. liblinphone goes by the negotiated SDP in both
  /// (updateCurrentParams in media-session.cpp), so both read as SRTP.
  func testAnOrdinaryHoldIsNeverEnded() throws {
    let leg = incomingUp()
    try calls.hold("c1")
    go(leg, .pausing, .paused)
    go(leg, .updatedByRemote, .paused)
    clock.advance(3600)
    XCTAssertEqual(leg.did, ["pause"])
    try calls.resume("c1")
    go(leg, .resuming, .streamsRunning)
    XCTAssertEqual(leg.did, ["pause", "resume"])
    XCTAssertEqual(calls.state(of: "c1"), .connected)
  }

  // MARK: The call log

  private func logged(_ part: String) -> [String] { host.logs.filter { $0.contains(part) } }

  func testTheLogHasEachCallsEncryptionAndSuite() throws {
    let leg = incoming()
    leg.srtpSuite = nil
    go(leg, .connected, .streamsRunning)
    XCTAssertEqual(logged("media encryption"), ["ENGINE call c1 streamsRunning media encryption SRTP"], "as on Android")
    // liblinphone hears of the suite a moment later.
    leg.srtpSuite = EngineSrtp.name(ofSuite: 0)
    clock.advance(1)
    XCTAssertEqual(logged("media encryption").last, "ENGINE call c1 media encryption SRTP, AES_CM_128_HMAC_SHA1_80")
    try calls.hold("c1")
    go(leg, .pausing, .paused)
    XCTAssertEqual(
      logged("media encryption").last, "ENGINE call c1 paused media encryption SRTP, AES_CM_128_HMAC_SHA1_80")
    clock.advance(60)
    XCTAssertEqual(logged("media encryption").count, 3)
    for line in host.logs { XCTAssertEqual(LogScrubber().scrub(line), line, "nothing in it is a secret") }
  }

  func testTheLogSaysNoneForPlainMedia() throws {
    let (leg, _) = try outgoing()
    leg.encryption = .none
    leg.srtpSuite = nil
    go(leg, .outgoingEarlyMedia)
    XCTAssertEqual(logged("media encryption"), [], "it always reads as none here")
    clock.advance(0)
    XCTAssertEqual(logged("media encryption none").count, 1)
  }

  func testTheLogSaysHowACallEnded() throws {
    let endings: [(EngineCallEnding, String)] = [
      (EngineCallEnding(), "remote (by the far end, with no reason given)"),
      (EngineCallEnding(reason: .notAcceptable, proto: "SIP", protocolCode: 488), "failed (SIP 488, notAcceptable)"),
      (EngineCallEnding(reason: .declined, proto: "SIP", protocolCode: 603), "declined (SIP 603, declined)"),
      (EngineCallEnding(reason: .ioError), "failed (no code, ioError)"),
    ]
    for (ending, want) in endings {
      let leg = incoming()
      leg.ending = ending
      go(leg, .end)
      XCTAssertEqual(logged(" ended ").last.map { $0.components(separatedBy: " ended ")[1] }, want)
    }
    _ = incoming()
    let id = host.events.last!.id
    try calls.decline(id)
    XCTAssertEqual(EngineCalls.why(.decline, EngineCallEnding()), "asked for on this phone")
  }

  func testEarlyMediaThatTurnsOutToBeSrtpIsKept() throws {
    let (leg, id) = try outgoing()
    leg.encryption = .none
    go(leg, .outgoingEarlyMedia)
    leg.encryption = .srtp
    clock.advance(0)
    XCTAssertEqual(leg.did, [])
    XCTAssertEqual(calls.state(of: id), .ringing)
  }

  func testARefusedTerminateEndsEveryCallThenRetriesEverySecond() {
    let other = incomingUp()
    let leg = incoming()
    leg.encryption = .dtls
    leg.refuses = ["terminate"]
    host.terminateAllRefused = true
    go(leg, .connected, .streamsRunning)
    XCTAssertEqual(leg.did, ["terminate"])
    XCTAssertEqual(host.order.filter { $0 == "terminateAll" }.count, 1)
    clock.advance(1)
    XCTAssertEqual(leg.did, ["terminate", "terminate"])
    leg.refuses = []
    clock.advance(1)
    XCTAssertEqual(leg.did.count, 3)
    go(leg, .end)
    clock.advance(10)
    XCTAssertEqual(leg.did.count, 3, "ended: no more tries")
    go(other, .end)
    XCTAssertEqual(host.events.last?.endReason, .failed, "taken down with it")
  }

  // MARK: The engine stops

  func testStoppingEndsEveryCallForTheAppAndCallKit() throws {
    _ = incomingUp()
    _ = incoming()
    calls.engineStopped()
    XCTAssertEqual(kit.told.suffix(2), ["ended c1 local", "ended c2 local"])
    XCTAssertEqual(host.events.suffix(2).map(\.state), [.ended, .ended])
    XCTAssertFalse(calls.hasLiveCall)
  }

  func testSyncRepeatsLiveCallsOnly() {
    let a = incomingUp()
    _ = incoming()
    go(a, .end)
    host.events = []
    calls.sync()
    XCTAssertEqual(host.events.map(\.id), ["c2"])
  }

  func testCallIds() {
    let id = EngineCalls.randomId()
    XCTAssertNotNil(id.range(of: "^call-[0-9a-f]{16}$", options: .regularExpression))
    XCTAssertNotEqual(id, EngineCalls.randomId())
  }
}
