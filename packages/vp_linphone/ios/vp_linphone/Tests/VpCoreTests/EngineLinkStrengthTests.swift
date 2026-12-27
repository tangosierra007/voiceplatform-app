import XCTest

@testable import VpCore

/// Cases that tool/ios/mutate.py showed no other test would notice going wrong.
@MainActor final class EngineLinkStrengthTests: XCTestCase {
  private final class Host: EngineLinkHost {
    var hasAccount = true
    var registrationState = LpRegistrationState.ok
    var isUnregistering = false
    var hasLiveCall = false
    var did: [String] = []
    var asked: [Bool] = []
    var awake: Bool { asked.last ?? false }
    weak var link: EngineLink?
    /// The Core is up already: only the account is given to it.
    func bringUp() -> Bool {
      did.append("bringUp")
      hasAccount = true
      return true
    }
    func openLink() { did.append("open") }
    func closeLink() { did.append(link?.isOpen == true ? "closed while open" : "close") }
    func refreshRegistration() { did.append("refresh") }
    func pauseRegistration() { did.append("pause") }
    func stopRegistering() { did.append("stopRegistering") }
    func resumeRegistering() { did.append("resumeRegistering") }
    var keptRefusal: Date?
    func keepRefusal(_ at: Date?) { keptRefusal = at }
    func pushCannotConnect() {}
    func keepAwake(_ on: Bool) { asked.append(on) }
    func log(_ message: String) {}
  }

