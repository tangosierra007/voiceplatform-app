import XCTest

@testable import VpCore

/// A test build that may call the echo test and one extension, and nothing else.
@MainActor final class EngineDialOnlyTests: XCTestCase {
  func testOffAllowsEverything() {
    for number in ["*43", "201", "0355501234"] { XCTAssertTrue(EngineDialOnly.off.allows(number)) }
  }

  func testOnlyTheListIsAllowed() {
    let only = EngineDialOnly("*43, 202")
    for number in ["*43", "202", " 202", "2 0 2"] { XCTAssertTrue(only.allows(number), number) }
    for number in ["201", "203", "43", "2020", "+202", "*43202", "0355501234", "", "*97"] {
      XCTAssertFalse(only.allows(number), number)
    }
  }

  func testAListWithNoNumberAllowsNothing() {
    for list in ["", ",", " ", "abc", "+"] {
      XCTAssertFalse(EngineDialOnly(list).allows("202"), list)
      XCTAssertFalse(EngineDialOnly(list).allows(""), list)
    }
  }

  private func engine(_ host: EngineFakeHost, _ only: String?) -> EngineCalls {
    EngineCalls(host: host, scheduler: EngineTestClock(), dialOnly: EngineDialOnly(only))
  }

  func testNoInviteToAnythingElse() throws {
    let host = EngineFakeHost()
    let calls = engine(host, "*43,202")
    for number in ["201", "0355501234"] {
      XCTAssertThrowsError(try calls.place(number: number, callerId: nil, waits: true)) {
        XCTAssertEqual(($0 as? VpEngineError)?.code, "invalid_state")
      }
    }
    XCTAssertTrue(host.invites.isEmpty)
    XCTAssertFalse(calls.hasLiveCall)
    _ = try calls.place(number: "*43", callerId: nil)
    XCTAssertEqual(host.invites.count, 1)
  }

  /// Not once the phone has registered, and with nothing in the log.
  func testItIsRefusedAtTheTap() {
    let host = EngineFakeHost()
    host.isRegistered = false
    host.registrationMayCome = true
    let calls = engine(host, "202")
    XCTAssertThrowsError(try calls.place(number: "0355501234", callerId: nil, waits: true))
    XCTAssertFalse(calls.hasLiveCall)
    XCTAssertEqual(host.events, [])
    XCTAssertEqual(host.logs.count, 1)
    XCTAssertFalse(host.logs[0].contains("0355501234"))
  }

  func testNoTransferToAnythingElse() throws {
    let host = EngineFakeHost()
    let leg = EngineFakeLeg(incoming: false)
    host.onInvite = { leg }
    let calls = engine(host, "*43,202")
    let id = try calls.place(number: "202", callerId: nil)
    leg.forget()
    XCTAssertThrowsError(try calls.transferBlind(id, to: "201"))
    XCTAssertTrue(leg.did.isEmpty)
  }

  /// The emergency answer never changes, whatever the list says.
  func testAnEmergencyNumberIsStillForTheDialler() {
    for list in [nil, "", "*43,202", "000,112,106"] {
      let host = EngineFakeHost()
      let calls = engine(host, list)
      for number in ["000", "112", "106", "+61 000", "1831 000"] {
        XCTAssertThrowsError(try calls.place(number: number, callerId: nil, waits: true)) {
          XCTAssertEqual(($0 as? VpEngineError)?.code, "emergency_use_dialler", number)
        }
      }
      XCTAssertTrue(host.invites.isEmpty)
    }
  }

  // MARK: What no list can allow

  /// A longer list: several extensions and a group.
  private let lab = "*43,202,203,204,600"

  /// 201, everything outside, and what only looks like an extension.
  private let never = [
    "201", " 2 0 1 ", "201#", "*201", "#201", "(201)", "2-0-1", "0", "02", "0202", "+202", "+1", "0355501234",
    "+61 3 5550 1234", "61355501234", "1300 975 707", "999999", "1831202", "#31#202", "*31#202", "\u{0662}\u{0660}\u{0661}",
  ]

  private func emergencyRows() throws -> [String] {
    let text = try String(contentsOf: Repo.file("packages/vp_linphone/test/fixtures/emergency_numbers.txt"), encoding: .utf8)
    let rows = text.components(separatedBy: "\n").filter { $0.hasPrefix("E\t") }.map { String($0.dropFirst(2)) }
    XCTAssertGreaterThan(rows.count, 250)
    return rows
  }

