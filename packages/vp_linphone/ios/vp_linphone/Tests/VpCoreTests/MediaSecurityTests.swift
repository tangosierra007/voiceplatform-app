import XCTest

@testable import VpCore

/// APP13: SRTP is mandatory on every app call.
@MainActor final class MediaSecurityTests: XCTestCase {
  /// The main queue: work runs only when asked, as after a callback returns.
  private final class FakeScheduler: VpScheduling {
    var pending: [(seconds: TimeInterval, work: @MainActor () -> Void)] = []

    func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
      pending.append((seconds, work))
      return {}
    }

    func runNext() {
      if pending.isEmpty { return XCTFail("nothing is waiting") }
      pending.removeFirst().work()
    }
  }

  /// Ends when liblinphone accepts ending it, unless `staysUp`.
  private final class FakeCall: VpSecuredCall {
    var checkedState: MediaSecurity.CheckedState? = .streamsRunning
    var encryption = MediaSecurity.Encryption.none
    var hasEnded = false
    var staysUp = false
    var terminateAccepted = true
    var terminateAllAccepted = true
    /// What was asked, in order.
    var asked: [String] = []
    var endings: [MediaSecurity.Ending] = []

    func markInsecure() { asked.append("mark") }
    func markAllInsecure() { asked.append("markAll") }
    func terminate() -> Bool {
      asked.append("terminate")
      if terminateAccepted && !staysUp { hasEnded = true }
      return terminateAccepted
    }
    func terminateAll() -> Bool {
      asked.append("terminateAll")
      if terminateAllAccepted && !staysUp { hasEnded = true }
      return terminateAllAccepted
    }
    func insecureEnding(_ ending: MediaSecurity.Ending) { endings.append(ending) }
  }

  private func make() -> (FakeCall, FakeScheduler, MediaSecurity.Enforcer) {
    let call = FakeCall()
    let scheduler = FakeScheduler()
    return (call, scheduler, MediaSecurity.Enforcer(call: call, scheduler: scheduler))
  }

  func testOnlySdesSrtpPassesInEveryStateWhereAudioFlows() {
    XCTAssertEqual(MediaSecurity.CheckedState.allCases, [.streamsRunning, .outgoingEarlyMedia, .pausedByRemote, .paused])
    for state in MediaSecurity.CheckedState.allCases {
      for encryption in MediaSecurity.Encryption.allCases {
        XCTAssertEqual(
          MediaSecurity.verdict(state: state, encryption: encryption), encryption == .srtp ? .fine : .end,
          "\(state) \(encryption)")
      }
    }
  }

  func testACoreThatIsNotMandatorySrtpRefusesCalls() {
    for encryption in MediaSecurity.Encryption.allCases {
      XCTAssertFalse(MediaSecurity.coreCompliant(encryption: encryption, mandatory: false))
      XCTAssertEqual(MediaSecurity.coreCompliant(encryption: encryption, mandatory: true), encryption == .srtp)
    }
  }

  func testEveryStateOfLiblinphonesIsCheckedOrNot() {
    let checked: [LpCallState: MediaSecurity.CheckedState] = [
      .streamsRunning: .streamsRunning, .outgoingEarlyMedia: .outgoingEarlyMedia,
      .pausedByRemote: .pausedByRemote, .paused: .paused,
    ]
    for state in LpCallState.allCases {
      XCTAssertEqual(MediaSecurity.CheckedState(state), checked[state], "\(state)")
    }
  }

  func testRunningMediaAndBothHoldsAreJudgedInTheCallback() {
    // Our own hold too: liblinphone sends its hold music in it.
    for state in [MediaSecurity.CheckedState.streamsRunning, .pausedByRemote, .paused] {
      let (call, scheduler, enforcer) = make()
      call.encryption = .srtp
      XCTAssertFalse(enforcer.entered(state))
      XCTAssertEqual(call.asked, [])

      // A re-INVITE that dropped crypto, or liblinphone giving no answer.
      call.encryption = .unknown
      XCTAssertTrue(enforcer.entered(state))
      XCTAssertEqual(call.asked, ["mark", "terminate"])
      XCTAssertEqual(call.endings, [.terminated])
      XCTAssertTrue(scheduler.pending.isEmpty)
    }
  }

  func testEarlyMediaIsJudgedOnlyAfterTheCallback() {
    // In the callback the streams have not started: a good call reads none.
    let (call, scheduler, enforcer) = make()
    call.checkedState = .outgoingEarlyMedia
    XCTAssertFalse(enforcer.entered(.outgoingEarlyMedia))
    XCTAssertEqual(call.asked, [])
    XCTAssertEqual(scheduler.pending.map(\.seconds), [0])
    call.encryption = .srtp
    scheduler.runNext()
    XCTAssertEqual(call.asked, [])

    // Without crypto it still reads none afterwards, so it ends.
    call.encryption = .none
    XCTAssertFalse(enforcer.entered(.outgoingEarlyMedia))
    scheduler.runNext()
    XCTAssertEqual(call.asked, ["mark", "terminate"])
  }

  func testThePostedCheckJudgesTheStateTheCallIsInByThen() {
    let (call, scheduler, enforcer) = make()
    // Answered meanwhile: judged as running media.
    _ = enforcer.entered(.outgoingEarlyMedia)
    call.checkedState = .streamsRunning
    scheduler.runNext()
    XCTAssertEqual(call.asked, ["mark", "terminate"])

    // In a state without audio, or ended: nothing to judge.
    call.asked = []
    call.hasEnded = false
    call.checkedState = nil
    _ = enforcer.entered(.outgoingEarlyMedia)
    scheduler.runNext()
    call.checkedState = .streamsRunning
    call.hasEnded = true
    _ = enforcer.entered(.outgoingEarlyMedia)
    scheduler.runNext()
    XCTAssertEqual(call.asked, [])
  }

  func testARefusedTerminateEndsEveryCallUnlessTheCallHasEnded() {
    let (call, scheduler, enforcer) = make()
    call.terminateAccepted = false
    call.hasEnded = true
    XCTAssertTrue(enforcer.entered(.streamsRunning))
    XCTAssertEqual(call.asked, ["mark", "terminate"])
    XCTAssertEqual(call.endings, [.alreadyEnded])

    // Still up: the other calls are marked first, then all end.
    call.asked = []
    call.hasEnded = false
    XCTAssertTrue(enforcer.entered(.streamsRunning))
    XCTAssertEqual(call.asked, ["mark", "terminate", "markAll", "terminateAll"])
    XCTAssertEqual(call.endings, [.alreadyEnded, .allTerminated])
    XCTAssertTrue(scheduler.pending.isEmpty)
  }

  func testOneRetryIsPendingPerCallAndItGoesOnUntilTheCallHasEnded() {
    let (call, scheduler, enforcer) = make()
    call.terminateAccepted = false
    call.terminateAllAccepted = false
    XCTAssertTrue(enforcer.entered(.streamsRunning))
    XCTAssertTrue(enforcer.entered(.pausedByRemote))
    XCTAssertTrue(enforcer.entered(.streamsRunning))
    XCTAssertEqual(scheduler.pending.map(\.seconds), [1])
    XCTAssertTrue(enforcer.retryPending)
    XCTAssertEqual(call.endings, [.failed], "logged once for each retry")

    // Refused again: the next retry.
    scheduler.runNext()
    XCTAssertEqual(scheduler.pending.count, 1)
    XCTAssertEqual(call.endings, [.failed, .failed])

    // Accepted, and it ends: no more.
    call.asked = []
    call.terminateAccepted = true
    scheduler.runNext()
    XCTAssertEqual(call.asked, ["terminate"])
    XCTAssertFalse(enforcer.retryPending)
    XCTAssertTrue(scheduler.pending.isEmpty)
  }

  func testACallStillUpAfterAllWereEndedIsTriedAgain() {
    let (call, scheduler, enforcer) = make()
    call.terminateAccepted = false
    call.staysUp = true
    XCTAssertTrue(enforcer.entered(.streamsRunning))
    XCTAssertEqual(call.endings, [.allTerminated])
    for tries in 2...5 {
      XCTAssertEqual(scheduler.pending.map(\.seconds), [1])
      scheduler.runNext()
      XCTAssertEqual(call.asked.filter { $0 == "terminateAll" }.count, tries)
    }
    call.staysUp = false
    scheduler.runNext()
    XCTAssertTrue(call.hasEnded)
    XCTAssertTrue(scheduler.pending.isEmpty)
    XCTAssertFalse(enforcer.retryPending)
  }

  func testACallStillUpAfterItsEndWasAcceptedIsTriedAgain() {
    let (call, scheduler, enforcer) = make()
    call.staysUp = true
    XCTAssertTrue(enforcer.entered(.streamsRunning))
    XCTAssertEqual(call.asked, ["mark", "terminate"])
    scheduler.runNext()
    XCTAssertEqual(call.asked, ["mark", "terminate", "terminate"])
    // It ended by itself meanwhile: the pending look does nothing.
    call.hasEnded = true
    scheduler.runNext()
    XCTAssertEqual(call.asked, ["mark", "terminate", "terminate"])
    XCTAssertTrue(scheduler.pending.isEmpty)
  }

  func testARetryDoesNothingOnceTheCallHasEndedOrIsGone() {
    let scheduler = FakeScheduler()
    var call: FakeCall? = FakeCall()
    call?.terminateAccepted = false
    call?.terminateAllAccepted = false
    let enforcer = MediaSecurity.Enforcer(call: call!, scheduler: scheduler)
    XCTAssertTrue(enforcer.entered(.streamsRunning))
    call?.asked = []
    call?.hasEnded = true
    scheduler.runNext()
    XCTAssertEqual(call?.asked, [])
    XCTAssertFalse(enforcer.retryPending)

    call?.hasEnded = false
    XCTAssertTrue(enforcer.entered(.streamsRunning))
    call = nil
    scheduler.runNext()
    XCTAssertTrue(scheduler.pending.isEmpty)
    XCTAssertFalse(enforcer.entered(.streamsRunning))
  }
}
