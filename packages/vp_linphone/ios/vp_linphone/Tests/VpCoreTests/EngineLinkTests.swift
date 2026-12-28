import XCTest

@testable import VpCore

@MainActor private final class FakeLinkHost: EngineLinkHost {
  weak var link: EngineLink?
  var hasAccount = true
  var registrationState = LpRegistrationState.ok
  var isUnregistering = false
  var hasLiveCall = false
  var stored = true
  var did: [String] = []
  var awake = false

  func bringUp() -> Bool {
    did.append("bringUp")
    guard stored else { return false }
    link?.engineStarted()
    hasAccount = true
    registrationState = .progress
    return true
  }
  func openLink() {
    did.append("open")
    registrationState = .progress
  }
  func closeLink() {
    did.append("close")
    registrationState = .none
  }
  func refreshRegistration() { did.append("refresh") }
  func pauseRegistration() { did.append("pause") }
  func stopRegistering() { did.append("stopRegistering") }
  func resumeRegistering() { did.append("resumeRegistering") }
  var keptRefusal: Date?
  func keepRefusal(_ at: Date?) { keptRefusal = at }
  func pushCannotConnect() {}
  func keepAwake(_ on: Bool) { awake = on }
  func log(_ message: String) {}
}

@MainActor final class EngineLinkTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: FakeLinkHost!
  private var link: EngineLink!

  private func make(inFront: Bool = true, running: Bool = true) {
    clock = EngineTestClock()
    host = FakeLinkHost()
    link = EngineLink(host: host, scheduler: clock, inFront: inFront, clock: { [clock] in clock!.now })
    host.link = link
    if running { link.engineStarted() }
  }

  override func setUp() async throws { make() }

  // MARK: Background and foreground

  func testClosesInTheBackgroundAndOpensInFront() {
    link.enteredBackground()
    XCTAssertTrue(host.awake, "iOS would suspend the app before it could close")
    clock.advance(4.9)
    XCTAssertEqual(host.did, [])
    clock.advance(0.1)
    XCTAssertEqual(host.did, ["close"])
    XCTAssertFalse(host.awake)
    XCTAssertFalse(link.isOpen)
    link.enteredForeground()
    XCTAssertEqual(host.did, ["close", "open"])
  }

  func testAQuickLookAtAnotherAppChangesNothing() {
    link.enteredBackground()
    clock.advance(3)
    link.enteredForeground()
    clock.advance(60)
    XCTAssertEqual(host.did, [])
    XCTAssertFalse(host.awake)
  }

  func testSuspendedBeforeItCouldClose() {
    link.enteredBackground()
    clock.suspended = true
    clock.advance(600)
    clock.suspended = false
    link.enteredForeground()
    XCTAssertEqual(host.did, ["close", "open"], "that connection can't be trusted")
  }

  func testARegisterOnItsWayHoldsTheClosingButNotForever() {
    host.registrationState = .progress
    link.enteredBackground()
    clock.advance(6)
    XCTAssertEqual(host.did, [])
    host.registrationState = .ok
    clock.advance(1)
    XCTAssertEqual(host.did, ["close"])

    make()
    host.registrationState = .progress
    link.enteredBackground()
    clock.advance(21)
    XCTAssertEqual(host.did, ["close"])
  }

  func testASignOutOnItsWayHoldsTheClosing() {
    host.isUnregistering = true
    link.enteredBackground()
    clock.advance(8)
    XCTAssertEqual(host.did, [])
  }

  func testNeverClosedDuringACall() {
    host.hasLiveCall = true
    link.callsChanged()
    link.enteredBackground()
    clock.advance(600)
    XCTAssertEqual(host.did, [])
    link.enteredForeground()
    link.enteredBackground()
    XCTAssertEqual(host.did, [])
    host.hasLiveCall = false
    link.callsChanged()
    clock.advance(5)
    XCTAssertEqual(host.did, ["close"], "the call ended with the app in the background")
  }

  func testACallThatStartsWhileClosingIsPlannedStopsIt() {
    link.enteredBackground()
    clock.advance(2)
    host.hasLiveCall = true
    link.callsChanged()
    clock.advance(60)
    XCTAssertEqual(host.did, [])
    XCTAssertTrue(host.awake, "ringing or dialling has no audio to keep the app running")
  }

  func testTimeUpClosesAtOnceUnlessThereIsACall() {
    link.enteredBackground()
    clock.advance(1)
    link.timeExpired()
    XCTAssertEqual(host.did, ["close"])
    XCTAssertFalse(host.awake)

    make()
    host.hasLiveCall = true
    link.callsChanged()
    link.enteredBackground()
    XCTAssertTrue(host.awake)
    link.timeExpired()
    XCTAssertEqual(host.did, [])
    XCTAssertFalse(host.awake)
    link.callsChanged()
    XCTAssertFalse(host.awake, "not asked for again straight away")
  }

  func testUsingItInTheBackgroundOpensItForAWhile() {
    link.enteredBackground()
    clock.advance(5)
    host.did = []
    link.use()
    XCTAssertEqual(host.did, ["open"])
    host.registrationState = .ok
    clock.advance(5)
    XCTAssertEqual(host.did, ["open", "close"])
  }

  func testUsingItInFrontDoesNothing() {
    link.use()
    clock.advance(60)
    XCTAssertEqual(host.did, [])
  }

  // MARK: Push wakes

  func testAPushOnAClosedConnectionOpensIt() {
    link.enteredBackground()
    clock.advance(5)
    host.did = []
    link.push()
    XCTAssertEqual(host.did, ["open"])
    XCTAssertTrue(host.awake)
    XCTAssertTrue(link.wakeInProgress)
  }

  func testAPushOnAnOpenConnectionInTheBackgroundReplacesIt() {
    link.enteredBackground()
    clock.advance(1)
    link.push()
    XCTAssertEqual(host.did, ["close", "open"])
  }

  func testAPushInFrontOrInACallOnlyRefreshes() {
    link.push()
    XCTAssertEqual(host.did, ["refresh"])

    make()
    host.hasLiveCall = true
    link.enteredBackground()
    link.push()
    XCTAssertEqual(host.did, ["refresh"], "never replaced under a call")
  }

  func testAPushThatStartedTheApp() {
    make(inFront: false, running: false)
    host.hasAccount = false
    link.push()
    XCTAssertEqual(host.did, ["bringUp"])
    XCTAssertTrue(host.awake)
    clock.advance(20)
    XCTAssertEqual(host.did, ["bringUp"], "still waiting for the call")
  }

  func testAPushWithNobodySignedIn() {
    make(inFront: false, running: false)
    host.hasAccount = false
    host.stored = false
    link.push()
    XCTAssertFalse(link.wakeInProgress)
    XCTAssertFalse(host.awake)
  }

  func testNoCallAfterAPushClosesAgain() {
    link.enteredBackground()
    clock.advance(5)
    link.push()
    host.registrationState = .ok
    host.did = []
    clock.advance(25)
    XCTAssertEqual(host.did, ["close"])
    XCTAssertFalse(host.awake)
    XCTAssertFalse(link.wakeInProgress)
  }

  func testTheCallTakesOverFromTheWake() {
    link.enteredBackground()
    clock.advance(5)
    link.push()
    host.did = []
    host.registrationState = .ok
    host.hasLiveCall = true
    link.callArrived()
    link.callsChanged()
    clock.advance(120)
    XCTAssertEqual(host.did, [])
    host.hasLiveCall = false
    link.callsChanged()
    clock.advance(5)
    XCTAssertEqual(host.did, ["close"])
  }

  /// Its first try and every retry.
  private func failEveryTry() {
    for _ in 0...EngineLink.maxRetries {
      host.registrationState = .failed
      link.registrationChanged(.failed, canRetry: true)
      clock.advance(EngineLink.retryAfter)
    }
    XCTAssertTrue(link.wakeInProgress)
    XCTAssertEqual(host.registrationState, .failed)
    host.did = []
  }

  func testASecondPushAfterTheRetriesRanOutConnectsAgain() {
    link.enteredBackground()
    link.push()
    failEveryTry()
    link.push()
    XCTAssertEqual(host.did, ["close", "open"])
    host.did = []
    for n in 1...EngineLink.maxRetries {
      host.registrationState = .failed
      link.registrationChanged(.failed, canRetry: true)
      clock.advance(EngineLink.retryAfter)
      XCTAssertEqual(host.did.count, 2 * n, "all its retries again")
    }
  }

  func testASecondPushDuringACallOnlyRefreshes() {
    link.enteredBackground()
    link.push()
    failEveryTry()
    host.hasLiveCall = true
    link.push()
    XCTAssertEqual(host.did, ["refresh"], "never replaced under a call")
  }

  func testASecondPushDoesNotThrowAwayTheFirstOnesRegister() {
    link.enteredBackground()
    clock.advance(5)
    link.push()
    host.did = []
    clock.advance(1)
    link.push()
    XCTAssertEqual(host.did, [], "the REGISTER is on its way")
    host.registrationState = .ok
    link.push()
    XCTAssertEqual(host.did, ["refresh"])
    clock.advance(24)
    XCTAssertTrue(link.wakeInProgress, "the wait starts again")
  }

  func testAFailedRegisterDuringAWakeIsTriedAgainThreeTimes() {
    link.enteredBackground()
    clock.advance(5)
    link.push()
    host.did = []
    for _ in 0..<5 {
      host.registrationState = .failed
      link.registrationChanged(.failed, canRetry: true)
      clock.advance(1)
    }
    XCTAssertEqual(host.did, ["close", "open", "close", "open", "close", "open"])
  }

  // MARK: The platform's API gives no answer

  func testTheStoredAccountRegistersOnceInTheOpenApp() {
    make()
    (host.hasAccount, host.registrationState) = (false, .none)
    XCTAssertTrue(link.useStored())
    XCTAssertTrue(link.useStored())
    XCTAssertEqual(host.did, ["bringUp"], "one REGISTER, however often it is asked")
    XCTAssertFalse(link.wakeInProgress, "no call is expected")
  }

  func testNoStoredAccountAndOneInTheCoreSendNothing() {
    make()
    XCTAssertTrue(link.useStored(), "a push registered it")
    XCTAssertEqual(host.did, [])
    (host.hasAccount, host.stored) = (false, false)
    XCTAssertFalse(link.useStored())
  }

  func testAStoredAccountThatWasRefusedIsNeverUsed() {
    make()
    (host.hasAccount, host.registrationState) = (false, .none)
    // By a push, days before iOS ended the app.
    host.keptRefusal = clock.now.addingTimeInterval(-10 * EngineLink.refusalRest)
    XCTAssertFalse(link.useStored())
    clock.advance(EngineLink.refusalRest)
    XCTAssertFalse(link.useStored())
    XCTAssertEqual(host.did, [])
    // The record of a new password has no refusal.
    host.keptRefusal = nil
    XCTAssertTrue(link.useStored())
    link.registrationChanged(.failed, canRetry: false)
    XCTAssertNotNil(host.keptRefusal, "that was the one try")
    XCTAssertFalse(link.useStored())
    XCTAssertEqual(host.did.filter { $0 == "bringUp" }.count, 1)
  }

  func testARefusedPasswordIsNotTriedAgain() {
    link.push()
    host.did = []
    host.registrationState = .failed
    link.registrationChanged(.failed, canRetry: false)
    clock.advance(5)
    XCTAssertEqual(host.did, ["pause", "close"])
  }

  func testAFailureInTheBackgroundWithNoWakeAndNoCallIsLiblinphonesToRetry() {
    link.enteredBackground()
    host.registrationState = .failed
    link.registrationChanged(.failed, canRetry: true)
    clock.advance(4)
    XCTAssertEqual(host.did, [])
  }

  // MARK: Renewing in the background

  private var renewed: [Bool] = []

  private func renew() { link.renew { [unowned self] in self.renewed.append($0) } }

  private func registration(_ state: LpRegistrationState, canRetry: Bool = false) {
    host.registrationState = state
    link.registrationChanged(state, canRetry: canRetry)
  }

  private func closedInTheBackground() {
    link.enteredBackground()
    clock.advance(5)
    host.did = []
  }

  func testARenewalOpensRegistersAndCloses() {
    closedInTheBackground()
    renew()
    XCTAssertEqual(host.did, ["open"])
    XCTAssertTrue(host.awake)
    registration(.ok)
    XCTAssertEqual(host.did, ["open"], "not from inside the callback")
    clock.advance(0)
    XCTAssertEqual(host.did, ["open", "close"])
    XCTAssertEqual(renewed, [true])
    XCTAssertFalse(host.awake)
    clock.advance(60)
    XCTAssertEqual(renewed, [true], "once")
  }

  func testARenewalThatStartedTheApp() {
    make(inFront: false, running: false)
    host.hasAccount = false
    renew()
    XCTAssertEqual(host.did, ["bringUp"])
    registration(.ok)
    clock.advance(0)
    XCTAssertEqual(host.did, ["bringUp", "close"])
    XCTAssertEqual(renewed, [true])
  }

  func testARenewalThatCannotRegister() {
    make(inFront: false, running: false)
    host.hasAccount = false
    host.stored = false
    renew()
    XCTAssertEqual(renewed, [false])
    XCTAssertFalse(host.awake)

    make()
    closedInTheBackground()
    renew()
    registration(.failed)
    clock.advance(0)
    XCTAssertEqual(renewed, [false, false], "a refusal is not tried again")
    XCTAssertEqual(host.did, ["open", "pause", "close"])
  }

  func testARenewalTriesThreeMoreTimesThenGivesUp() {
    closedInTheBackground()
    renew()
    for _ in 0..<4 {
      registration(.failed, canRetry: true)
      clock.advance(1)
    }
    XCTAssertEqual(host.did.filter { $0 == "open" }.count, 4)
    XCTAssertEqual(renewed, [false])
    XCTAssertFalse(link.isOpen)
  }

  func testARenewalWithNoAnswerEndsBeforeIosEndsIt() {
    closedInTheBackground()
    renew()
    clock.advance(20)
    XCTAssertEqual(renewed, [false])
    XCTAssertEqual(host.did, ["open", "close"])
    XCTAssertFalse(host.awake)
  }

  func testIosEndsARenewal() {
    closedInTheBackground()
    renew()
    clock.advance(3)
    link.timeExpired()
    XCTAssertEqual(renewed, [false])
    XCTAssertEqual(host.did, ["open", "close"])
    clock.advance(60)
    XCTAssertEqual(renewed, [false])
  }

  func testAPushDuringARenewalKeepsTheConnection() {
    closedInTheBackground()
    renew()
    link.push()
    registration(.ok)
    clock.advance(6)
    XCTAssertEqual(renewed, [true])
    XCTAssertEqual(host.did, ["open"], "an INVITE is on its way")
    XCTAssertTrue(link.wakeInProgress)
    clock.advance(20)
    XCTAssertEqual(host.did, ["open", "close"])
  }

  func testARenewalDuringAPushUsesItsRegister() {
    closedInTheBackground()
    link.push()
    renew()
    XCTAssertEqual(renewed, [])
    registration(.ok)
    clock.advance(0)
    XCTAssertEqual(renewed, [true])
    renew()
    XCTAssertEqual(renewed, [true, true], "done already")
    XCTAssertEqual(host.did, ["open"])
  }

  func testACallThatArrivesDuringARenewal() {
    closedInTheBackground()
    renew()
    host.registrationState = .ok
    host.hasLiveCall = true
    link.callArrived()
    XCTAssertEqual(renewed, [true])
    clock.advance(60)
    XCTAssertEqual(host.did, ["open"])
  }

  func testNothingToRenewInFrontOrInACall() {
    renew()
    host.hasLiveCall = true
    link.enteredBackground()
    renew()
    XCTAssertEqual(renewed, [true, true])
    XCTAssertEqual(host.did, [])
  }

  func testTheAppOpenedDuringARenewalStaysConnected() {
    closedInTheBackground()
    renew()
    link.enteredForeground()
    registration(.ok)
    clock.advance(60)
    XCTAssertEqual(renewed, [true])
    XCTAssertEqual(host.did, ["open"])
  }

  // MARK: A call waiting for the registration

  func testAWaitingCallOpensOrHurriesTheRegistration() {
    link.callWaiting(canRetry: true)
    XCTAssertEqual(host.did, [], "registered, or on its way")
    host.registrationState = .failed
    link.callWaiting(canRetry: false)
    XCTAssertEqual(host.did, [], "refused: no use")
    link.callWaiting(canRetry: true)
    XCTAssertEqual(host.did, ["refresh"])
    host.hasAccount = false
    link.callWaiting(canRetry: true)
    XCTAssertEqual(host.did, ["refresh"], "the app is about to give one")

    make()
    closedInTheBackground()
    link.callWaiting(canRetry: false)
    XCTAssertEqual(host.did, ["open"])
  }

  // MARK: The Core

  func testStoppingForgetsEverythingAndANewCoreStartsOpen() {
    link.enteredBackground()
    clock.advance(5)
    link.push()
    link.engineStopped()
    host.did = []
    XCTAssertFalse(host.awake)
    clock.advance(60)
    XCTAssertEqual(host.did, [])
    link.enteredForeground()
    XCTAssertEqual(host.did, [], "nothing to open")
    link.engineStarted()
    XCTAssertTrue(link.isOpen)
  }
}