  func testSeveralExtensionsAreAllowed() {
    let only = EngineDialOnly(lab)
    for number in ["*43", "202", "203", "204", "600"] { XCTAssertTrue(only.allows(number), number) }
    for number in ["205", "20", "2022", "60", "*600", "*97", ""] + never { XCTAssertFalse(only.allows(number), number) }
  }

  /// As written, too: an extension has no signs in it.
  func testANumberIsCheckedAsItIsWritten() {
    for number in ["2-0-2", "(202)", "202,"] { XCTAssertFalse(EngineDialOnly(lab).allows(number), number) }
  }

  /// One bad entry and the build calls nobody, the good entries included.
  func testAListWithAForbiddenEntryAllowsNothing() throws {
    let rows = try emergencyRows().filter { !$0.contains(",") }
    for bad in never + rows {
      XCTAssertTrue(EngineDialOnly.isNever(bad), "'\(bad)'")
      for list in [bad, "*43,202,\(bad)", "\(bad),*43,202"] {
        let only = EngineDialOnly(list)
        for number in ["*43", "202", bad] { XCTAssertFalse(only.allows(number), "'\(number)' from '\(list)'") }
      }
    }
  }

  func testAForbiddenEntryStopsEveryCall() throws {
    for list in ["*43,202,201", "*43,000", "+202,202", "202,0355501234"] {
      let host = EngineFakeHost()
      let calls = engine(host, list)
      for number in ["*43", "202", "201"] {
        XCTAssertThrowsError(try calls.place(number: number, callerId: nil, waits: true), "\(number) from \(list)")
      }
      XCTAssertEqual(host.invites, [])
    }
  }

  // MARK: Every way out of the engine

  /// The keypad, redial, Recents, contacts and add call all end in `place`.
  func testNoCallToWhatIsNeverAllowed() throws {
    let host = EngineFakeHost()
    let calls = engine(host, lab)
    let emergency = try emergencyRows()
    for number in never + ["205"] + emergency {
      for waits in [true, false] {
        XCTAssertThrowsError(try calls.place(number: number, callerId: nil, waits: waits), "'\(number)'")
      }
    }
    XCTAssertEqual(host.invites, [])
    XCTAssertEqual(host.events.count, 0)
    XCTAssertFalse(calls.hasLiveCall)
  }

  func testNoBlindTransferToWhatIsNeverAllowed() throws {
    let (host, calls, id, leg) = try talking()
    for number in never + ["205"] + (try emergencyRows()) {
      XCTAssertThrowsError(try calls.transferBlind(id, to: number), "'\(number)'")
    }
    XCTAssertEqual(leg.did, [])
    XCTAssertEqual(host.failures, [])
    // The same call can still go to one that is on the list.
    try calls.transferBlind(id, to: "204")
    XCTAssertEqual(leg.did, ["refer sip:204@democo.sip.example.com"])
  }

  /// The second call of an attended transfer is a call like any other. One that
  /// came in was never checked, and the REFER would name its party.
  func testNoAttendedTransferToACallerThatIsNotOnTheList() throws {
    for (caller, goes) in [("201", false), ("0355501234", false), ("205", false), ("204", true)] {
      let (_, calls, first, leg) = try talking()
      let second = EngineFakeLeg(incoming: true)
      second.remoteUser = caller
      calls.legChanged(second, .incomingReceived)
      for state in [LpCallState.connected, .streamsRunning] {
        second.state = state
        calls.legChanged(second, state)
      }
      let secondId = try XCTUnwrap(calls.connected.first { $0.id != first }?.id)
      if goes {
        XCTAssertNoThrow(try calls.transferAttended(first, consultCallId: secondId), caller)
        XCTAssertEqual(leg.did, ["replaces"], caller)
      } else {
        XCTAssertThrowsError(try calls.transferAttended(first, consultCallId: secondId), caller)
        XCTAssertEqual(leg.did, [], caller)
        XCTAssertEqual(calls.state(of: first), .connected, caller)
      }
    }
  }

  func testNoAttendedTransferToACallerWithNoNumber() throws {
    let (_, calls, first, leg) = try talking()
    let second = EngineFakeLeg(incoming: true)
    second.remoteUser = nil
    for state in [LpCallState.incomingReceived, .connected, .streamsRunning] {
      second.state = state
      calls.legChanged(second, state)
    }
    let secondId = try XCTUnwrap(calls.connected.first { $0.id != first }?.id)
    XCTAssertThrowsError(try calls.transferAttended(first, consultCallId: secondId))
    XCTAssertEqual(leg.did, [])
  }

