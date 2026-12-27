import XCTest

@testable import VpCore

@MainActor final class CallCoordinatorTests: XCTestCase {
  // ---- answering, declining, ending

  func testAnswerAndHangUpFromCallKit() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.log.clear()
    h.answer(1)
    h.coordinator.connected(callId: "a")
    h.end(1)
    h.coordinator.ended(callId: "a", reason: .local)
    XCTAssertEqual(h.log.lines, ["engine answer a", "answer1 fulfilled", "engine hangUp a", "end1 fulfilled"])
  }

  func testDeclineFromCallKit() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.log.clear()
    h.end(1)
    XCTAssertEqual(h.log.lines, ["engine decline a", "end1 fulfilled"])
  }

  func testAnsweredInTheApp() {
    let h = Harness()
    h.invite("a")
    h.log.clear()
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.lines, ["request answer1"])
    h.log.clear()
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines, ["perform answer1 fulfilled"], "the engine isn't told to answer twice")
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.lines.count, 1)
  }

  func testAnsweredInTheAppBeforeCallKitTookTheReport() {
    let h = Harness()
    h.kit.holdReports = true
    h.invite("a")
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.count("request answer1"), 0)
    h.kit.completeReports()
    XCTAssertEqual(h.log.count("request answer1"), 1)
  }

  func testCallKitWontTakeTheAppsAnswer() {
    // No CallKit answer means no audio session, so the call can't go on.
    let h = Harness()
    h.invite("a")
    h.kit.acceptRequests = false
    h.log.clear()
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.lines, ["request answer1", "ended 1 failed", "engine hangUp a"])
  }

  func testAnsweringTwiceAnswersOnce() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.log.clear()
    h.answer(1)
    h.answer(1)
    XCTAssertEqual(h.log.lines, ["engine answer a", "answer1 fulfilled", "answer1 fulfilled"])
  }

  func testTheEngineEndingACallWhileToldToChangesNothing() {
    // liblinphone can report the end from inside the command.
    let h = Harness()
    h.connectedCall()
    h.engine.onEnd = { h.coordinator.ended(callId: $0, reason: .local) }
    h.end(1)
    XCTAssertEqual(h.log.lines, ["engine hangUp a", "end1 fulfilled"])
  }

  func testTheEngineConnectingInsideTheAnswer() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.engine.onAnswer = { h.coordinator.connected(callId: $0) }
    h.log.clear()
    h.answer(1)
    XCTAssertEqual(h.log.lines, ["engine answer a", "answer1 fulfilled"])
  }

  func testMicrophoneStaysMutedUntilTheCallHasEnded() {
    let h = Harness()
    h.connectedCall()
    h.mute(1, true)
    h.log.clear()
    h.end(1)
    XCTAssertEqual(h.log.lines, ["engine hangUp a", "engine mute false", "end1 fulfilled"])
  }

  func testDeclinedInTheApp() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.log.clear()
    h.coordinator.ended(callId: "a", reason: .declined)
    XCTAssertEqual(h.log.lines, ["ended 1 declinedElsewhere"])
  }

  func testEngineRefusesTheAnswer() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.log.clear()
    h.engine.failing = .microphoneDenied
    h.answer(1)
    // Declining fails too with this fake, so it hangs up as well.
    XCTAssertEqual(
      h.log.lines, ["engine answer a", "answer1 failed", "ended 1 failed", "engine decline a", "engine hangUp a"])
  }

  func testActionsForACallThatHasGone() {
    let h = Harness()
    h.answer(9)
    h.hold(9, true)
    h.mute(9, true)
    h.end(9)
    h.coordinator.performDtmf(Harness.id(9), "1", h.log.done("dtmf"))
    XCTAssertEqual(h.log.lines, ["answer9 failed", "hold9 failed", "mute9 failed", "end9 fulfilled", "dtmf failed"])
  }

  func testLateEngineReportsAreIgnored() {
    let h = Harness()
    h.connectedCall()
    h.end(1)
    h.log.clear()
    h.coordinator.connected(callId: "a")
    h.coordinator.held(callId: "a", held: true)
    h.coordinator.updated(callId: "a", caller: VpCallerDisplay(number: "201", name: nil))
    h.coordinator.ended(callId: "a", reason: .local)
    XCTAssertEqual(h.log.lines, [])
  }

  func testTheSameInviteTwiceIsOneCall() {
    let h = Harness()
    h.invite("a")
    h.log.clear()
    h.invite("a")
    XCTAssertEqual(h.log.lines, [])
  }

  func testEndReasons() {
    let incoming: [(VpEndReason, CallKitEndReason)] = [
      (.local, .remoteEnded), (.remote, .remoteEnded), (.declined, .declinedElsewhere), (.busy, .remoteEnded),
      (.noAnswer, .unanswered), (.answeredElsewhere, .answeredElsewhere), (.toVoicemail, .declinedElsewhere),
      (.networkLost, .failed), (.failed, .failed),
    ]
    for (reason, expected) in incoming { XCTAssertEqual(CallKitEndReason.of(reason, outgoing: false), expected) }
    XCTAssertEqual(CallKitEndReason.of(.declined, outgoing: true), .remoteEnded)
  }

  // ---- who is calling

  private func shown(_ number: String, _ name: String? = nil) -> CallKitDisplay? {
    let h = Harness()
    h.invite("a", from: number, name: name)
    return h.kit.displays[Harness.id(1)]
  }

  func testPrivateCallersShowAsPrivate() {
    let wanted = CallKitDisplay(handle: .text("Private"), name: "Private")
    for number in ["anonymous", "Anonymous", "", " ", "withheld", "restricted"] {
      XCTAssertEqual(shown(number), wanted, number)
      XCTAssertEqual(shown(number, "Anonymous"), wanted, number)
    }
  }

  func testNamesThatAreNotNames() {
    XCTAssertEqual(shown("+61255501234", "+61255501234"), CallKitDisplay(handle: .phone("+61255501234"), name: nil))
    XCTAssertEqual(shown("+61255501234", "Unknown"), CallKitDisplay(handle: .phone("+61255501234"), name: nil))
    XCTAssertEqual(shown("201", " Mia "), CallKitDisplay(handle: .phone("201"), name: "Mia"))
    XCTAssertEqual(shown("reception", nil), CallKitDisplay(handle: .text("reception"), name: nil))
  }

  func testAnEmergencyNumberAsTheCallerNeverReachesCallKit() {
    XCTAssertEqual(shown("000"), CallKitDisplay(handle: .text("Unknown number"), name: nil))
    XCTAssertEqual(shown("112", "Someone"), CallKitDisplay(handle: .text("Someone"), name: "Someone"))
  }

  func testCallerUpdate() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.updated(callId: "a", caller: VpCallerDisplay(number: "+61255501234", name: "Mia"))
    h.coordinator.updated(callId: "a", caller: VpCallerDisplay(number: "+61255501234", name: "Mia"))
    XCTAssertEqual(h.log.lines, ["update 1 Mia"])
  }

  // ---- outgoing

  func testOutgoing() {
    let h = Harness()
    h.coordinator.outgoingStarted(callId: "a", number: "+61255501234")
    XCTAssertEqual(h.log.lines, ["request start1 +61255501234"])
    h.log.clear()
    h.kit.performRequests()
    h.coordinator.outgoingConnecting(callId: "a")
    h.coordinator.connected(callId: "a")
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(
      h.log.lines,
      ["engine start a", "perform start1 +61255501234 fulfilled", "update 1 +61255501234", "connecting 1", "connected 1"])
    h.log.clear()
    h.coordinator.ended(callId: "a", reason: .remote)
    XCTAssertEqual(h.log.lines, ["ended 1 remoteEnded"])
  }

  func testOutgoingAnsweredBeforeCallKitStartedIt() {
    let h = Harness()
    // From inside the INVITE itself.
    h.engine.onStart = {
      h.coordinator.outgoingConnecting(callId: $0)
      h.coordinator.connected(callId: $0)
    }
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    h.log.clear()
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines, ["engine start a", "perform start1 201 fulfilled", "update 1 201", "connecting 1", "connected 1"])
  }

  func testCallKitRefusesAnOutgoingCall() {
    let h = Harness()
    h.kit.acceptRequests = false
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    XCTAssertEqual(h.log.lines, ["request start1 201", "engine refused a"])
  }

  func testAnInviteThatDoesNotGoOutFailsTheStart() {
    let h = Harness()
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    h.log.clear()
    h.engine.failing = .notRegistered
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines, ["engine start a", "perform start1 201 failed"], "and nothing else is said of it")
    h.engine.failing = nil
    h.engine.onStart = { h.coordinator.ended(callId: $0, reason: .failed) }
    h.coordinator.outgoingStarted(callId: "b", number: "202")
    h.log.clear()
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines, ["engine start b", "perform start2 202 failed"], "over from inside the INVITE")
  }

  func testAnEndInCallKitBeforeTheStartIsTheUsersOwn() {
    let h = Harness()
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    h.log.clear()
    h.end(1)
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines, ["engine hangUp a", "end1 fulfilled", "perform start1 201 failed"])
  }

  func testAResetBeforeTheStart() {
    let h = Harness()
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    h.log.clear()
    h.coordinator.providerReset()
    XCTAssertEqual(h.log.lines, ["engine refused a"])
  }

  func testOutgoingEndedBeforeCallKitStartedIt() {
    let h = Harness()
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    h.coordinator.ended(callId: "a", reason: .failed)
    h.log.clear()
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines, ["perform start1 201 failed"])
  }

  func testAnEmergencyNumberIsNeverReportedAsOutgoing() {
    let h = Harness()
    h.coordinator.outgoingStarted(callId: "a", number: "000")
    XCTAssertEqual(h.log.lines, ["engine hangUp a"])
    h.log.clear()
    h.coordinator.performStart(Harness.id(1), "000", h.log.done("start"))
    XCTAssertEqual(h.log.lines, ["start failed"])
  }

  // ---- audio

  func testAudioFollowsCallKitOnly() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.answer(1)
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.count("engine audio on"), 0, "connected first: still waiting for the session")
    h.coordinator.audioActivated()
    h.coordinator.audioActivated()
    XCTAssertEqual(h.log.count("engine audio on"), 1)
    h.coordinator.audioDeactivated()
    h.coordinator.audioDeactivated()
    XCTAssertEqual(h.log.count("engine audio off"), 1)
  }

  func testAudioBeforeTheEngineConnects() {
    let h = Harness()
    h.push()
    h.invite("a")
    h.answer(1)
    h.log.clear()
    h.coordinator.audioActivated()
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.lines, ["engine audio on"])
  }

  func testAnEngineRestartedMidSessionIsToldTheSessionIsOn() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.audioActivated()
    h.log.clear()
    h.coordinator.engineStarted()
    XCTAssertEqual(h.log.lines, ["engine audio on"])
    h.coordinator.audioDeactivated()
    h.log.clear()
    h.coordinator.engineStarted()
    XCTAssertEqual(h.log.lines, [])
  }

  // ---- hold

  func testHoldFromCallKit() {
    let h = Harness()
    h.connectedCall()
    h.hold(1, true)
    h.coordinator.held(callId: "a", held: true)
    h.hold(1, false)
    h.coordinator.held(callId: "a", held: false)
    XCTAssertEqual(
      h.log.lines, ["engine hold a true", "hold1 fulfilled", "engine hold a false", "hold1 fulfilled"])
  }

  func testHoldInTheApp() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.held(callId: "a", held: true)
    h.coordinator.held(callId: "a", held: true)
    XCTAssertEqual(h.log.lines, ["request hold1 true"])
    h.log.clear()
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines, ["perform hold1 true fulfilled"])
  }

  func testQuickHoldAndResumeInTheAppNeverReachesTheEngineAgain() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.held(callId: "a", held: true)
    h.coordinator.held(callId: "a", held: false)
    h.log.clear()
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines, ["perform hold1 true fulfilled", "perform hold1 false fulfilled"])
    XCTAssertEqual(h.kit.requests, [])
  }

  func testCallKitUndoesItsOwnHoldBeforeTheEngineReportsIt() {
    let h = Harness()
    h.connectedCall()
    h.hold(1, true)
    h.hold(1, false)
    XCTAssertEqual(h.log.count("engine hold a false"), 1)
  }

  func testEngineRefusesTheHold() {
    let h = Harness()
    h.connectedCall()
    h.engine.failing = .invalidState("busy")
    h.hold(1, true)
    XCTAssertEqual(h.log.lines, ["engine hold a true", "hold1 failed"])
  }

  func testAMobileCallDuringOursHoldsIt() {
    // Hold and accept on the phone's own call: CallKit holds ours and takes
    // the audio, then gives both back.
    let h = Harness()
    h.connectedCall()
    h.coordinator.audioActivated()
    h.log.clear()
    h.hold(1, true)
    h.coordinator.audioDeactivated()
    h.coordinator.held(callId: "a", held: true)
    h.hold(1, false)
    h.coordinator.audioActivated()
    h.coordinator.held(callId: "a", held: false)
    XCTAssertEqual(
      h.log.lines,
      ["engine hold a true", "hold1 fulfilled", "engine audio off", "engine hold a false", "hold1 fulfilled", "engine audio on"])
  }

  func testAMobileCallThatReplacesOursEndsIt() {
    let h = Harness()
    h.connectedCall()
    h.end(1)
    XCTAssertEqual(h.log.lines, ["engine hangUp a", "end1 fulfilled"])
  }

  func testOursDuringAMobileCallRingsLikeAnyOther() {
    // The mobile call has the audio, and ours gets it only from didActivate.
    let h = Harness()
    h.push()
    h.invite("a")
    h.answer(1)
    h.coordinator.connected(callId: "a")
    XCTAssertEqual(h.log.count("engine audio on"), 0)
    h.coordinator.audioActivated()
    XCTAssertEqual(h.log.count("engine audio on"), 1)
  }

  func testHoldAndAcceptBetweenTwoOfOurs() {
    let h = Harness()
    h.connectedCall()
    h.push("p2")
    h.invite("b")
    h.log.clear()
    h.hold(1, true)
    h.answer(2)
    h.coordinator.held(callId: "a", held: true)
    h.coordinator.connected(callId: "b")
    XCTAssertEqual(h.log.lines, ["engine hold a true", "hold1 fulfilled", "engine answer b", "answer2 fulfilled"])
  }

  func testSwapInTheApp() {
    let h = Harness()
    h.connectedCall()
    h.push("p2")
    h.invite("b")
    h.hold(1, true)
    h.answer(2)
    h.coordinator.held(callId: "a", held: true)
    h.coordinator.connected(callId: "b")
    h.log.clear()
    h.coordinator.held(callId: "b", held: true)
    h.coordinator.held(callId: "a", held: false)
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("engine") }, [])
    XCTAssertEqual(h.kit.requests, [])
  }

  // ---- mute

  func testMuteFromCallKit() {
    let h = Harness()
    h.connectedCall()
    h.mute(1, true)
    h.coordinator.muteChanged(true)
    XCTAssertEqual(h.log.lines, ["engine mute true", "mute1 fulfilled"])
  }

  func testMuteInTheApp() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.muteChanged(true)
    h.coordinator.muteChanged(true)
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines, ["request mute1 true", "perform mute1 true fulfilled"])
  }

  func testQuickMuteAndUnmuteInTheApp() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.muteChanged(true)
    h.coordinator.muteChanged(false)
    h.kit.performRequests()
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("engine") })
    XCTAssertEqual(h.kit.requests, [])
  }

  func testMutedBeforeAnOutgoingCallStartsInCallKit() {
    let h = Harness()
    h.coordinator.outgoingStarted(callId: "a", number: "201")
    h.coordinator.muteChanged(true)
    XCTAssertEqual(h.log.count("request mute1 true"), 0)
    h.kit.performRequests()
    XCTAssertEqual(h.log.count("request mute1 true"), 1)
  }

  func testTheNextCallStartsUnmuted() {
    let h = Harness()
    h.connectedCall()
    h.mute(1, true)
    h.log.clear()
    h.coordinator.ended(callId: "a", reason: .remote)
    XCTAssertEqual(h.log.lines, ["ended 1 remoteEnded", "engine mute false"])
  }

  func testMuteStaysWhileAnotherCallIsUp() {
    let h = Harness()
    h.connectedCall()
    h.push("p2")
    h.invite("b")
    h.answer(2)
    h.mute(2, true)
    h.log.clear()
    h.coordinator.ended(callId: "b", reason: .remote)
    XCTAssertEqual(h.log.count("engine mute false"), 0)
  }

  // ---- DTMF

  func testDtmf() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.performDtmf(Harness.id(1), "1", h.log.done("dtmf"))
    h.coordinator.performDtmf(Harness.id(1), ",12#;", h.log.done("dtmf"))
    h.coordinator.performDtmf(Harness.id(1), ",", h.log.done("dtmf"))
    XCTAssertEqual(
      h.log.lines,
      ["engine dtmf a 1", "dtmf fulfilled", "engine dtmf a 12#", "dtmf fulfilled", "dtmf fulfilled"])
    h.log.clear()
    h.engine.failing = .invalidState("held")
    h.coordinator.performDtmf(Harness.id(1), "1", h.log.done("dtmf"))
    XCTAssertEqual(h.log.lines, ["engine dtmf a 1", "dtmf failed"])
  }

  // ---- merge

  private func twoCalls(merging: Bool) -> Harness {
    let h = Harness(merging: merging)
    h.connectedCall()
    h.push("p2")
    h.invite("b")
    h.hold(1, true)
    h.answer(2)
    h.coordinator.held(callId: "a", held: true)
    h.coordinator.connected(callId: "b")
    h.log.clear()
    return h
  }

  func testMergeInTheAppHoldsNeitherCall() {
    let h = twoCalls(merging: true)
    h.coordinator.merged(callIdA: "a", callIdB: "b")
    h.coordinator.held(callId: "a", held: false)
    XCTAssertEqual(h.log.lines, ["request group2 1"], "asking to resume one now would hold the other")
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines.suffix(2).sorted(), ["perform group2 1 fulfilled", "request hold1 false"])
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines.last, "perform hold1 false fulfilled")
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("engine") })
  }

  /// iOS refuses the resume after a merge: nothing is asked again by itself, and
  /// neither call is touched. Once the other has gone it's asked once more.
  func testAResumeAfterAMergeThatIsRefusedChangesNothing() {
    let h = twoCalls(merging: true)
    h.coordinator.merged(callIdA: "a", callIdB: "b")
    h.coordinator.held(callId: "a", held: false)
    h.kit.acceptRequests = false
    h.kit.performRequests()
    XCTAssertEqual(h.log.count("request hold1 false"), 1)
    XCTAssertEqual(h.log.lines.count, 3, "\(h.log.lines)")
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("engine") })
    for on in [true, false, true, false] { h.coordinator.muteChanged(on) }
    XCTAssertEqual(h.log.count("request hold1 false"), 1, "not at every tap on Mute")
    h.kit.acceptRequests = true
    h.coordinator.ended(callId: "b", reason: .remote)
    XCTAssertEqual(h.log.count("request hold1 false"), 2)
    h.kit.performRequests()
    XCTAssertEqual(h.log.lines.last, "perform hold1 false fulfilled")
    XCTAssertFalse(h.log.lines.contains { $0.hasPrefix("engine") })
  }

  /// The dialler opens for an emergency number after that refusal, or before iOS
  /// has said no: not even once more.
  func testARefusedResumeIsNotAskedAgainDuringAnEmergencyCall() {
    for refusedFirst in [true, false] {
      let h = twoCalls(merging: true)
      h.coordinator.merged(callIdA: "a", callIdB: "b")
      h.kit.performRequests()
      h.coordinator.held(callId: "a", held: false)
      XCTAssertEqual(h.log.count("request hold1 false"), 1)
      h.kit.acceptRequests = false
      if refusedFirst { h.kit.performRequests() }
      h.coordinator.cancelWaitingCall()
      h.kit.performRequests()
      h.kit.acceptRequests = true
      h.coordinator.ended(callId: "b", reason: .remote)
      h.kit.performRequests()
      XCTAssertEqual(h.log.count("request hold1 false"), 1, "refused first: \(refusedFirst)")
    }
  }

  func testMergeFromCallKit() {
    let h = twoCalls(merging: true)
    XCTAssertTrue(h.coordinator.canMerge)
    h.coordinator.performGroup(Harness.id(1), with: Harness.id(2), h.log.done("group"))
    h.coordinator.merged(callIdA: "a", callIdB: "b")
    XCTAssertEqual(h.log.lines, ["engine merge a b", "group fulfilled"])
  }

  func testNoMergeWithoutAnEngineForIt() {
    let h = twoCalls(merging: false)
    XCTAssertFalse(h.coordinator.canMerge)
    h.coordinator.performGroup(Harness.id(1), with: Harness.id(2), h.log.done("group"))
    XCTAssertEqual(h.log.lines, ["group failed"])
  }

  // ---- reset and restart

  func testProviderReset() {
    let h = Harness()
    h.connectedCall()
    h.coordinator.audioActivated()
    h.push("p2")
    h.invite("b")
    h.push("p3")
    h.log.clear()
    h.coordinator.providerReset()
    XCTAssertEqual(h.log.lines, ["engine audio off", "engine hangUp a", "engine decline b"])
    h.log.clear()
    h.coordinator.ended(callId: "a", reason: .local)
    h.coordinator.ended(callId: "b", reason: .declined)
    XCTAssertEqual(h.log.lines, [], "CallKit has forgotten them")
  }

  func testResetWithAnAnswerWaiting() {
    let h = Harness()
    h.push()
    h.answer(1)
    h.log.clear()
    h.coordinator.providerReset()
    XCTAssertEqual(h.log.lines, [], "an action from before the reset is never completed")
    h.invite("a")
    XCTAssertEqual(h.log.lines, ["report 2 +61255501234"])
  }

  func testEngineRestartEndsItsCallsAndKeepsWaitingForTheInvite() {
    let h = Harness()
    h.connectedCall()
    h.push("p2")
    h.log.clear()
    h.coordinator.engineStopped(restarting: true)
    XCTAssertEqual(h.log.lines, ["ended 1 failed"])
    h.coordinator.engineStarted()
    h.log.clear()
    h.invite("b", name: "Sam")
    XCTAssertEqual(h.log.lines, ["update 2 Sam"])
  }

  func testEngineStoppedForGood() {
    let h = Harness()
    h.connectedCall()
    h.push("p2")
    h.answer(2)
    h.log.clear()
    h.coordinator.engineStopped(restarting: false)
    XCTAssertEqual(h.log.lines, ["ended 1 failed", "answer2 failed", "ended 2 failed"])
  }

  // ---- Recents, Siri and cars

  private func start(_ h: Harness, _ handle: String?) -> () -> [SystemCallOutcome] {
    var outcomes: [SystemCallOutcome] = []
    h.coordinator.startFromSystem(handle) { outcomes.append($0) }
    return { outcomes }
  }

  func testSystemCall() {
    let h = Harness()
    let outcome = start(h, "+61 2 5550 1234")
    XCTAssertEqual(outcome(), [.placed(callId: "out")])
    XCTAssertEqual(h.log.lines, ["engine place +61255501234", "request start1 +61255501234"])
  }

  func testASystemCallThatCallKitRefusesIsToldOnce() {
    let h = Harness()
    h.engine.holdSent = true
    let outcome = start(h, "201")
    XCTAssertEqual(outcome(), [], "not before it is known")
    h.engine.sent?(.invalidState("no"))
    XCTAssertEqual(outcome(), [.failed(.invalidState("no"))])
    h.clock.advance(60)
    XCTAssertEqual(h.log.count("engine place 201"), 1)
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("request start") }.count, 1)
  }

  func testSystemCallToAnEmergencyNumberGoesToTheDialler() {
    for raw in ["000", "tel:000", "0 0 0", "sip:112@example.com", "tel:%30%30%30", "tel:000;phone-context=+61", "\u{FF10}\u{FF10}\u{FF10}"] {
      let h = Harness()
      h.engine.placeErrors = [.notRegistered]
      let outcome = start(h, raw)
      let number = raw.contains("112") ? "112" : "000"
      XCTAssertEqual(outcome(), [.useDialler(emergencyNumber: number)], raw)
      XCTAssertEqual(h.log.lines, [], "not CallKit, not the engine: \(raw)")
    }
  }

  func testSystemCallWithNothingToDial() {
    for raw in [nil, "", "Incoming call", "Private", "mia@example.com", "+", "tel:"] {
      let h = Harness()
      XCTAssertEqual(start(h, raw)(), [.notANumber], raw ?? "nil")
      XCTAssertEqual(h.log.lines, [])
    }
  }

  func testSystemCallWaitsForTheEngineToSignIn() {
    // Siri or a car started the app: the account isn't loaded yet.
    let h = Harness()
    h.engine.placeErrors = [.notRegistered, .notRegistered]
    let outcome = start(h, "201")
    XCTAssertEqual(outcome(), [])
    XCTAssertEqual(h.log.lines, ["engine place 201", "engine wake -"])
    h.clock.advance(1)
    XCTAssertEqual(outcome(), [.placed(callId: "out")])
    XCTAssertEqual(h.clock.pending, 0)
  }

  func testSystemCallGivesUp() {
    let h = Harness()
    h.engine.placeErrors = Array(repeating: .notRegistered, count: 1000)
    let outcome = start(h, "201")
    h.clock.advance(60)
    XCTAssertEqual(outcome(), [.failed(.notRegistered)])
    XCTAssertEqual(h.clock.pending, 0)
  }

  func testSystemCallFailsForOtherReasonsAtOnce() {
    let h = Harness()
    h.engine.placeErrors = [.microphoneDenied]
    XCTAssertEqual(start(h, "201")(), [.failed(.microphoneDenied)])
  }

  func testTheEnginesOwnEmergencyRefusalStillGoesToTheDialler() {
    let h = Harness()
    h.engine.placeErrors = [.emergencyUseDialler]
    XCTAssertEqual(start(h, "201")(), [.useDialler(emergencyNumber: "201")])
  }

  func testANewSystemCallReplacesOneStillWaiting() {
    let h = Harness()
    h.engine.placeErrors = [.notRegistered]
    let first = start(h, "201")
    let second = start(h, "202")
    h.clock.advance(60)
    XCTAssertEqual(first(), [.failed(.notRegistered)])
    XCTAssertEqual(second(), [.placed(callId: "out")])
    XCTAssertEqual(h.log.count("engine place 201"), 1)
  }

  func testRecentsStaysOutOfThePhoneApp() {
    XCTAssertFalse(CallCoordinator.includesCallsInRecents)
  }
}
