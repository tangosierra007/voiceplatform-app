import XCTest

@testable import VpCore

/// liblinphone and the platform's edge, as far as signing in goes. By
/// belle-sip's source (refresher.c): a REGISTER goes out when the connection
/// opens and when the network changes, an account that failed is tried again
/// after 45 to 75 s for as long as nobody pauses it, and a refused password is
/// sent twice for each try.
@MainActor private final class FakeEdge: EngineLinkHost {
  enum Answer { case ok, refused, broken }

  let clock: EngineTestClock
  weak var link: EngineLink?
  var answer = Answer.ok
  var hasAccount = true
  var registrationState = LpRegistrationState.ok
  var isUnregistering = false
  var hasLiveCall = false
  private(set) var did: [String] = []
  private(set) var failedSignIns: [Date] = []
  private(set) var registers = 0
  private var connected = true
  private var stopTimer: (() -> Void)?

  init(_ clock: EngineTestClock) { self.clock = clock }

  func bringUp() -> Bool {
    hasAccount = true
    return true
  }
  func openLink() {
    did.append("open")
    connected = true
    networkUp()
  }
  func closeLink() {
    did.append("close")
    connected = false
    stopTimer?()
    registrationState = .none
  }
  func refreshRegistration() {
    did.append("refresh")
    register()
  }
  func pauseRegistration() {
    did.append("pause")
    stopTimer?()
  }
  /// liblinphone un-REGISTERs an account that failed and is told not to
  /// register, with the refused password (`Account::unregister`).
  func stopRegistering() {
    registering = false
    if registrationState == .failed || registrationState == .ok { failedSignIns += [clock.now, clock.now] }
  }
  func resumeRegistering() {
    registering = true
    if connected { register() }
  }
  private var registering = true
  /// In the keychain with the account, so it is there after the app has ended.
  var keptRefusal: Date?
  func keepRefusal(_ at: Date?) { keptRefusal = at }
  func pushCannotConnect() { ghosts += 1 }
  private(set) var ghosts = 0

  func keepAwake(_ on: Bool) {}
  func log(_ message: String) {}

  func forget() { did = [] }

  /// From one network to another: down, then up, in the same instant.
  func changeNetwork() {
    if registering {
      stopTimer?()
      registrationState = .none
    }
    link?.networkChanged(false)
    networkUp()
  }

  /// Another network, or the first.
  func networkUp() {
    guard connected else { return }
    link?.networkChanged(true)
    register()
  }

  private func register() {
    guard registering else { return }
    registers += 1
    stopTimer?()
    registrationState = .progress
    let given = answer
    _ = clock.after(0.1) { [self] in
      // Closed meanwhile.
      guard connected else { return }
      switch given {
      case .ok: registrationState = .ok
      case .refused:
        failedSignIns += [clock.now, clock.now]
        registrationState = .failed
      case .broken: registrationState = .failed
      }
      if given != .ok { stopTimer = clock.after(60) { [self] in register() } }
      link?.registrationChanged(registrationState, canRetry: given == .broken)
    }
  }

  /// The most failed sign-ins there were in any 10 minutes.
  var worstTenMinutes: Int {
    failedSignIns.map { first in
      failedSignIns.filter { $0 >= first && $0.timeIntervalSince(first) < 600 }.count
    }.max() ?? 0
  }
}

/// Trying again after a change of network, and seldom with a refused password.
@MainActor final class EngineLinkRetryTests: XCTestCase {
  private var clock: EngineTestClock!
  private var edge: FakeEdge!
  private var link: EngineLink!

  override func setUp() async throws {
    clock = EngineTestClock()
    edge = FakeEdge(clock)
    link = EngineLink(host: edge, scheduler: clock, inFront: true, clock: { [clock] in clock!.now })
    edge.link = link
    link.engineStarted()
  }

  private func startCall() {
    edge.hasLiveCall = true
    link.callsChanged()
  }

  // MARK: Trying again

  func testDuringACallAFailedRegistrationIsTriedAgainAfterASecond() {
    startCall()
    link.enteredBackground()
    edge.answer = .broken
    edge.networkUp()
    clock.advance(0.1)
    XCTAssertEqual(edge.registrationState, .failed)
    edge.answer = .ok
    clock.advance(0.9)
    XCTAssertEqual(edge.did, [])
    clock.advance(0.2)
    XCTAssertEqual(edge.did, ["refresh"], "and the connection isn't replaced")
    XCTAssertEqual(edge.registrationState, .ok)
    clock.advance(300)
    XCTAssertEqual(edge.did, ["refresh"])
  }

