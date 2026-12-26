import XCTest

@testable import VpCore

/// Calls liblinphone would place by itself: for a REFER, and for a 301 or 302 to
/// our INVITE.
@MainActor final class EngineUnaskedCallTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    // Fixed ids: a random one can hold "000" by chance, and the logs are searched
    // for that.
    var made = 0
    calls = EngineCalls(
      host: host, scheduler: clock, clock: { [clock] in clock!.now },
      newId: {
        made += 1
        return "c\(made)"
      })
    calls.reporting = kit
    kit.calls = calls
  }

  private func go(_ leg: EngineFakeLeg, _ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
    }
    clock.advance(0)
  }

  private func placed(_ number: String = "0355501234") throws -> (EngineFakeLeg, String) {
    let leg = EngineFakeLeg(incoming: false)
    leg.remoteUser = number
    host.onInvite = { leg }
    let id = try calls.place(number: number, callerId: nil)
    return (leg, id)
  }

  func testLiblinphoneNeverPlacesACallForAReferByItself() throws {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let source = try String(
      contentsOf: package.appendingPathComponent("Sources/vp_linphone/LinphoneEngine.swift"), encoding: .utf8)
    XCTAssertTrue(source.contains("key: \"auto_accept_refer\", value: 0)"), "the Core must be told not to follow a REFER")
    XCTAssertEqual(source.components(separatedBy: "auto_accept_refer").count, 2)
  }

  func testAnOutgoingCallTheEngineDidNotPlaceIsEnded() throws {
    for user in ["000", "+61355501234"] {
      let leg = EngineFakeLeg(incoming: false)
      leg.remoteUser = user
      go(leg, .outgoingInit, .outgoingProgress)
      XCTAssertEqual(leg.did, ["terminate"], user)
      XCTAssertEqual(leg.disarmed, 1, "its INVITE goes nowhere")
      go(leg, .end, .released)
    }
    XCTAssertEqual(host.events, [], "the app never sees it")
    XCTAssertEqual(kit.told, [])
    XCTAssertFalse(calls.hasLegs)
    XCTAssertFalse(host.logs.contains { $0.contains("000") || $0.contains("0355") })
  }

  func testACallRedirectedToAnotherNumberIsEnded() throws {
    let leg = EngineFakeLeg(incoming: false)
    host.onInvite = { leg }
    let id = try calls.place(number: "0355501234", callerId: nil)
    go(leg, .outgoingInit, .outgoingProgress)
    XCTAssertEqual(leg.did, [])
    leg.remoteUser = "0355501299"
    go(leg, .outgoingInit, .outgoingProgress)
    XCTAssertEqual(leg.did, ["terminate"])
    XCTAssertEqual(leg.disarmed, 1)
    XCTAssertEqual(host.events.last?.number, "0355501234", "what the user called, not where it was sent")
    go(leg, .end)
    XCTAssertEqual(host.events.last?.endReason, .failed)
    XCTAssertEqual(kit.told.last, "ended \(id) failed")
  }

  func testNothingEndsInsideLiblinphonesCallback() {
    let leg = EngineFakeLeg(incoming: false)
    calls.legChanged(leg, .outgoingInit)
    XCTAssertEqual(leg.did, [], "it would abort the app")
    clock.advance(0)
    XCTAssertEqual(leg.did, ["terminate"])
  }

  func testAnEndingThatIsRefusedIsTriedAgain() {
    let leg = EngineFakeLeg(incoming: false)
    leg.refuses = ["terminate"]
    go(leg, .outgoingInit)
    clock.advance(1)
    XCTAssertEqual(leg.did, ["terminate", "terminate"])
    leg.refuses = []
    clock.advance(1)
    clock.advance(10)
    XCTAssertEqual(leg.did.count, 3)
  }

  func testRedirectsAreRefusedOnlyUntilTheCallIsAnswered() throws {
    let (leg, _) = try placed()
    go(leg, .outgoingInit)
    XCTAssertEqual(leg.refusing, [], "liblinphone sets the Call-ID after this")
    go(leg, .outgoingProgress, .outgoingRinging)
    XCTAssertEqual(leg.refusing, [true])
    go(leg, .connected, .streamsRunning)
    XCTAssertEqual(leg.refusing, [true, false], "a merge looks calls up by Call-ID")
    XCTAssertEqual(leg.did, [])
  }

  func testARedirectWithNoStateChangeIsNoticed() throws {
    let (leg, _) = try placed()
    go(leg, .outgoingInit, .outgoingProgress)
    calls.checkForRedirects()
    clock.advance(0)
    XCTAssertEqual(leg.did, [])
    leg.followedRedirect = true
    calls.checkForRedirects()
    calls.checkForRedirects()
    clock.advance(0)
    XCTAssertEqual(leg.did, ["terminate"])
    go(leg, .end, .released)

    let (second, _) = try placed()
    go(second, .outgoingInit, .outgoingProgress)
    second.followedRedirect = true
    go(second, .outgoingRinging)
    XCTAssertEqual(second.did, ["terminate"])
  }

  /// The Call-ID that isn't found makes liblinphone end the call by itself, with
  /// a 200 of its own making. It read as "the other person hung up".
  func testARedirectRefusedInAdvanceIsAFailure() throws {
    for code in [0, 200, 302] {
      let (leg, id) = try placed()
      go(leg, .outgoingInit, .outgoingProgress)
      leg.ending = EngineCallEnding(reason: .unknown, protocolCode: code)
      go(leg, .end)
      XCTAssertEqual(host.events.last?.endReason, .failed, "\(code)")
      XCTAssertEqual(kit.told.last, "ended \(id) failed")
      XCTAssertTrue(host.logs.contains { $0.contains("\(id) ended failed (the far end sent it to another address") })
      XCTAssertEqual(leg.did, [])
    }
  }

  func testOtherEndsBeforeAnAnswerAreNotRedirects() throws {
    for (state, ending, want) in [
      (LpCallState.end, EngineCallEnding(reason: .declined, proto: "SIP", protocolCode: 603), VpEndReason.declined),
      (.error, EngineCallEnding(reason: .busy, proto: "SIP", protocolCode: 486), .busy),
      (.error, EngineCallEnding(reason: .temporarilyUnavailable, proto: "SIP", protocolCode: 480), .noAnswer),
    ] {
      let (leg, _) = try placed()
      go(leg, .outgoingInit, .outgoingProgress, .outgoingRinging)
      leg.ending = ending
      go(leg, state)
      XCTAssertEqual(host.events.last?.endReason, want)
    }
    let (leg, id) = try placed()
    go(leg, .outgoingInit, .outgoingProgress)
    try calls.hangUp(id)
    go(leg, .end)
    XCTAssertEqual(host.events.last?.endReason, .local)
    let (answered, _) = try placed()
    go(answered, .outgoingInit, .outgoingProgress, .connected, .streamsRunning, .end)
    XCTAssertEqual(host.events.last?.endReason, .remote)
  }

  /// After a lost network liblinphone sends the INVITE again, to the same
  /// address (repairByNewInvite).
  func testARepairedCallIsNotARedirect() throws {
    let (leg, _) = try placed()
    go(leg, .outgoingInit, .outgoingProgress, .outgoingRinging)
    // The 180's P-Asserted-Identity.
    leg.remoteUser = "201"
    go(leg, .outgoingEarlyMedia)
    go(leg, .outgoingInit, .outgoingProgress, .outgoingRinging, .connected)
    XCTAssertEqual(leg.did, [])
    XCTAssertEqual(leg.disarmed, 0)
  }

  func testAReferChangesNothing() {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived, .connected, .streamsRunning)
    let before = host.events.count
    leg.state = .streamsRunning
    calls.legChanged(leg, .referred)
    XCTAssertEqual(host.events.count, before)
    XCTAssertEqual(host.events.last?.state, .connected)
    XCTAssertEqual(leg.did, [])
    XCTAssertNoThrow(try calls.hold(host.events.last!.id), "the call carries on")
  }

  func testAnUnaskedCallCountsAsACallForTheConnectionOnly() {
    let leg = EngineFakeLeg(incoming: false)
    go(leg, .outgoingInit)
    XCTAssertTrue(calls.hasLiveCall, "the CANCEL still has to go out")
    XCTAssertEqual(calls.liveStates, [])
    calls.sync()
    calls.engineStopped()
    XCTAssertEqual(host.events, [])
  }
}
