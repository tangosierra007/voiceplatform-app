import XCTest

@testable import VpCore

/// Hold, Resume, Transfer and Merge tapped one after the other, faster than the
/// far end answers. The legs behave as liblinphone 5.5.49 does: a change of state
/// inside the command, and a refusal while an offer is on its way.
@MainActor final class EngineHoldOrderTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    kit.host = host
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

  /// liblinphone's state callback, and then its next turn.
  private func go(_ leg: EngineFakeLeg, _ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
      clock.advance(0)
    }
  }

  private func up() -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived, .connected, .streamsRunning)
    leg.onState = { [unowned self, unowned leg] in calls.legChanged(leg, $0) }
    leg.forget()
    host.events = []
    kit.told = []
    return leg
  }

  private func held(_ leg: EngineFakeLeg, _ id: String) throws {
    try calls.hold(id)
    go(leg, .paused)
  }

  private var held: [String] { kit.told.filter { $0.hasPrefix("held") } }

  // MARK: One call

  func testHoldAndResumeBeforeTheAnswer() throws {
    let leg = up()
    try calls.hold("c1")
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe, "at once: nothing is sent any more")
    try calls.resume("c1")
    XCTAssertNoThrow(try calls.resume("c1"), "tapped twice")
    XCTAssertEqual(leg.did, ["pause"], "asked now, liblinphone refuses, and resumes later by itself")
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertTrue(leg.microphoneMuted)
    go(leg, .paused)
    XCTAssertEqual(leg.did, ["pause", "resume"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe, "nobody hears anything yet")
    go(leg, .streamsRunning)
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    XCTAssertFalse(leg.microphoneMuted)
    clock.advance(60)
    XCTAssertEqual(leg.did, ["pause", "resume"])
    XCTAssertEqual(host.events.map(\.state).last, .connected)
    XCTAssertEqual(host.events.filter { $0.state == .connected }.count, 1, "never in between")
    XCTAssertEqual(held, ["held c1 true", "held c1 false"])
    XCTAssertEqual(host.failures, [])
  }

  func testResumeAndHoldBeforeTheAnswer() throws {
    let leg = up()
    try held(leg, "c1")
    try calls.resume("c1")
    XCTAssertFalse(leg.microphoneMuted)
    try calls.hold("c1")
    XCTAssertTrue(leg.microphoneMuted, "from the tap")
    XCTAssertEqual(leg.did, ["pause", "resume"])
    host.events = []
    // The answer to the resume starts the sound, before liblinphone says so.
    go(leg, .streamsRunning)
    XCTAssertEqual(leg.did, ["pause", "resume", "pause"])
    XCTAssertTrue(leg.microphoneMuted)
    go(leg, .paused)
    XCTAssertFalse(host.events.contains { $0.state == .connected }, "on hold all along")
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertEqual(host.failures, [])
  }

  func testHoldResumeHoldEndsOnHoldWithOneRequest() throws {
    let leg = up()
    try calls.hold("c1")
    try calls.resume("c1")
    try calls.hold("c1")
    go(leg, .paused)
    clock.advance(60)
    XCTAssertEqual(leg.did, ["pause"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertTrue(leg.microphoneMuted)
  }

  func testHoldAndHangUp() throws {
    let leg = up()
    try calls.hold("c1")
    try calls.resume("c1")
    try calls.hangUp("c1")
    go(leg, .end, .released)
    clock.advance(60)
    XCTAssertEqual(leg.did, ["pause", "terminate"], "nothing is resumed after the end")
    XCTAssertEqual(host.events.last?.endReason, .local)
    XCTAssertEqual(host.failures, [])
  }

  /// liblinphone refuses a hold in Connected, before the first sound.
  func testHoldJustAfterTheAnswer() throws {
    let leg = EngineFakeLeg(incoming: true)
    leg.onState = { [unowned self, unowned leg] in calls.legChanged(leg, $0) }
    go(leg, .incomingReceived, .connected)
    try calls.hold("c1")
    XCTAssertTrue(leg.microphoneMuted, "the sound starts without the microphone")
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    go(leg, .streamsRunning)
    XCTAssertEqual(leg.did, ["pause"])
    go(leg, .paused)
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
  }

  // MARK: The far end holds in the middle

  func testTheFarEndHoldsWhileOurHoldIsOnItsWay() throws {
    let leg = up()
    try calls.hold("c1")
    host.events = []
    // CallSessionPrivate::updated: said, and back to where it was.
    go(leg, .updatedByRemote, .pausing, .paused)
    XCTAssertEqual(Set(host.events.map(\.state)), [.heldByMe])
    try calls.resume("c1")
    go(leg, .pausedByRemote)
    XCTAssertEqual(calls.state(of: "c1"), .heldByRemote, "ours is off, theirs isn't")
    XCTAssertFalse(leg.microphoneMuted)
    XCTAssertEqual(held, ["held c1 true", "held c1 false"])
  }

  func testTheFarEndHoldsACallWeHaveOnHold() throws {
    let leg = up()
    try held(leg, "c1")
    host.events = []
    kit.told = []
    go(leg, .updatedByRemote, .paused)
    XCTAssertFalse(host.events.contains { $0.state != .heldByMe })
    XCTAssertEqual(kit.told, [], "it was shown as resumed for a moment")
  }

  func testWeHoldACallTheFarEndHolds() throws {
    let leg = up()
    go(leg, .pausedByRemote)
    try calls.hold("c1")
    try calls.resume("c1")
    go(leg, .paused, .pausedByRemote)
    XCTAssertEqual(leg.did, ["pause", "resume"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByRemote)
  }

  // MARK: Refused, or no answer

  func testAHoldTheFarEndRefuses() throws {
    let leg = up()
    try calls.hold("c1")
    go(leg, .streamsRunning)
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    XCTAssertFalse(leg.microphoneMuted, "shown as connected, so heard")
    XCTAssertEqual(host.failures, ["c1 hold"])
    XCTAssertEqual(held, ["held c1 true", "held c1 false"])
    XCTAssertEqual(leg.did, ["pause", "restoreSound"], "liblinphone leaves it stopped")
    go(leg, .streamsRunning)
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    XCTAssertNoThrow(try calls.hold("c1"), "it can be tried again")
    XCTAssertEqual(host.failures.count, 1)
  }

  func testAHoldRefusedAfterResumeWasTappedIsNoNews() throws {
    let leg = up()
    try calls.hold("c1")
    try calls.resume("c1")
    go(leg, .streamsRunning, .streamsRunning)
    XCTAssertEqual(host.failures, [])
    XCTAssertEqual(leg.did, ["pause", "restoreSound"])
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    XCTAssertFalse(leg.microphoneMuted)
  }

  func testAResumeTheFarEndRefuses() throws {
    let leg = up()
    try held(leg, "c1")
    try calls.resume("c1")
    go(leg, .paused)
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertTrue(leg.microphoneMuted)
    XCTAssertEqual(host.failures, ["c1 resume"])
    XCTAssertEqual(held.last, "held c1 true", "CallKit thought it was resumed")
    try calls.resume("c1")
    go(leg, .streamsRunning)
    XCTAssertEqual(calls.state(of: "c1"), .connected)
  }

  func testAResumeWithNoAnswerStaysOnHoldEvenIfOneComesLate() throws {
    let leg = up()
    try held(leg, "c1")
    try calls.resume("c1")
    clock.advance(EngineCalls.answerWait)
    XCTAssertEqual(host.failures, ["c1 resume"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertEqual(held.last, "held c1 true")
    XCTAssertTrue(leg.microphoneMuted)
    go(leg, .streamsRunning)
    XCTAssertEqual(leg.did.last, "pause")
    go(leg, .paused)
    clock.advance(60)
    XCTAssertFalse(host.events.contains { $0.state == .connected })
    XCTAssertEqual(host.failures.count, 1)
  }

  func testAHoldWithNoAnswerIsStillAHold() throws {
    let leg = up()
    try calls.hold("c1")
    clock.advance(60)
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertTrue(leg.microphoneMuted)
    XCTAssertTrue(host.logs.contains { $0.contains("no answer to the hold") })
    try calls.resume("c1")
    clock.advance(EngineCalls.answerWait)
    XCTAssertEqual(host.failures, ["c1 resume"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
  }

  func testAHoldThatLiblinphoneRefusesAtOnceIsAnError() throws {
    let leg = up()
    leg.refuses = ["pause"]
    XCTAssertThrowsError(try calls.hold("c1")) { XCTAssertEqual($0 as? VpEngineError, .invalidState("Hold failed")) }
    XCTAssertEqual(calls.state(of: "c1"), .connected)
    XCTAssertFalse(leg.microphoneMuted)
    XCTAssertEqual(kit.told, [])
    clock.advance(60)
    XCTAssertEqual(host.failures, [], "said once")
  }

  // MARK: CallKit

  /// It is answered at once, and a mobile call may want the hold back before the
  /// resume is through.
  func testCallKitsHoldAndResume() throws {
    let leg = up()
    try calls.setHeld("c1", true)
    try calls.setHeld("c1", false)
    XCTAssertEqual(held, ["held c1 true", "held c1 false"], "what was asked, so a new hold gets through")
    try calls.setHeld("c1", true)
    go(leg, .paused)
    XCTAssertEqual(leg.did, ["pause"])
    XCTAssertEqual(held.last, "held c1 true")
  }

  // MARK: Two calls

  /// c1 being held, and c2 live.
  private func two() throws -> (EngineFakeLeg, EngineFakeLeg) {
    let a = up()
    try calls.hold("c1")
    let b = up()
    return (a, b)
  }

  func testHoldAndAttendedTransfer() throws {
    let (a, _) = try two()
    try calls.transferAttended("c1", consultCallId: "c2")
    XCTAssertNoThrow(try calls.transferAttended("c1", consultCallId: "c2"), "tapped twice")
    XCTAssertEqual(a.did, ["pause"], "refused now, liblinphone would send it later by itself")
    XCTAssertEqual(calls.state(of: "c1"), .transferring)
    go(a, .paused)
    XCTAssertEqual(a.did, ["pause", "replaces"])
    XCTAssertEqual(calls.state(of: "c1"), .transferring)
    go(a, .end)
    XCTAssertEqual(host.events.last?.endReason, .local)
    XCTAssertEqual(host.failures, [])
  }

  func testAnAttendedTransferWhoseHoldIsNeverAnswered() throws {
    let (a, _) = try two()
    try calls.transferAttended("c1", consultCallId: "c2")
    clock.advance(EngineCalls.answerWait)
    XCTAssertEqual(host.failures, ["c1 transfer"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    go(a, .paused)
    clock.advance(60)
    XCTAssertEqual(a.did, ["pause"], "never later: the user was told it failed")
  }

  func testHoldAndBlindTransfer() throws {
    let leg = up()
    try calls.hold("c1")
    try calls.transferBlind("c1", to: "201")
    XCTAssertEqual(leg.did, ["pause"])
    go(leg, .paused)
    XCTAssertEqual(leg.did.last, "refer sip:201@democo.sip.example.com")
    XCTAssertThrowsError(try calls.transferBlind("c1", to: "000")) {
      XCTAssertEqual($0 as? VpEngineError, .emergencyUseDialler)
    }
  }

  func testACallThatEndsWhileATransferWaits() throws {
    let (a, b) = try two()
    try calls.transferAttended("c1", consultCallId: "c2")
    go(b, .end)
    XCTAssertEqual(host.failures, ["c1 transfer"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    go(a, .paused)
    XCTAssertEqual(a.did, ["pause"])
    // Hung up by the user: nothing to say.
    let c = up()
    try calls.transferAttended("c1", consultCallId: "c3")
    XCTAssertEqual(a.did.last, "replaces")
    _ = c
  }

  func testHoldAndMerge() throws {
    let (a, b) = try two()
    host.order = []
    try calls.merge("c1", "c2")
    XCTAssertFalse(host.order.contains("merge"))
    XCTAssertTrue(a.microphoneMuted)
    go(a, .paused)
    XCTAssertEqual(host.order.filter { $0.hasPrefix("merg") }, ["merging c1 c2", "merge"])
    XCTAssertFalse(a.microphoneMuted || b.microphoneMuted, "liblinphone resumes them itself")
    go(a, .resuming, .streamsRunning)
    XCTAssertEqual(["c1", "c2"].map(calls.state(of:)), [.connected, .connected])
    XCTAssertEqual(host.failures, [])
  }

  func testAMergeWithACallTheFarEndHoldsMeanwhile() throws {
    let (a, b) = try two()
    try calls.merge("c1", "c2")
    go(b, .updatedByRemote, .pausedByRemote)
    go(a, .paused)
    XCTAssertFalse(host.order.contains("merge"))
    XCTAssertEqual(host.failures, ["c1 merge"])
    XCTAssertEqual(["c1", "c2"].map(calls.state(of:)), [.heldByMe, .heldByRemote])
    XCTAssertTrue(a.microphoneMuted)
  }

  /// liblinphone can't take the sound from a call it is still changing.
  func testAResumeWaitsForTheOtherCall() throws {
    let a = up()
    try held(a, "c1")
    let b = up()
    go(b, .updatedByRemote)
    try calls.resume("c1")
    XCTAssertEqual(a.did, ["pause"])
    go(b, .streamsRunning)
    XCTAssertEqual(a.did, ["pause", "resume"])
  }

  /// The last tap counts.
  func testAResumeGivesWayToACallAnsweredAfterIt() throws {
    let a = up()
    try calls.hold("c1")
    try calls.resume("c1")
    let b = EngineFakeLeg(incoming: true)
    go(b, .incomingReceived)
    try calls.answer("c2")
    go(a, .paused)
    go(b, .connected, .streamsRunning)
    clock.advance(60)
    XCTAssertEqual(a.did, ["pause"])
    XCTAssertEqual(calls.state(of: "c1"), .heldByMe)
    XCTAssertTrue(a.microphoneMuted)
    XCTAssertEqual(host.failures, [])
  }

  func testTheEngineStopsWithSomethingWaiting() throws {
    let (a, b) = try two()
    try calls.merge("c1", "c2")
    calls.engineStopped()
    clock.advance(60)
    XCTAssertEqual(host.failures, [])
    XCTAssertEqual(a.did + b.did, ["pause"])
  }

  // MARK: Any order

  /// Taps, answers, refusals and the far end's own holds, at random.
  func testTheMicrophoneIsNeverOnAfterATapOnHold() throws {
    for seed in 0..<400 {
      try setUpAgain()
      var random = SeededRandom(seed: UInt64(seed + 1))
      let leg = up()
      /// What the far end was asked, not yet answered.
      func answer(_ yes: Bool) {
        switch leg.state {
        case .pausing: go(leg, yes ? .paused : .streamsRunning)
        case .resuming: go(leg, yes ? .streamsRunning : .paused)
        case .updating: go(leg, .streamsRunning)
        default: break
        }
      }
      var wantsHold = false
      var steps: [String] = []
      for _ in 0..<12 {
        let failures = host.failures.count
        switch Int.random(in: 0..<8, using: &random) {
        case 0, 1:
          steps.append("hold")
          if (try? calls.hold("c1")) != nil { wantsHold = true }
        case 2, 3:
          steps.append("resume")
          if (try? calls.resume("c1")) != nil { wantsHold = false }
        case 4, 5:
          steps.append("yes")
          answer(true)
        case 6:
          steps.append("no")
          answer(false)
        default:
          steps.append("they change something")
          let before = leg.state
          go(leg, .updatedByRemote, before)
        }
        // Refused: a hold is off, and a resume leaves it on hold.
        if host.failures.count > failures { wantsHold = host.failures.last == "c1 resume" }
        if wantsHold {
          XCTAssertTrue(leg.microphoneMuted, "\(seed): \(steps)")
          XCTAssertEqual(calls.state(of: "c1"), .heldByMe, "\(seed): \(steps)")
        }
      }
      let failures = host.failures.count
      for _ in 0..<4 { answer(true) }
      XCTAssertEqual(host.failures.count, failures)
      XCTAssertEqual(calls.state(of: "c1"), wantsHold ? .heldByMe : .connected, "\(seed): \(steps)")
      XCTAssertEqual(leg.microphoneMuted, wantsHold, "\(seed): \(steps)")
      XCTAssertEqual(leg.state, wantsHold ? .paused : .streamsRunning, "\(seed): \(steps)")
      if host.failures.isEmpty { XCTAssertEqual(held.last ?? "held c1 false", "held c1 \(wantsHold)") }
    }
  }

  private func setUpAgain() throws {
    var n = 0
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    calls = EngineCalls(
      host: host, scheduler: clock, clock: { [clock] in clock!.now },
      newId: {
        n += 1
        return "c\(n)"
      })
    calls.reporting = kit
    kit.calls = calls
  }

  private struct SeededRandom: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return seed ^ (seed >> 33)
    }
  }

  // MARK: The plan on its own

  func testThePlanNeverAsksOutOfTurn() {
    let busy: [LpCallState] = [.connected, .pausing, .resuming, .updating, .updatedByRemote]
    for state in busy {
      for held in [true, false] {
        var plan = EngineHoldPlan()
        plan.want(held)
        XCTAssertEqual(plan.next(in: state), .wait, "\(state)")
        XCTAssertFalse(plan.isIdle)
      }
      XCTAssertTrue(EngineHoldPlan.isBusy(state))
    }
    for state in [LpCallState.streamsRunning, .paused, .pausedByRemote, .outgoingRinging] {
      XCTAssertFalse(EngineHoldPlan.isBusy(state), "\(state)")
    }
  }
}