  /// A second caller's push is a wake of its own, for 25 s. The first call still
  /// needs its registration: with no sound for 30 s it ends.
  func testDuringACallAlsoWhileAPushWaitsForItsInvite() {
    startCall()
    link.enteredBackground()
    link.push()
    clock.advance(1)
    XCTAssertTrue(link.wakeInProgress)
    edge.forget()
    edge.answer = .broken
    edge.networkUp()
    clock.advance(0.1)
    XCTAssertEqual(edge.registrationState, .failed)
    edge.answer = .ok
    clock.advance(1.2)
    XCTAssertEqual(edge.did, ["refresh"], "and the call keeps its connection")
    XCTAssertEqual(edge.registrationState, .ok)
  }

  func testInFrontWithNoCallToo() {
    edge.answer = .broken
    edge.networkUp()
    clock.advance(1.1)
    XCTAssertEqual(edge.did, ["refresh"])
  }

  func testThreeTriesForAChangeOfNetworkAndNotForAFailure() {
    startCall()
    edge.answer = .broken
    edge.networkUp()
    clock.advance(30)
    XCTAssertEqual(edge.did, ["refresh", "refresh", "refresh"])
    // liblinphone goes on by itself. Its failures give us no new tries.
    clock.advance(600)
    XCTAssertEqual(edge.did.count, 3)
    edge.networkUp()
    clock.advance(30)
    XCTAssertEqual(edge.did.count, 6)
  }

  func testASuccessInBetweenGivesNoNewTries() {
    for _ in 0..<5 {
      // Past the answer to the try before.
      clock.advance(1)
      edge.registrationState = .failed
      link.registrationChanged(.failed, canRetry: true)
      clock.advance(1)
      edge.registrationState = .ok
      link.registrationChanged(.ok, canRetry: false)
    }
    XCTAssertEqual(edge.did.count, EngineLink.maxRetries)
  }

  func testTheNetworkGoingIsNotAChangeToTryOn() {
    edge.answer = .broken
    edge.networkUp()
    clock.advance(30)
    link.networkChanged(false)
    link.registrationChanged(.failed, canRetry: true)
    clock.advance(30)
    XCTAssertEqual(edge.did.count, 3)
  }

  func testNotWhenItIsRegisteringAlready() {
    edge.registrationState = .failed
    link.registrationChanged(.failed, canRetry: true)
    edge.registrationState = .progress
    clock.advance(2)
    XCTAssertEqual(edge.did, [])
  }

  func testNotOnceTheAppHasGoneToTheBackground() {
    edge.registrationState = .failed
    link.registrationChanged(.failed, canRetry: true)
    link.enteredBackground()
    clock.advance(2)
    XCTAssertEqual(edge.did, [])
  }

  func testNotDuringASignOut() {
    edge.isUnregistering = true
    edge.registrationState = .failed
    link.registrationChanged(.failed, canRetry: true)
    clock.advance(2)
    XCTAssertEqual(edge.did, [])
  }

  func testAWaitingCallAddsNoTryToOursAboutToGo() {
    edge.registrationState = .failed
    link.registrationChanged(.failed, canRetry: true)
    link.callWaiting(canRetry: true)
    XCTAssertEqual(edge.did, [])
    clock.advance(1)
    XCTAssertEqual(edge.did, ["refresh"])
  }

  // MARK: A refused account

  func testARefusedAccountIsLeftAlone() {
    edge.answer = .refused
    edge.networkUp()
    clock.advance(1)
    XCTAssertEqual(edge.did, ["pause", "close"])
    let tries = edge.registers
    clock.advance(3600)
    // Everything that would register.
    edge.networkUp()
    link.enteredBackground()
    link.enteredForeground()
    link.use()
    link.callWaiting(canRetry: true)
    clock.advance(3600)
    XCTAssertEqual(edge.registers, tries)
    XCTAssertEqual(edge.did, ["pause", "close"])
  }

