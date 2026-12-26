import XCTest

@testable import VpCore

/// Cases that tool/ios/mutate.py showed no other test would notice going wrong.
@MainActor final class PushCallStrengthTests: XCTestCase {
  private final class Registry: PushCallRegistering {
    func registerForCalls() {}
  }

  private let token = PushCallToken()
  private var now = Date(timeIntervalSince1970: 1_800_000_000)
  private var logs: [String] = []
  private let registry = Registry()
  private lazy var pushes = PushCallRegistration(
    registry: registry, token: token, clock: { [unowned self] in now }, log: { [unowned self] in logs.append($0) })

  // ---- the token

  func testASignedInLaunchWithNoTokenIsSaid() {
    pushes.launched(signedIn: true)
    now += 200
    XCTAssertNotNil(pushes.supportNote())
  }

  func testATokenWithdrawnWithNobodySignedInIsNotSaid() {
    pushes.launched(signedIn: true)
    pushes.received(Data([1]))
    pushes.signedOut()
    pushes.invalidated()
    now += 200
    XCTAssertNil(pushes.supportNote())
  }

  func testASignInWithATokenIsNotSaid() {
    pushes.launched(signedIn: false)
    pushes.received(Data([1]))
    pushes.signedIn()
    now += 200
    XCTAssertNil(pushes.supportNote())
  }

  func testAnEmptyTokenChangesNothing() {
    pushes.received(Data([1]))
    pushes.received(Data())
    XCTAssertEqual(token.current, "01")
    token.update(Data())
    XCTAssertNil(token.current, "and is never one itself")
  }

  func testTheSameTokenAtEachLaunchIsLoggedOnce() {
    pushes.received(Data([1]))
    pushes.received(Data([1]))
    XCTAssertEqual(logs, ["VoIP token received"])
  }

  func testATokenWithdrawnTwiceStaysAway() {
    pushes.received(Data([7]))
    pushes.invalidated()
    pushes.invalidated()
    pushes.alreadyHad(Data([7]))
    XCTAssertNil(token.current)
  }

  // ---- how old a push is

  func testAPushIsTooOldAfterAMinute() {
    let clock = PushCallClock()
    XCTAssertFalse(clock.isTooOld(50), "slow, and its call may still be there")
    XCTAssertFalse(clock.isTooOld(60))
    XCTAssertTrue(clock.isTooOld(61))
  }

  func testAClockTwoMinutesFastIsLearnt() {
    let clock = PushCallClock()
    XCTAssertTrue(clock.isTooOld(125))
    clock.callCame(age: 120)
    XCTAssertFalse(clock.isTooOld(125))
  }

  func testAPushIdWithSpacesAroundItIsTheSameOne() {
    XCTAssertEqual(PushCallPayload.text(" p1 "), "p1")
  }
}