  func testAnAttendedTransferToACallWeMadeGoesThrough() throws {
    let (host, calls, first, leg) = try talking()
    let consult = EngineFakeLeg(incoming: false)
    host.onInvite = { consult }
    let second = try calls.place(number: "204", callerId: nil)
    for state in [LpCallState.outgoingProgress, .connected, .streamsRunning] {
      consult.state = state
      calls.legChanged(consult, state)
    }
    leg.state = .paused
    leg.forget()
    try calls.transferAttended(first, consultCallId: second)
    XCTAssertEqual(leg.did, ["replaces"])
  }

  /// "To voicemail" sends the caller on to the voicemail's code, which isn't an
  /// extension: a 302 the lab's list has to name as well.
  func testToVoicemailNeedsTheListToo() throws {
    let host = EngineFakeHost()
    let calls = engine(host, lab)
    let leg = EngineFakeLeg(incoming: true)
    calls.legChanged(leg, .incomingReceived)
    let id = try XCTUnwrap(host.events.last?.id)
    XCTAssertThrowsError(try calls.toVoicemail(id, voicemailUser: "*97"))
    XCTAssertEqual(leg.did, [])
    // It rings on, and can still be answered.
    try calls.answer(id)
    XCTAssertEqual(leg.did, ["accept"])
  }

  /// 201 may ring this phone. Only calling it back is refused.
  func testACallFrom201RingsAndIsAnswered() throws {
    let host = EngineFakeHost()
    let calls = engine(host, lab)
    let leg = EngineFakeLeg(incoming: true)
    leg.remoteUser = "201"
    calls.legChanged(leg, .incomingReceived)
    let id = try XCTUnwrap(host.events.last?.id)
    XCTAssertEqual(host.events.last?.state, .incoming)
    try calls.answer(id)
    XCTAssertEqual(leg.did, ["accept"])
    XCTAssertThrowsError(try calls.place(number: "201", callerId: nil))
    XCTAssertEqual(host.invites, [])
  }

  /// Siri, a car, a contact's card, and `tel:` and `sip:` links: iOS hands them all
  /// to `startFromSystem`.
  func testNoCallFromThePhonesOwnScreensToWhatIsNeverAllowed() throws {
    let clock = EngineTestClock()
    let out = OutgoingEngine(clock, dialOnly: EngineDialOnly(lab))
    let log = Log()
    let kit = FakeKit(log)
    let coordinator = CallCoordinator(
      kit: kit, scheduler: clock, emergencyNumber: { EmergencyNumbers.emergencyNumber(in: $0) }, isSignedIn: { true })
    kit.coordinator = coordinator
    out.connect(coordinator)

    var refused = 0
    let links = ["tel:201", "tel:+61355501234", "sip:201@democo.sip.example.com", "sip:0355501234@example.com", "tel:%2B202"]
    for handle in never + ["205"] + links {
      coordinator.startFromSystem(handle) { outcome in
        switch outcome {
        // "+1" and the like may not even be taken for a number.
        case .failed, .notANumber: refused += 1
        default: XCTFail("'\(handle)': \(outcome)")
        }
      }
      clock.advance(60)
      kit.performRequests()
    }
    XCTAssertEqual(refused, never.count + 1 + links.count)

    for number in try emergencyRows() {
      var outcome: SystemCallOutcome?
      coordinator.startFromSystem(number) { outcome = $0 }
      guard case .useDialler = outcome else {
        XCTFail("'\(number)': \(String(describing: outcome))")
        continue
      }
    }
    XCTAssertEqual(out.host.invites, [])
    XCTAssertEqual(log.lines, [], "CallKit never heard of any")

    coordinator.startFromSystem("tel:204") { _ in }
    kit.performRequests()
    XCTAssertEqual(out.host.invites, ["sip:204@democo.sip.example.com"])
  }

  /// A connected call to 202.
  private func talking() throws -> (EngineFakeHost, EngineCalls, String, EngineFakeLeg) {
    let host = EngineFakeHost()
    let leg = EngineFakeLeg(incoming: false)
    host.onInvite = { leg }
    let calls = engine(host, lab)
    let id = try calls.place(number: "202", callerId: nil)
    for state in [LpCallState.outgoingProgress, .connected, .streamsRunning] {
      leg.state = state
      calls.legChanged(leg, state)
    }
    leg.forget()
    return (host, calls, id, leg)
  }
}