  func testNewCredentialsRegisterAtOnce() {
    edge.answer = .refused
    edge.networkUp()
    clock.advance(1)
    edge.answer = .ok
    link.accountGiven()
    link.use()
    clock.advance(1)
    XCTAssertEqual(edge.did, ["pause", "close", "open"])
    XCTAssertEqual(edge.registrationState, .ok)
    link.enteredBackground()
    clock.advance(5)
    link.enteredForeground()
    XCTAssertEqual(edge.did.suffix(2), ["close", "open"])
  }

  func testCredentialsThatComeAsTheRefusalDoes() {
    edge.registrationState = .failed
    link.registrationChanged(.failed, canRetry: false)
    link.accountGiven()
    clock.advance(1)
    XCTAssertEqual(edge.did, [], "the new account isn't closed for the old one")
  }

  func testDuringACallItIsPausedAndClosedAfterwards() {
    startCall()
    edge.answer = .refused
    edge.networkUp()
    clock.advance(300)
    XCTAssertEqual(edge.did, ["pause"], "the call may still have sound")
    XCTAssertEqual(edge.failedSignIns.count, 2)
    edge.hasLiveCall = false
    link.callsChanged()
    XCTAssertEqual(edge.did.last, "close")
  }

  func testAPushTriesARefusedAccountOnlyAfterItsRest() {
    link.enteredBackground()
    clock.advance(5)
    edge.answer = .refused
    link.push()
    clock.advance(1)
    XCTAssertEqual(edge.failedSignIns.count, 2)
    clock.advance(EngineLink.refusalRest - 60)
    link.push()
    clock.advance(1)
    XCTAssertEqual(edge.failedSignIns.count, 2)
    XCTAssertFalse(link.isOpen)
    clock.advance(60)
    edge.answer = .ok
    link.push()
    clock.advance(1)
    XCTAssertEqual(edge.registrationState, .ok, "the platform takes it again")
  }

  func testTheBackgroundTaskLeavesItAloneToo() {
    link.enteredBackground()
    clock.advance(5)
    edge.answer = .refused
    link.push()
    clock.advance(60)
    let tries = edge.registers
    var renewed: [Bool] = []
    link.renew { renewed.append($0) }
    XCTAssertEqual(renewed, [false])
    XCTAssertEqual(edge.registers, tries)
  }

  /// The refusal to a sign-out's own un-REGISTER says nothing about the next one.
  func testARefusedSignOutIsNotARefusedAccount() {
    edge.isUnregistering = true
    edge.registrationState = .failed
    link.registrationChanged(.failed, canRetry: false)
    clock.advance(1)
    XCTAssertEqual(edge.did, [])
  }

  // MARK: A bad day

  /// Two hours of the worst day: calls pushed every 20 s, the app opened and
  /// left, the network changing, a background task.
  func testNoMoreThanTwoFailedSignInsInAnyTenMinutes() {
    edge.answer = .refused
    link.enteredBackground()
    clock.advance(5)
    for i in 0..<360 {
      link.push()
      clock.advance(4)
      if i % 3 == 0 { edge.networkUp() }
      link.enteredForeground()
      clock.advance(4)
      if i % 5 == 0 { link.callWaiting(canRetry: true) }
      link.enteredBackground()
      if i % 7 == 0 { link.renew { _ in } }
      clock.advance(12)
    }
    XCTAssertGreaterThan(edge.failedSignIns.count, 2, "it does try again after a rest")
    XCTAssertLessThanOrEqual(edge.worstTenMinutes, 2)
  }

  func testWithALiveCallOnlyAChangeOfNetworkTriesARefusedAccount() {
    startCall()
    edge.answer = .refused
    edge.networkUp()
    clock.advance(1800)
    XCTAssertEqual(edge.failedSignIns.count, 2)
  }

  /// A call in a car, or at the edge of the office's Wi-Fi.
  func testWithALiveCallChangesOfNetworkStayInsideTheLimit() {
    startCall()
    edge.answer = .refused
    edge.networkUp()
    clock.advance(1)
    for _ in 0..<20 {
      edge.changeNetwork()
      clock.advance(25)
    }
    XCTAssertLessThanOrEqual(edge.worstTenMinutes, 2)
    // New credentials are a new account.
    edge.answer = .ok
    link.accountGiven()
    edge.resumeRegistering()
    clock.advance(1)
    XCTAssertEqual(edge.registrationState, .ok)
    edge.changeNetwork()
    clock.advance(1)
    XCTAssertEqual(edge.registrationState, .ok, "and it follows the network again")
  }

