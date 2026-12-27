import XCTest

@testable import VpCore

/// The edge forks a held call again for each REGISTER, and liblinphone makes a new
/// call of the second INVITE. One call shows and rings, and it goes on.
@MainActor final class EngineOneInviteTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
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

  private func go(_ leg: EngineFakeLeg, _ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
    }
  }

  private func arriving(_ sipCallId: String?) -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    leg.sipCallId = sipCallId
    leg.headers["X-VP-Push-Id"] = "p1"
    go(leg, .incomingReceived)
    return leg
  }

  /// Nobody is told of it, and only its own branch is ended.
  private func assertHidden(_ copy: EngineFakeLeg, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(copy.did, [], "not inside liblinphone's callback", file: file, line: line)
    clock.advance(0)
    XCTAssertEqual(copy.did, ["486"], file: file, line: line)
    calls.sync()
    go(copy, .end, .released)
    clock.advance(5)
    XCTAssertEqual(copy.did, ["486"], file: file, line: line)
    XCTAssertFalse(kit.told.contains { $0.contains("c2") }, file: file, line: line)
    XCTAssertFalse(host.events.contains { $0.id == "c2" }, file: file, line: line)
  }

  func testWhileTheFirstRings() throws {
    let first = arriving("sip-1")
    let told = kit.told
    assertHidden(arriving("sip-1"))
    XCTAssertEqual(kit.told, told)
    XCTAssertEqual(first.did, [])
    XCTAssertEqual(calls.liveStates, [.incoming])
    try calls.answer("c1")
    XCTAssertEqual(first.did, ["accept"])
  }

  func testWhileTheFirstIsUp() {
    let first = arriving("sip-1")
    go(first, .connected, .streamsRunning)
    host.isMuted = true
    assertHidden(arriving("sip-1"))
    XCTAssertEqual(first.did, [])
    XCTAssertEqual(calls.liveStates, [.connected])
    XCTAssertTrue(host.isMuted, "the user's own mute stays")
  }

  func testAfterTheUserHasDeclined() throws {
    let first = arriving("sip-1")
    try calls.decline("c1")
    go(first, .end, .released)
    clock.advance(6)
    assertHidden(arriving("sip-1"))
  }

  /// The user did nothing with the first: a second INVITE is the only way to them.
  func testAfterTheFirstWasLostItRings() {
    let first = arriving("sip-1")
    go(first, .error, .released)
    _ = arriving("sip-1")
    clock.advance(0)
    XCTAssertEqual(calls.state(of: "c2"), .incoming)
  }

  func testTheMemoryEnds() throws {
    let first = arriving("sip-1")
    try calls.decline("c1")
    go(first, .end, .released)
    clock.advance(31)
    _ = arriving("sip-1")
    clock.advance(0)
    XCTAssertEqual(calls.state(of: "c2"), .incoming)
  }

  /// One caller twice (IOS-53), and an INVITE whose Call-ID can't be read.
  func testAnotherCallStillRings() {
    for (one, two) in [("sip-1", "sip-2"), (nil, nil), ("", "")] as [(String?, String?)] {
      let first = arriving(one)
      let second = arriving(two)
      clock.advance(0)
      XCTAssertEqual(calls.liveStates, [.incoming, .incoming])
      XCTAssertEqual(second.did, [])
      go(first, .error, .released)
      go(second, .error, .released)
    }
  }

  func testADeclineThatIsRefusedIsTriedAgain() {
    _ = arriving("sip-1")
    let copy = arriving("sip-1")
    copy.refuses = ["486"]
    clock.advance(0)
    copy.refuses = []
    clock.advance(1)
    XCTAssertEqual(copy.did, ["486", "486"])
  }

  func testWhileNewCallsAreRefused() {
    let first = arriving("sip-1")
    calls.refuseNewCalls(true)
    let told = kit.told
    assertHidden(arriving("sip-1"))
    XCTAssertEqual(kit.told, told)
    XCTAssertEqual(first.did, [])
  }

  // MARK: The same account again

  private var account: EngineAccountRecord {
    EngineAccountRecord(
      authUsername: "app-abcde23456", password: "made-up", domain: "democo.sip.example.com",
      outboundProxy: "sip:edge.example.com:5061;transport=tls", displayName: "Ava Nguyen", expiresSeconds: 2_592_000,
      instanceId: "urn:uuid:60000000-0000-4000-8000-000000000001", pushProvider: "apns", pushPrid: "aa", pushParam: "p")
  }

  private func keeps(
    _ given: EngineAccountRecord? = nil, running: EngineAccountRecord?, state: LpRegistrationState = .ok,
    ago: TimeInterval? = 3, forPush: Bool = false, isUsable: Bool = true
  ) -> Bool {
    EngineRegistration.keeps(
      running: running, given: given ?? account, state: state, ago: ago, forPush: forPush, isUsable: isUsable)
  }

  func testFlutterBringsTheAccountThePushRegistered() {
    XCTAssertTrue(keeps(running: account))
    XCTAssertTrue(keeps(running: account, state: .refreshing))
    XCTAssertTrue(keeps(running: account, state: .progress, ago: nil, forPush: true), "its REGISTER is on the way")
  }

  func testAnyDifferenceRegistersAfresh() {
    XCTAssertFalse(keeps(running: nil), "signed out and in as the same person")
    let changes: [(inout EngineAccountRecord) -> Void] = [
      { $0.authUsername = "app-zzzzz23456" }, { $0.password = "another" }, { $0.domain = "x.sip.example.com" },
      { $0.outboundProxy = "sip:edge2.example.com:5061;transport=tls" }, { $0.displayName = "Mia Chen" },
      { $0.expiresSeconds = 60 }, { $0.instanceId = "urn:uuid:60000000-0000-4000-8000-000000000002" },
      { $0.pushPrid = "bb" }, { $0.pushPrid = nil }, { $0.pushParam = "q" }, { $0.pushProvider = nil },
    ]
    for (n, change) in changes.enumerated() {
      var given = account
      change(&given)
      XCTAssertFalse(keeps(given, running: account), "\(n)")
    }
    var refused = account
    refused.refusedAt = Date()
    XCTAssertFalse(keeps(running: refused))
  }

  func testARegistrationInDoubtIsMadeAfresh() {
    XCTAssertFalse(keeps(running: account, isUsable: false), "refused, 555, closed or signing out")
    for state in [LpRegistrationState.none, .failed, .cleared, .unknown] {
      XCTAssertFalse(keeps(running: account, state: state, forPush: true), "\(state)")
    }
    XCTAssertFalse(keeps(running: account, state: .progress), "no push: as before")
    for ago in [nil, 31, -1] as [TimeInterval?] { XCTAssertFalse(keeps(running: account, ago: ago)) }
  }
}
