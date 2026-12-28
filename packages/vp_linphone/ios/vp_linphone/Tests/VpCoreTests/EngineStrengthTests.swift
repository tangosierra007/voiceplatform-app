import XCTest

@testable import VpCore

/// Cases that tool/ios/mutate.py showed no other test would notice going wrong.
@MainActor final class EngineStrengthTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    kit.host = host
    calls = make(clock)
  }

  private func make(_ scheduler: any VpScheduling) -> EngineCalls {
    var n = 0
    let calls = EngineCalls(
      host: host, scheduler: scheduler, clock: { [clock] in clock!.now },
      newId: {
        n += 1
        return "c\(n)"
      })
    calls.reporting = kit
    kit.calls = calls
    return calls
  }

  /// liblinphone's state callback, and then its next turn.
  private func go(_ leg: EngineFakeLeg, _ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
      clock.advance(0)
    }
  }

  private func up() -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived, .connected, .streamsRunning)
    leg.onState = { [unowned self, unowned leg] in calls.legChanged(leg, $0) }
    leg.forget()
    return leg
  }

  private func onHold(_ id: String) throws -> EngineFakeLeg {
    let leg = up()
    try calls.hold(id)
    go(leg, .paused)
    return leg
  }

  /// c1, on hold when it was merged and not back yet, and c2.
  private func merged() throws -> (EngineFakeLeg, EngineFakeLeg) {
    let a = try onHold("c1")
    let b = up()
    try calls.merge("c1", "c2")
    XCTAssertEqual(a.merged, .joined)
    a.forget()
    return (a, b)
  }

  private func count(_ what: String, _ leg: EngineFakeLeg) -> Int { leg.did.filter { $0 == what }.count }

  // MARK: Media security

  func testASuitesNameIsLiblinphonesOwn() {
    // SrtpSuite in LinphoneWrapper.swift.
    let names = [
      "AES_CM_128_HMAC_SHA1_80", "AES_CM_128_HMAC_SHA1_32", "AES_192_CM_HMAC_SHA1_80", "AES_192_CM_HMAC_SHA1_32",
      "AES_256_CM_HMAC_SHA1_80", "AES_256_CM_HMAC_SHA1_32", "AEAD_AES_128_GCM", "AEAD_AES_256_GCM",
    ]
    for (raw, name) in names.enumerated() { XCTAssertEqual(EngineSrtp.name(ofSuite: raw), name) }
    for raw in [-1, 8, 255] { XCTAssertNil(EngineSrtp.name(ofSuite: raw), "\(raw)") }
  }

  func testNoAnswerOnACoreThatIsNotSrtpOnly() {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived)
    host.isSrtpOnly = false
    XCTAssertThrowsError(try calls.answer("c1"))
    clock.advance(60)
    XCTAssertEqual(leg.did, [])
  }

  func testACallShowsAsEncryptedOnlyIfItsSignallingIsToo() {
    host.signallingIsTls = false
    let leg = up()
    XCTAssertEqual(host.events.last?.encrypted, false)
    host.signallingIsTls = true
    calls.sync()
    XCTAssertEqual(host.events.last?.encrypted, true)
    _ = leg
  }

  func testAGoodCallShowsAsConnectedAtOnce() {
    let leg = EngineFakeLeg(incoming: true)
    calls.legChanged(leg, .incomingReceived)
    leg.state = .connected
    calls.legChanged(leg, .connected)
    XCTAssertEqual(host.events.last?.state, .connected)
  }

  /// liblinphone has ended it, and its callback is still to come.
  func testAPlainCallLiblinphoneHasEndedIsNotEndedAgain() {
    let leg = EngineFakeLeg(incoming: true)
    leg.encryption = .none
    go(leg, .incomingReceived, .connected, .streamsRunning)
    XCTAssertEqual(leg.did, ["terminate"])
    leg.state = .end
    clock.advance(60)
    XCTAssertEqual(leg.did, ["terminate"])
    XCTAssertFalse(host.order.contains("terminateAll"))
  }

  func testTheLogSaysWhatARefusedEndCameTo() {
    for (refused, words) in [(false, "allTerminated"), (true, "failed")] {
      host.logs = []
      host.terminateAllRefused = refused
      let leg = EngineFakeLeg(incoming: true)
      leg.encryption = .none
      leg.refuses = ["terminate"]
      go(leg, .incomingReceived, .connected, .streamsRunning)
      XCTAssertEqual(host.logs.filter { $0.contains("terminate refused") }.count, 1)
      XCTAssertTrue(host.logs.contains { $0.contains("terminate refused: \(words)") }, words)
      go(leg, .end, .released)
    }
  }

  // MARK: What waits is dropped for the phone's dialler

  func testADroppedTransferLeavesTheCallOnHold() throws {
    let a = up()
    try calls.hold("c1")
    _ = up()
    try calls.transferAttended("c1", consultCallId: "c2")
    XCTAssertEqual(calls.state(of: "c1"), .transferring)
    calls.cancelWaiting()
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    go(a, .paused)
    clock.advance(60)
    XCTAssertEqual(a.did, ["pause"])
    XCTAssertEqual(host.failures, [], "the user went on to something else")
  }

  // MARK: The registration

  func testTheRegistrationsOwnWords() {
    func now(_ s: LpRegistrationState) -> EngineRegistrationEvent {
      EngineRegistration.current(hasAccount: true, state: s, reachable: true, linkOpen: true, last: nil)
    }
    XCTAssertEqual(now(.failed), EngineRegistrationEvent(.failed, failure: .unknown))
    XCTAssertEqual(now(.cleared), EngineRegistrationEvent(.cleared))
    XCTAssertEqual(EngineRegistrationEvent.offline, EngineRegistrationEvent(.failed, failure: .network))
    XCTAssertTrue(EngineRegistration.canRetry(.tls))
    XCTAssertTrue(EngineRegistration.canRetry(.unknown))
    XCTAssertFalse(EngineRegistration.canRetry(nil))
  }

  func testAnAccountRegisteredWithoutPushGetsNoToken() {
    let whole = EngineAccountRecord(
      authUsername: "u", password: "p", domain: "democo.sip.example.com", outboundProxy: "x", displayName: "",
      expiresSeconds: 600, instanceId: "urn:uuid:x", pushProvider: "apns", pushPrid: "aa", pushParam: "p")
    XCTAssertEqual(whole.withPushToken("bb")?.pushPrid, "bb")
    var noProvider = whole
    noProvider.pushProvider = nil
    var noParam = whole
    noParam.pushParam = nil
    XCTAssertNil(noProvider.withPushToken("bb"))
    XCTAssertNil(noParam.withPushToken("bb"))
  }

  func testRegisteredTwiceAsksCallKitOnce() throws {
    kit.accepts = false
    host.isRegistered = false
    host.registrationMayCome = true
    _ = try calls.place(number: "201", callerId: nil, waits: true)
    host.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
    calls.registrationChanged(.ok, canRetry: false)
    clock.advance(0)
    XCTAssertEqual(kit.told, ["outgoing c1 201"])
  }

  /// Runs what was asked for last first, as the main queue may after a sleep.
  private final class LastFirst: VpScheduling {
    var tasks: [(id: Int, work: @MainActor () -> Void)] = []
    private var next = 0
    func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
      next += 1
      let id = next
      tasks.append((id, work))
      return { [weak self] in self?.tasks.removeAll { $0.id == id } }
    }
    func runLast() { tasks.popLast()?.work() }
  }

  func testACallThatWaitedThroughASleepIsNotPlacedByTheRegistration() throws {
    let queue = LastFirst()
    calls = make(queue)
    host.isRegistered = false
    host.registrationMayCome = true
    _ = try calls.place(number: "201", callerId: nil, waits: true)
    clock.advance(600)
    host.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
    queue.runLast()
    XCTAssertEqual(kit.told, [])
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(host.events.last?.endReason, .networkLost)
  }

  func testARefusalIsOneWhateverItsPhraseSays() {
    func failure(_ code: Int) -> VpRegistrationFailure {
      Mapping.registrationFailure(code: code, reason: .none, phrase: "TLS certificate handshake")
    }
    XCTAssertEqual(failure(401), .badCredentials)
    XCTAssertEqual(failure(403), .forbidden)
    XCTAssertEqual(failure(0), .tls)
  }

  func testARefusedPasswordIsSaidAsOne() {
    for (code, failure) in [(401, VpRegistrationFailure.badCredentials), (407, .badCredentials), (404, .forbidden)] {
      let event = EngineRegistration.event(.failed, code: code, reason: .none, phrase: nil, linkOpen: true)
      XCTAssertEqual(event?.failure, failure, "\(code)")
    }
  }

  // MARK: Sound

  func testTheRouteShownIsAlwaysOneThatCanBeChosen() {
    // The receiver is still reported for a moment after headphones go in.
    let state = EngineAudio.state(
      outputs: [.builtInReceiver], inputs: [.builtInMic, .headsetMic], hasReceiver: true, active: true)
    XCTAssertEqual(state, EngineAudioState(route: .speaker, available: [.speaker, .wiredHeadset]))
  }

  func testNoiseIsNotTheFirstSound() {
    var watch = EngineAudioWatch()
    XCTAssertEqual(watch.tick(now: 0, call: "c1", playLevel: -70).count, 1, "the stream, and no sound")
    XCTAssertEqual(watch.tick(now: 1, call: "c1", playLevel: -50).count, 1)
  }

  // MARK: CallKit first

  func testCallKitCannotStartACallItWasNotAskedFor() throws {
    host.isRegistered = false
    host.registrationMayCome = true
    let id = try calls.place(number: "201", callerId: nil, waits: true)
    host.isRegistered = true
    XCTAssertThrowsError(try calls.startCall(id)) { XCTAssertEqual($0 as? VpEngineError, .noSuchCall(id)) }
    XCTAssertEqual(host.invites, [])
    XCTAssertTrue(calls.hasLiveCall)
  }

  func testCallKitsRefusalIsForOneCallOnly() throws {
    kit.accepts = false
    let id = try calls.place(number: "201", callerId: nil)
    calls.startRefused("another")
    XCTAssertTrue(calls.hasLiveCall)
    calls.startRefused(id)
    XCTAssertFalse(calls.hasLiveCall)
  }

  // MARK: An answer that waits

  /// c1, which liblinphone is changing, and c2, which rings and whose answer waits.
  private func answerWaits() throws -> (EngineFakeLeg, EngineFakeLeg) {
    let a = up()
    go(a, .updatedByRemote)
    let b = EngineFakeLeg(incoming: true)
    go(b, .incomingReceived)
    host.order = []
    try calls.answer("c2")
    clock.advance(0)
    XCTAssertEqual(b.did, [])
    return (a, b)
  }

  func testAnswerTappedTwiceAnswersOnce() throws {
    let (a, b) = try answerWaits()
    a.state = .streamsRunning
    try calls.answer("c2")
    XCTAssertEqual(host.order.filter { $0 == "prepareAudio" }.count, 1)
    go(a, .streamsRunning)
    clock.advance(60)
    XCTAssertEqual(b.did, ["accept"])
  }

  func testACallRefusedAfterItsAnswerWaitedIsNotAnswered() throws {
    let (a, b) = try answerWaits()
    try calls.decline("c2")
    go(a, .streamsRunning)
    clock.advance(60)
    XCTAssertEqual(b.did, ["486"])
  }

  func testACallSentToVoicemailAfterItsAnswerWaitedIsNotAnswered() throws {
    let (a, b) = try answerWaits()
    try calls.toVoicemail("c2", voicemailUser: "*97")
    go(a, .streamsRunning)
    clock.advance(60)
    XCTAssertEqual(b.did, ["302 sip:*97@democo.sip.example.com"])
  }

  // MARK: Calls nobody asked for

  func testAnUnaskedCallAfterOneOfOursIsStillEnded() throws {
    let ours = EngineFakeLeg(incoming: false)
    host.onInvite = { ours }
    _ = try calls.place(number: "201", callerId: nil)
    go(ours, .outgoingProgress, .outgoingRinging, .connected, .streamsRunning)
    let other = EngineFakeLeg(incoming: false)
    go(other, .outgoingInit)
    XCTAssertEqual(other.did, ["terminate"])
    XCTAssertEqual(other.disarmed, 1)
    other.state = .connected
    calls.legChanged(other, .connected)
    XCTAssertEqual(calls.connected.map(\.id), ["c1"], "and it is never one of the app's")
  }

  // MARK: Transfer and merge

  func testACallThatOnlyRingsHereIsNotTransferred() {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived)
    XCTAssertThrowsError(try calls.transferBlind("c1", to: "201"))
    XCTAssertEqual(leg.did, [])
  }

  func testAnAttendedTransferRefusedAtOnceLeavesTheCallOnHold() throws {
    let a = try onHold("c1")
    _ = up()
    a.refuses = ["replaces"]
    XCTAssertThrowsError(try calls.transferAttended("c1", consultCallId: "c2"))
    go(a, .paused)
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
  }

  func testATransfersProgressIsNoFailureAndItsFailureLasts() throws {
    let a = try onHold("c1")
    _ = up()
    try calls.transferAttended("c1", consultCallId: "c2")
    for state in [LpCallState.outgoingProgress, .outgoingRinging, .connected] { calls.transferChanged(a, state) }
    XCTAssertEqual(host.failures, [])
    XCTAssertEqual(calls.state(of: "c1"), .transferring)
    calls.transferChanged(a, .error)
    go(a, .paused)
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe, "not transferring again")
  }

  func testATransferAskedForInsideACallbackWaitsForItsEnd() {
    let a = up()
    kit.onInvite = { [unowned self] _ in try? calls.transferBlind("c1", to: "201") }
    let b = EngineFakeLeg(incoming: true)
    calls.legChanged(b, .incomingReceived)
    XCTAssertEqual(a.did, [])
    clock.advance(0)
    XCTAssertEqual(a.did, ["refer sip:201@democo.sip.example.com"])
  }

  func testAHangUpWhileATransferWaitsIsNoFailure() throws {
    let a = up()
    try calls.hold("c1")
    _ = up()
    try calls.transferAttended("c1", consultCallId: "c2")
    try calls.hangUp("c1")
    go(a, .end)
    XCTAssertEqual(host.failures, [])
  }

  func testAMergeWithACallThatRingsIsRefusedAtTheTap() throws {
    _ = up()
    try calls.hold("c1")
    let b = EngineFakeLeg(incoming: true)
    go(b, .incomingReceived)
    XCTAssertThrowsError(try calls.merge("c1", "c2"))
  }

  func testARefusedMergeLeavesTheHeldCallOnHold() throws {
    let a = try onHold("c1")
    _ = up()
    host.mergeRefused = true
    kit.told = []
    XCTAssertThrowsError(try calls.merge("c1", "c2"))
    XCTAssertTrue(a.microphoneMuted)
    XCTAssertEqual(kit.told, ["merge failed c1 c2", "held c1 true"], "CallKit may show both live")
  }

  /// A third call that liblinphone won't add. After it Hold, the end of one call and
  /// the next merge do what they do without it.
  func testARefusedMergeChangesNothingForWhatComesAfterIt() throws {
    let without = try afterAThirdCall(refused: 0)
    XCTAssertEqual(try afterAThirdCall(refused: 1), without)
    XCTAssertEqual(try afterAThirdCall(refused: 2), without)
  }

  /// c1 and c2 are merged and live, and c3 is on hold. What liblinphone, CallKit and
  /// the app are told after so many refused merges with c3.
  private func afterAThirdCall(refused: Int) throws -> [[String]] {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    kit.host = host
    calls = make(clock)
    let (a, b) = try merged()
    go(a, .resuming, .streamsRunning)
    let c = EngineFakeLeg(incoming: true)
    go(c, .incomingReceived)
    a.conference?.isIn = false
    go(c, .connected, .streamsRunning)
    c.onState = { [unowned self, unowned c] in calls.legChanged(c, $0) }
    try calls.hold("c3")
    go(c, .paused)
    try calls.resume("c1")
    let states = { [unowned self] in ["c1", "c2", "c3"].map { calls.state(of: $0) } }
    for _ in 0..<refused {
      host.mergeRefused = true
      XCTAssertThrowsError(try calls.merge("c1", "c3"))
      // Its next turn. Without it, what a refused merge does there hides the rest.
      clock.advance(0)
      XCTAssertEqual(states(), [.connected, .connected, .heldByMe], "\(refused)")
    }
    host.mergeRefused = false
    for leg in [a, b, c] { leg.forget() }
    (host.order, host.events, host.failures, kit.told) = ([], [], [], [])

    try calls.hold("c1")
    XCTAssertEqual(states(), [.heldByMe, .heldByMe, .heldByMe], "\(refused)")
    XCTAssertEqual(host.order.filter { $0 == "leaveMerge" }.count, 1, "\(refused)")

    // liblinphone takes the one that is left out of the conference.
    (a.conference, b.conference) = (nil, nil)
    go(b, .end)
    XCTAssertEqual(a.did, ["pause"], "on hold by itself now, or it goes live (\(refused))")
    XCTAssertTrue(a.microphoneMuted, "\(refused)")
    go(a, .paused)
    XCTAssertEqual(states(), [.heldByMe, .ended, .heldByMe], "\(refused)")

    try calls.merge("c1", "c3")
    XCTAssertEqual(host.order.filter { $0.hasPrefix("merg") }, ["merging c1 c3", "merge"], "\(refused)")
    go(a, .resuming, .streamsRunning)
    go(c, .resuming, .streamsRunning)
    XCTAssertEqual(states(), [.connected, .ended, .connected], "\(refused)")
    XCTAssertFalse(a.microphoneMuted || c.microphoneMuted, "\(refused)")

    (a.conference, c.conference) = (nil, nil)
    go(c, .end)
    clock.advance(60)
    XCTAssertEqual(states(), [.connected, .ended, .ended], "live before, and live after (\(refused))")
    XCTAssertEqual(a.did, ["pause"], "\(refused)")
    XCTAssertEqual(host.failures, [], "\(refused)")
    return [host.order, kit.told, host.events.map { "\($0.id) \($0.state) \($0.merged)" }, a.did, b.did, c.did]
  }

  /// One id in 16 starts with a zero, so a few would not show a missing one.
  func testEveryCallIdHasItsFullLength() {
    for _ in 0..<1000 { XCTAssertEqual(EngineCalls.randomId().count, 21) }
  }

  // MARK: Ends, and what the far end sends

  func testACallEndedWithTheAppIsOurOwn() {
    let leg = up()
    calls.endAll()
    go(leg, .end)
    XCTAssertEqual(host.events.last?.endReason, .local)
  }

  func testACallEndsOnce() {
    let leg = up()
    kit.told = []
    go(leg, .error, .end)
    XCTAssertEqual(kit.told, ["ended c1 failed"])
    go(leg, .streamsRunning)
    XCTAssertEqual(calls.state(of: "c1"), .ended)
  }

  func testACallsTimeRunsFromItsAnswer() {
    let answered = clock.now
    let leg = up()
    clock.advance(60)
    go(leg, .updatedByRemote, .streamsRunning)
    XCTAssertEqual(host.events.last?.connectedAt, answered)
  }

  func testARefusalThatFailsAfterTheCallbackIsSentOnceMore() {
    kit.onInvite = { [unowned self] in try? calls.decline($0) }
    let leg = EngineFakeLeg(incoming: true)
    leg.refuses = ["486"]
    go(leg, .incomingReceived)
    XCTAssertEqual(leg.did, ["486"])
    leg.refuses = []
    clock.advance(1)
    XCTAssertEqual(leg.did, ["486", "486"], "never 603, which stops the user's other phones")
  }

  func testTheAppliedCallerIdIsTheFirstThatSaysSomethingAndShort() throws {
    let leg = EngineFakeLeg(incoming: false)
    host.onInvite = { leg }
    _ = try calls.place(number: "201", callerId: nil)
    leg.headers["X-VP-Caller-Applied"] = "  "
    go(leg, .outgoingProgress, .outgoingRinging)
    XCTAssertNil(host.events.last?.callerApplied)
    leg.headers["X-VP-Caller-Applied"] = String(repeating: "x", count: 500)
    go(leg, .connected)
    XCTAssertEqual(host.events.last?.callerApplied?.count, 32)
  }

  // MARK: The app must be updated

  func testAnOldPushIsNotForANewRefusedCall() {
    calls.refuseNewCalls(true)
    calls.pushArrived()
    clock.advance(60)
    go(EngineFakeLeg(incoming: true), .incomingReceived)
    XCTAssertEqual(kit.told, [])
  }

  func testCallsTakenAgainForgetsThePushes() {
    calls.refuseNewCalls(true)
    calls.pushArrived()
    calls.refuseNewCalls(false)
    calls.refuseNewCalls(true)
    go(EngineFakeLeg(incoming: true), .incomingReceived)
    XCTAssertEqual(kit.told, [])
  }

  func testAHeaderCutInTheMiddleOfAQuoteIsNoHeader() {
    XCTAssertNotNil(EngineLineCalled("+61355501201;x=\"y\""))
    XCTAssertNil(EngineLineCalled("+61355501201;x=\"y"))
  }

  // MARK: What waits for Flutter

  func testARepeatedNoticeIsKnownAfterOthers() {
    let inbox = EngineInbox()
    func isNew(_ id: String) -> Bool { inbox.isNew(EngineNotice(type: .message, pushId: id, sentAt: nil)) }
    XCTAssertTrue(isNew("p1"))
    XCTAssertTrue(isNew("p2"))
    XCTAssertFalse(isNew("p1"))
  }

  func testAnotherCallsEndLeavesTheScreenRequest() {
    let inbox = EngineInbox()
    inbox.keep(EngineUiRequest(callId: "c1"))
    inbox.callEnded("c2")
    XCTAssertEqual(inbox.takeUiRequest(), EngineUiRequest(callId: "c1"))
  }

  // MARK: Hold

  func testTheHoldPlanEndsWithItsAnswer() {
    var plan = EngineHoldPlan()
    plan.ask(true)
    XCTAssertFalse(plan.isIdle, "asked for, and not answered")
    plan.want(true)
    XCTAssertEqual(plan.next(in: .streamsRunning), .refused(hold: true, stillWanted: true))
    XCTAssertEqual(plan.next(in: .streamsRunning), .nothing, "refused once is enough")
    plan.want(true)
    XCTAssertEqual(plan.next(in: .paused), .nothing)
    XCTAssertTrue(plan.isIdle)
  }

  private final class StuckPlayFile: EngineHoldSettings {
    var holdMusicFile: String?
    var playFile: String? {
      get { "/bundle/x.wav" }
      set {}
    }
  }

  func testAFileThatIsStillPlayedIsNoticed() { XCTAssertFalse(EngineHold.silence(StuckPlayFile())) }

  func testACallThatIsNotUpCannotBeHeld() {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived)
    XCTAssertThrowsError(try calls.hold("c1"))
    clock.advance(60)
    XCTAssertEqual(leg.did, [])
    XCTAssertFalse(leg.microphoneMuted)
  }

  /// CallKit showed c1 live for the merge already.
  func testAMergeHeldBeforeItsCallIsBackIsSaidToCallKit() throws {
    _ = try merged()
    kit.told = []
    try calls.hold("c2")
    XCTAssertTrue(kit.told.contains("still held c1"), "\(kit.told)")
  }

  func testAHoldOnACallTheFarEndIsChangingIsSaidToCallKit() throws {
    let a = try onHold("c1")
    go(a, .updatedByRemote)
    kit.told = []
    try calls.hold("c1")
    XCTAssertEqual(kit.told, ["still held c1"])
  }

  func testResumeTappedAfterMergeLeavesItToTheMerge() throws {
    let a = up()
    try calls.hold("c1")
    _ = up()
    try calls.merge("c1", "c2")
    try calls.resume("c1")
    go(a, .paused)
    XCTAssertTrue(host.order.contains("merge"))
    XCTAssertEqual(a.did, ["pause"], "liblinphone brings it back for the merge")
  }

  func testAResumedMergeBringsBackTheCallThatNeverCame() throws {
    let (a, _) = try merged()
    try calls.hold("c2")
    try calls.resume("c2")
    XCTAssertEqual(a.did, ["resume"])
  }

  func testAMergedCallOnItsWayBackIsNotAskedAgain() throws {
    let (a, _) = try merged()
    go(a, .resuming)
    try calls.resume("c1")
    XCTAssertEqual(a.did, [])
  }

  func testASecondTapOnResumeDoesNotStartTheWaitAgain() throws {
    _ = try onHold("c1")
    try calls.resume("c1")
    clock.advance(9)
    try calls.resume("c1")
    XCTAssertEqual(host.failures, [])
    clock.advance(1)
    XCTAssertEqual(host.failures, ["c1 resume"], "ten seconds from the first")
  }

  func testOnlyTheLastCallResumedGoesLive() throws {
    let a = try onHold("c1")
    let b = try onHold("c2")
    try calls.resume("c1")
    try calls.resume("c2")
    XCTAssertTrue(a.microphoneMuted, "from the tap, whatever its far end answers")
    go(a, .streamsRunning)
    XCTAssertEqual(a.did, ["pause", "resume", "pause"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    go(a, .paused)
    XCTAssertEqual(b.did, ["pause", "resume"])
  }

  func testANewCallKeepsTheOneThatWasComingBackOnHold() throws {
    let a = try onHold("c1")
    try calls.resume("c1")
    _ = try calls.place(number: "201", callerId: nil)
    XCTAssertTrue(a.microphoneMuted)
    go(a, .streamsRunning)
    XCTAssertEqual(a.did.last, "pause")
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
  }

  func testAHoldAskedForInsideACallbackWaitsForItsEnd() {
    let a = up()
    kit.onInvite = { [unowned self] _ in try? calls.hold("c1") }
    let b = EngineFakeLeg(incoming: true)
    calls.legChanged(b, .incomingReceived)
    XCTAssertEqual(a.did, [])
    XCTAssertTrue(a.microphoneMuted, "that can't wait")
    clock.advance(0)
    XCTAssertEqual(a.did, ["pause"])
  }

  func testTheCallLeftFromAResumedMergeStaysLive() throws {
    let (a, b) = try merged()
    go(a, .resuming, .streamsRunning)
    try calls.hold("c1")
    try calls.resume("c1")
    a.forget()
    b.conference = nil
    a.conference = nil
    go(b, .end)
    go(a, .streamsRunning)
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    XCTAssertEqual(a.did, [])
    XCTAssertFalse(a.microphoneMuted)
  }

  func testAResumeLiblinphoneRefusesLeavesTheMicrophoneOff() throws {
    let a = try onHold("c1")
    a.refuses = ["resume"]
    XCTAssertThrowsError(try calls.resume("c1"))
    XCTAssertTrue(a.microphoneMuted)
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
  }

  /// The merge asks once more, and that one may work.
  func testAResumeThatFailsWhileAMergeWaitsIsNotSaid() throws {
    let a = try onHold("c1")
    _ = up()
    try calls.resume("c1")
    try calls.merge("c1", "c2")
    go(a, .paused)
    XCTAssertTrue(host.order.contains("merge"))
    XCTAssertEqual(host.failures, [])
  }

  /// Another call took the sound.
  func testAHoldOfLiblinphonesOwnIsLikeTheUsers() {
    let a = up()
    go(a, .pausing)
    XCTAssertTrue(a.microphoneMuted)
    go(a, .streamsRunning)
    XCTAssertEqual(host.failures, ["c1 hold"], "refused")
    XCTAssertFalse(a.microphoneMuted)
    XCTAssertEqual(a.did, ["restoreSound"])
  }

  func testAMergedCallThatPausesByItselfKeepsItsMicrophone() throws {
    let (a, _) = try merged()
    go(a, .resuming, .streamsRunning, .pausing)
    XCTAssertFalse(a.microphoneMuted)
  }
}

/// The same, for the renewal in the background.
@MainActor final class EngineRefreshStrengthTests: XCTestCase {
  private final class Host: EngineRefreshHost {
    var hasStoredAccount = true
    var asked: [Date] = []
    func askForRefresh(notBefore: Date) { asked.append(notBefore) }
    func forgetRefresh() {}
    func renewRegistration(_ done: @escaping (Bool) -> Void) {}
  }

  func testTheNextAccountDoesNotTakeOverTheLastOnesTime() {
    let host = Host()
    let clock = EngineTestClock()
    let refresh = EngineRefresh(host: host, clock: { clock.now })
    refresh.registered(expires: 604_800, inFront: true)
    refresh.signedOut()
    refresh.enteredBackground()
    XCTAssertEqual(host.asked, [clock.now.addingTimeInterval(EngineRefresh.retryAfter)])
  }
}