  func testAfterItsRestAPushRegistersAnAccountThatWasStopped() {
    for callIsUp in [true, false] {
      clock = EngineTestClock()
      startAgain(kept: nil)
      startCall()
      edge.answer = .refused
      edge.networkUp()
      clock.advance(1)
      edge.changeNetwork()
      link.enteredBackground()
      if !callIsUp {
        edge.hasLiveCall = false
        link.callsChanged()
      }
      clock.advance(EngineLink.refusalRest)
      edge.answer = .ok
      let before = edge.registers
      link.push()
      clock.advance(1)
      XCTAssertEqual(edge.registrationState, .ok, "call up: \(callIsUp)")
      XCTAssertEqual(edge.registers, before + 1, "once. Call up: \(callIsUp)")
    }
  }

  // MARK: The app has ended meanwhile

  /// iOS ended the app, and a push starts it: nothing but the keychain is left.
  private func startAgain(kept: Date?) {
    edge = FakeEdge(clock)
    edge.keptRefusal = kept
    link = EngineLink(host: edge, scheduler: clock, inFront: true, clock: { [clock] in clock!.now })
    edge.link = link
    link.engineStarted()
  }

  private func pushStartsTheApp(kept: Date?, answer: FakeEdge.Answer = .refused) {
    startAgain(kept: kept)
    edge.hasAccount = false
    edge.answer = answer
    edge.registrationState = .none
    link.enteredBackground()
    clock.advance(5)
    link.push()
    clock.advance(1)
  }

  func testAClosedPhoneWithARefusedPasswordStaysInsideTheLimit() {
    pushStartsTheApp(kept: nil)
    var failed = edge.failedSignIns
    XCTAssertEqual(failed.count, 2)
    for _ in 0..<20 {
      clock.advance(30)
      pushStartsTheApp(kept: edge.keptRefusal)
      failed += edge.failedSignIns
      if edge.failedSignIns.isEmpty { XCTAssertEqual(edge.ghosts, 1, "the call on the screen ends now") }
    }
    let worst = failed.map { first in failed.filter { $0 >= first && $0.timeIntervalSince(first) < 600 }.count }.max()
    XCTAssertEqual(worst, 2)
    XCTAssertGreaterThan(failed.count, 2, "it does try again after its rest")
  }

  func testTheRefusalIsForgottenOnceTheAccountWorksOrThereIsAnother() {
    pushStartsTheApp(kept: nil)
    XCTAssertNotNil(edge.keptRefusal)
    clock.advance(EngineLink.refusalRest)
    pushStartsTheApp(kept: edge.keptRefusal, answer: .ok)
    XCTAssertEqual(edge.registrationState, .ok)
    XCTAssertNil(edge.keptRefusal)
  }

  func testAKeptRefusalFromTheFutureDoesNotCount() {
    pushStartsTheApp(kept: clock.now.addingTimeInterval(86_400), answer: .ok)
    XCTAssertEqual(edge.registrationState, .ok)
    XCTAssertEqual(edge.ghosts, 0)
  }

  /// The background task as well: it would be the first after a start.
  func testARenewalObeysTheKeptRefusal() {
    startAgain(kept: clock.now)
    edge.hasAccount = false
    link.enteredBackground()
    clock.advance(60)
    var renewed: [Bool] = []
    link.renew { renewed.append($0) }
    XCTAssertEqual(renewed, [false])
    XCTAssertEqual(edge.registers, 0)
  }

  /// The push that met the refusal is on the screen too.
  func testTheCallEndsWhenItsOwnPushIsRefused() {
    pushStartsTheApp(kept: nil)
    XCTAssertEqual(edge.ghosts, 1)
  }

  // MARK: What counts as refused

  func testWhichAnswersAreARefusal() {
    func canRetry(_ code: Int, _ reason: LpReason = .none) -> Bool {
      EngineRegistration.canRetry(
        EngineRegistration.event(.failed, code: code, reason: reason, phrase: nil, linkOpen: true)?.failure)
    }
    for code in [401, 403, 404, 407, 410, 484, 603, 604] { XCTAssertFalse(canRetry(code), "\(code)") }
    for code in [0, 408, 423, 429, 480, 491, 500, 502, 503, 504, 555] { XCTAssertTrue(canRetry(code), "\(code)") }
    XCTAssertTrue(canRetry(0, .ioError))
    XCTAssertFalse(canRetry(0, .forbidden))
  }
}
