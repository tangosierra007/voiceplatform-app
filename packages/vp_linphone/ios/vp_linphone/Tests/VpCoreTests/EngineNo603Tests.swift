import XCTest

@testable import VpCore

/// liblinphone answers 603 when a call that nobody has answered is terminated, and
/// a 6xx on one branch has the edge cancel the user's other phones. So such a call
/// gets 486 (the user ended it) or 480 (this phone is going away), never a
/// terminate. One that was answered ends with BYE.
@MainActor final class EngineNo603Tests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    var n = 0
    calls = EngineCalls(
      host: host, scheduler: clock, clock: { [clock] in clock!.now },
      newId: {
        n += 1
        return "c\(n)"
      })
  }

  @discardableResult private func go(_ leg: EngineFakeLeg, _ states: LpCallState...) -> EngineFakeLeg {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
    }
    return leg
  }
  private func ringing() -> EngineFakeLeg { go(EngineFakeLeg(incoming: true), .incomingReceived) }
  private func up() -> EngineFakeLeg { go(EngineFakeLeg(incoming: true), .incomingReceived, .connected, .streamsRunning) }

  // MARK: The engine goes: a sign-out, `signed_out`, a new device, the app's end

  func testEveryRingingCallIsRefusedBeforeTheEngineStops() {
    let live = up()
    let first = ringing()
    let second = ringing()
    XCTAssertTrue(calls.refuseRinging())
    XCTAssertEqual([first, second, live].map(\.did), [["480"], ["480"], []])
    XCTAssertFalse(calls.refuseRinging(), "once each")
    XCTAssertEqual(first.did, ["480"])
    XCTAssertFalse(calls.refusalsAreOut)
    go(first, .end, .released)
    second.state = .end
    XCTAssertFalse(calls.refusalsAreOut)
    // No delegate any more: only its state says so.
    second.state = .released
    XCTAssertTrue(calls.refusalsAreOut)
    calls.engineStopped()
    XCTAssertEqual(host.events.last { $0.id == "c3" }?.endReason, .local)
    XCTAssertEqual(second.did, ["480"])
  }

  func testAnAnswerThatWaitsIsRefusedToo() throws {
    go(up(), .updatedByRemote)
    let b = ringing()
    try calls.answer("c2")
    clock.advance(0)
    XCTAssertTrue(calls.refuseRinging())
    clock.advance(60)
    XCTAssertEqual(b.did, ["480"], "and never answered after it")
  }

  func testNothingRingsNothingIsWaitedFor() {
    let live = up()
    XCTAssertFalse(calls.refuseRinging())
    XCTAssertTrue(calls.refusalsAreOut)
    XCTAssertEqual(live.did, [])
  }

  /// `signed_out` with a call: the engine stays for one that is up, not for one
  /// that rings.
  func testOnlyRings() {
    XCTAssertFalse(calls.onlyRings)
    let a = ringing()
    XCTAssertTrue(calls.onlyRings)
    let b = up()
    XCTAssertFalse(calls.onlyRings)
    go(b, .end, .released)
    XCTAssertTrue(calls.onlyRings)
    go(a, .connected)
    XCTAssertFalse(calls.onlyRings)
  }

  func testAStopNeverHangs() {
    XCTAssertLessThanOrEqual(EngineExit.refusalLimit, 1)
    var now = 0.0
    XCTAssertFalse(
      EngineExit.drain(limit: EngineExit.refusalLimit, now: { now }, isDone: { false }, turn: { now += 0.01 }))
    XCTAssertEqual(now, EngineExit.refusalLimit, accuracy: 0.02)
  }

  func testTheAppsEnd() {
    let a = ringing()
    let b = ringing()
    b.refuses = ["480"]
    calls.endAll()
    XCTAssertEqual([a, b].map(\.did), [["480"], ["480"]], "silence is better than 603")
  }

  // MARK: Hang up

  func testHangUpWhileTheAnswerWaits() throws {
    go(up(), .updatedByRemote)
    let b = ringing()
    try calls.answer("c2")
    clock.advance(0)
    try calls.hangUp("c2")
    XCTAssertEqual(b.did, ["486"])
    go(b, .end, .released)
    clock.advance(60)
    XCTAssertEqual(b.did, ["486"])
    XCTAssertEqual(host.events.last { $0.id == "c2" }?.endReason, .local)
  }

  func testA486ThatFailsIsSentOnceMore() throws {
    let a = ringing()
    a.refuses = ["486"]
    try calls.hangUp("c1")
    XCTAssertEqual(a.did, ["486"])
    a.refuses = []
    clock.advance(1)
    XCTAssertEqual(a.did, ["486", "486"])
    go(a, .end, .released)
    clock.advance(60)
    XCTAssertEqual(a.did, ["486", "486"])
  }

  func testOneThatCannotBeSentAtAll() throws {
    let a = ringing()
    a.refuses = ["486"]
    try calls.hangUp("c1")
    clock.advance(30)
    XCTAssertFalse(a.did.contains("terminate"))
    // The edge gave up.
    go(a, .end, .released)
    let tries = a.did.count
    clock.advance(60)
    XCTAssertEqual(a.did.count, tries)
  }

  /// From inside liblinphone's callback the command waits a turn.
  func testInsideACallbackAndTheAnswerWentOutAfterAll() throws {
    let a = ringing()
    a.refuses = ["486"]
    try calls.hangUp("c1")
    go(a, .connected, .streamsRunning)
    clock.advance(1)
    XCTAssertEqual(a.did, ["486", "terminate"], "answered: BYE")
  }

  func testAnAnsweredCallEndsWithBye() throws {
    let a = up()
    try calls.hangUp("c1")
    XCTAssertEqual(a.did, ["terminate"])
  }

  /// Every call goes when one without SRTP can't be ended: the ringing ones not
  /// with 603.
  func testEveryCallEndedForOneWithoutEncryption() {
    let other = ringing()
    let plain = EngineFakeLeg(incoming: true)
    plain.encryption = .none
    plain.refuses = ["terminate"]
    go(plain, .incomingReceived, .connected, .streamsRunning)
    clock.advance(5)
    XCTAssertTrue(host.order.contains("terminateAll"))
    XCTAssertEqual(other.did.first, "480")
    XCTAssertFalse(other.did.contains("terminate"))
  }
}