  private var clock: EngineTestClock!
  /// What the user has done to the phone's own clock.
  private var clockError: TimeInterval = 0
  private var host: Host!
  private var link: EngineLink!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = Host()
    link = EngineLink(host: host, scheduler: clock, inFront: true, clock: { [unowned self] in clock.now + clockError })
    host.link = link
    link.engineStarted()
  }

  /// In the background with the connection closed.
  private func asleep() {
    link.enteredBackground()
    clock.advance(EngineLink.closeAfter)
    XCTAssertFalse(link.isOpen)
    host.did = []
  }

  func testIosGivesTimeAgainAfterItRanOut() {
    link.enteredBackground()
    link.timeExpired()
    XCTAssertFalse(host.awake)
    link.push()
    XCTAssertTrue(host.awake, "a push brings its own")

    link.timeExpired()
    link.renew { _ in }
    XCTAssertTrue(host.awake, "so does a background task")

    link.timeExpired()
    link.enteredForeground()
    link.enteredBackground()
    XCTAssertTrue(host.awake, "and leaving the app")
  }

  /// Each is a background task of iOS's, which would have to be ended as well.
  func testTimeIsAskedForOnce() {
    link.enteredBackground()
    link.push()
    host.hasLiveCall = true
    link.callArrived()
    link.callsChanged()
    XCTAssertEqual(host.asked, [true])
  }

  func testAPushOpensTheConnectionOfACoreThatIsUpWithNoAccount() {
    asleep()
    host.hasAccount = false
    link.push()
    XCTAssertEqual(host.did, ["bringUp", "open"])
  }

  func testTheFirstOfTwoRenewalsHearsThatItIsOver() {
    asleep()
    host.registrationState = .progress
    var heard: [String] = []
    link.renew { heard.append("first \($0)") }
    link.renew { heard.append("second \($0)") }
    XCTAssertEqual(heard, ["first false"])
    host.registrationState = .ok
    link.registrationChanged(.ok, canRetry: false)
    clock.advance(0)
    XCTAssertEqual(heard, ["first false", "second true"])
  }

  func testARenewalLeavesTheConnectionToACallThatStartedMeanwhile() {
    asleep()
    host.registrationState = .progress
    var heard: [Bool] = []
    link.renew { heard.append($0) }
    host.hasLiveCall = true
    link.callsChanged()
    link.registrationChanged(.ok, canRetry: false)
    clock.advance(60)
    XCTAssertEqual(heard, [true])
    XCTAssertEqual(host.did, ["open"])
  }

  func testARetryThatShouldNotReplaceTheConnectionAnyMore() async throws {
    for change in ["registered", "in a call"] {
      try await setUp()
      asleep()
      host.registrationState = .failed
      link.push()
      link.registrationChanged(.failed, canRetry: true)
      if change == "registered" { host.registrationState = .ok } else { host.hasLiveCall = true }
      host.did = []
      clock.advance(EngineLink.retryAfter)
      XCTAssertEqual(host.did, change == "registered" ? [] : ["refresh"], "\(change): never a new connection")
    }
  }

  /// Otherwise the account that liblinphone clears is taken for a lost network.
  func testTheLinkCountsAsClosedBeforeItIs() {
    link.enteredBackground()
    clock.advance(EngineLink.closeAfter)
    XCTAssertEqual(host.did, ["close"])
  }

  func testACallTheLinkHasNotHeardOfKeepsItsConnection() {
    link.enteredBackground()
    host.hasLiveCall = true
    clock.advance(60)
    XCTAssertEqual(host.did, [])
  }

  func testARenewalOnItsWayHoldsTheClosing() {
    host.registrationState = .refreshing
    link.enteredBackground()
    clock.advance(EngineLink.closeAfter)
    XCTAssertEqual(host.did, [])
    host.registrationState = .ok
    clock.advance(1)
    XCTAssertEqual(host.did, ["close"])
  }

  func testNoCallCameAndTheAppIsInFrontByNow() {
    asleep()
    link.push()
    link.enteredForeground()
    host.did = []
    clock.advance(60)
    XCTAssertEqual(host.did, [])
    XCTAssertFalse(link.wakeInProgress)
  }

  // MARK: Trying again, and an account that was refused

  private func fail(canRetry: Bool = true) {
    host.registrationState = .failed
    link.registrationChanged(.failed, canRetry: canRetry)
  }

  func testTwoFailuresAtOnceBringOneTry() {
    fail()
    fail()
    clock.advance(EngineLink.retryAfter)
    XCTAssertEqual(host.did, ["refresh"])
  }

  /// Each of these comes in the second before the try.
  func testATryThatIsNotWantedAnyMore() async throws {
    let changes: [(String, () -> Void)] = [
      ("the account has gone", { [unowned self] in host.hasAccount = false }),
      ("the engine has stopped", { [unowned self] in link.engineStopped() }),
      ("a push registers", { [unowned self] in link.push() }),
      ("refused, with a call up", { [unowned self] in
        host.hasLiveCall = true
        link.callsChanged()
        fail(canRetry: false)
        clock.advance(0)
      }),
    ]
    for (what, change) in changes {
      try await setUp()
      fail()
      change()
      host.did = []
      clock.advance(EngineLink.retryAfter)
      XCTAssertEqual(host.did, [], what)
    }
  }

  func testNoTryOnAClosedConnection() {
    asleep()
    host.hasLiveCall = true
    fail()
    clock.advance(EngineLink.retryAfter)
    XCTAssertEqual(host.did, [])
  }

  func testARefusedSignOutDuringAPushIsNotTriedAgain() {
    asleep()
    link.push()
    host.did = []
    host.isUnregistering = true
    fail(canRetry: false)
    clock.advance(EngineLink.retryAfter)
    XCTAssertEqual(host.did, [])
  }

  func testAnAccountThatWorksAgainKeepsItsConnection() {
    host.hasLiveCall = true
    link.callsChanged()
    fail(canRetry: false)
    clock.advance(0)
    host.registrationState = .ok
    link.registrationChanged(.ok, canRetry: false)
    host.did = []
    host.hasLiveCall = false
    link.callsChanged()
    XCTAssertEqual(host.did, [])
    XCTAssertTrue(link.isOpen)
  }

  func testAClockSetBackDoesNotShutPushesOut() {
    fail(canRetry: false)
    clock.advance(0)
    host.did = []
    clockError = -3600
    link.push()
    XCTAssertEqual(host.did, ["open"])
  }

  func testAPushAfterTheRestKeepsItsConnectionUntilTheAnswer() {
    fail(canRetry: false)
    clock.advance(EngineLink.refusalRest)
    link.push()
    host.did = []
    link.callsChanged()
    XCTAssertEqual(host.did, [])
  }
}
