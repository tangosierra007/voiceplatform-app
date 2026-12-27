import XCTest

@testable import VpCore

@MainActor final class EngineUnregisterTests: XCTestCase {
  private var clock: EngineTestClock!
  private var unregister: EngineUnregister!
  private var did: [String] = []

  override func setUp() async throws {
    clock = EngineTestClock()
    did = []
    unregister = EngineUnregister(scheduler: clock) { [unowned self] in did.append("forget") }
  }

  private func begin(sent: Bool = true) {
    XCTAssertTrue(unregister.wait { [unowned self] in did.append("done") })
    if sent { unregister.sent() }
  }

  func testAnyAnswerEndsItAtOnceButNotInsideTheCallback() {
    // None: refused by 403 or 404.
    for answer in [LpRegistrationState.cleared, .failed, .none] {
      did = []
      begin()
      unregister.changed(answer)
      XCTAssertEqual(did, [], "\(answer)")
      clock.advance(0)
      XCTAssertEqual(did, ["forget", "done"], "\(answer)")
      XCTAssertFalse(unregister.isWaiting)
      XCTAssertEqual(clock.pending, 0, "no limit left running")
    }
  }

  func testANoneFromBeforeItWasSentIsNotItsAnswer() {
    begin(sent: false)
    unregister.changed(.none)
    clock.advance(1)
    XCTAssertEqual(did, [])
    unregister.sent()
    clock.advance(1)
    XCTAssertEqual(did, [], "nor is it remembered")
    unregister.changed(.none)
    clock.advance(0)
    XCTAssertEqual(did, ["forget", "done"])
  }

  func testNoAnswerEndsItAtTheLimitSentOrNot() {
    for sent in [true, false] {
      did = []
      begin(sent: sent)
      clock.advance(EngineUnregister.limit - 0.1)
      XCTAssertEqual(did, [])
      clock.advance(0.1)
      XCTAssertEqual(did, ["forget", "done"])
    }
    XCTAssertEqual(EngineUnregister.limit, 5)
  }

  func testOtherStatesAreNoAnswer() {
    begin()
    for state in [LpRegistrationState.ok, .progress, .refreshing, .unknown] { unregister.changed(state) }
    clock.advance(1)
    XCTAssertEqual(did, [])
  }

  func testASecondSignOutWaitsForTheSameUnregister() {
    begin()
    XCTAssertFalse(unregister.wait { [unowned self] in did.append("second") })
    unregister.changed(.none)
    clock.advance(0)
    XCTAssertEqual(did, ["forget", "done", "second"])
  }

  func testNothingFromOneSignOutEndsTheNext() {
    begin()
    unregister.changed(.failed)
    // The engine stops before that is dealt with, and somebody signs in and out again.
    unregister.finish()
    did = []
    begin(sent: false)
    unregister.changed(.none)
    clock.advance(1)
    XCTAssertEqual(did, [])
    clock.advance(EngineUnregister.limit)
    XCTAssertEqual(did, ["forget", "done"])
  }

  func testWithNobodyWaitingNothingIsForgotten() {
    unregister.sent()
    unregister.changed(.none)
    unregister.changed(.failed)
    unregister.finish()
    clock.advance(10)
    XCTAssertEqual(did, [])
    begin(sent: false)
    unregister.changed(.none)
    clock.advance(1)
    XCTAssertEqual(did, [], "sent() with nobody waiting isn't kept for the next one")
  }
}
