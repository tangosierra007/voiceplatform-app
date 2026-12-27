import XCTest

@testable import VpCore

/// Which calls may be mixed (`EngineMergeRule`), and that a refusal comes before
/// anything is touched. MergeRuleTest.kt has the same table.
@MainActor final class EngineMergeRuleTests: XCTestCase {
  private func party(
    _ user: String?, host: String = "democo.sip.example.com", port: Int = 0, name: String? = nil,
    contact: String? = "mod_sofia@192.0.2.10:5061"
  ) -> EngineMergeParty {
    EngineMergeParty(user: user, host: host, port: port, displayName: name, contact: contact)
  }

  func testTheTable() {
    let main = party("+61355501234")
    let hidden = party("anonymous", host: "anonymous.invalid")
    let table: [(String, EngineMergeParty, [EngineMergeParty], String?)] = [
      ("two numbers", party("+61355501235"), [main], nil),
      ("one number twice", main, [main], EngineMergeRule.sameNumber),
      ("whatever the names", party("+61355501234", name: "Mia Chen"), [main], EngineMergeRule.sameNumber),
      ("one number twice, each with its own Contact", party("+61355501234", contact: "x@192.0.2.10:5061"), [main], nil),
      ("one number twice, through another server", party("+61355501234", contact: "mod_sofia@192.0.2.11:5061"), [main], nil),
      ("one number twice, Contact not known", party("+61355501234", contact: nil), [main], EngineMergeRule.sameNumber),
      ("one number twice, the other's Contact not known", main, [party("+61355501234", contact: nil)], EngineMergeRule.sameNumber),
      ("one number twice, one Contact with an escape", party("+61355501234", contact: "mod%5Fsofia@192.0.2.10:5061"), [main], EngineMergeRule.sameNumber),
      ("a hidden one, the other's Contact with an escape", hidden, [party("+61355501234", contact: "mod%5Fsofia@192.0.2.10:5061")], EngineMergeRule.hiddenNumber),
      ("with and without the plus", party("61355501234"), [main], nil),
      ("written in capitals", party("RECEPTION"), [party("reception")], EngineMergeRule.sameNumber),
      ("another domain", party("+61355501234", host: "other.example.com"), [main], nil),
      ("another port", party("+61355501234", port: 5070), [main], nil),
      ("two hidden", hidden, [hidden], EngineMergeRule.hiddenNumber),
      ("two hidden, each with its own Contact", party("anonymous", contact: "x@192.0.2.10:5061"), [hidden], nil),
      ("a hidden one after another", hidden, [main], EngineMergeRule.hiddenNumber),
      ("hidden by its name only", party("+61355501235", name: "Anonymous"), [main], EngineMergeRule.hiddenNumber),
      ("a hidden one through another server", party("anonymous", contact: "x@192.0.2.11:5061"), [main], nil),
      ("a hidden one, Contact not known", party("anonymous", contact: nil), [main], EngineMergeRule.hiddenNumber),
      ("another after a hidden one", main, [hidden], nil),
      ("a third call, a new number", party("+61355501236"), [main, party("+61355501235")], nil),
      ("a third call, a number that is in it", party("+61355501235"), [main, party("+61355501235")], EngineMergeRule.sameNumber),
      ("a third call, its number and its Contact from two others", party("+61355501235"), [main, party("+61355501235", contact: "x@192.0.2.10:5061")], nil),
      ("a third call that is hidden", hidden, [main, party("+61355501235")], EngineMergeRule.hiddenNumber),
    ]
    for (what, new, members, expected) in table {
      XCTAssertEqual(EngineMergeRule.refusal(of: new, joining: members), expected, what)
    }
    XCTAssertTrue(EngineMergeRule.isReversed(main, hidden))
    XCTAssertFalse(EngineMergeRule.isReversed(hidden, main))
    XCTAssertFalse(EngineMergeRule.isReversed(main, main))
  }

  /// Calls a, b and so on. Those in `members` are in the conference, those in `ended` are over.
  private func legs(_ parties: [EngineMergeParty], members: String = "", ended: String = "") -> [EngineMergeRule.Leg] {
    zip(["a", "b", "c", "d"], parties).map {
      EngineMergeRule.Leg(id: $0, party: $1, inConference: members.contains($0), ended: ended.contains($0))
    }
  }

  func testWhichCallGoesInFirst() {
    let (main, other, third) = (party("+61355501234"), party("+61355501235"), party("+61355501236"))
    let hidden = party("anonymous", host: "anonymous.invalid")
    let hiddenOwn = party("anonymous", contact: "x@192.0.2.10:5061")
    let (same, unknown) = (EngineMergeRule.sameNumber, EngineMergeRule.hiddenNumber)
    let table: [(String, [EngineMergeRule.Leg], Int, Int, String, String?)] = [
      ("two numbers, as tapped", legs([main, other]), 0, 1, "a", nil),
      ("the other way round", legs([main, other]), 1, 0, "b", nil),
      ("a hidden one tapped second", legs([main, hidden]), 0, 1, "b", nil),
      ("a hidden one tapped first", legs([hidden, main]), 0, 1, "a", nil),
      ("two hidden", legs([hidden, hidden]), 0, 1, "a", unknown),
      ("one number twice", legs([main, main]), 0, 1, "a", same),
      ("a call that waits with the same number has no part in it", legs([main, other, main]), 0, 1, "a", nil),
      ("a third joins the first", legs([main, other, third], members: "ab"), 0, 2, "a", nil),
      ("the third tapped first", legs([main, other, third], members: "ab"), 2, 0, "a", nil),
      ("a third with the number of the one tapped", legs([main, other, main], members: "ab"), 0, 2, "a", same),
      ("a third with the number of the other one", legs([main, other, main], members: "ab"), 1, 2, "b", same),
      ("the same, tapped first", legs([main, other, main], members: "ab"), 2, 1, "b", same),
      ("a hidden third can't go in first any more", legs([main, other, hidden], members: "ab"), 2, 0, "a", unknown),
      ("a hidden third with its own Contact", legs([main, other, hiddenOwn], members: "ab"), 0, 2, "a", nil),
      ("a third beside a hidden one", legs([hidden, main, other], members: "ab"), 0, 2, "a", nil),
      ("its number was in it and has ended", legs([main, other, main], members: "ab", ended: "a"), 1, 2, "b", nil),
      ("both in it already", legs([main, main], members: "ab"), 0, 1, "b", nil),
    ]
    for (what, all, a, b, first, refusal) in table {
      let plan = EngineMergeRule.plan(all[a], all[b], all: all)
      XCTAssertEqual(all[plan.reversed ? b : a].id, first, what)
      XCTAssertEqual(plan.refusal, refusal, what)
    }
  }

  func testTheLogHasYesAndNoAndNothingOfTheCalls() {
    let main = party("+61355501234")
    let two = legs([main, party("anonymous", host: "anonymous.invalid")])
    XCTAssertEqual(
      EngineMergeRule.plan(two[0], two[1], all: two).log,
      "adding a (hidden no) to b (hidden yes): same address no, same Contact yes")
    let three = legs(
      [main, party("+61355501235", contact: "x@192.0.2.10:5061"), party("+61355501235")], members: "ab")
    XCTAssertEqual(
      EngineMergeRule.plan(three[0], three[2], all: three).log,
      "adding c (hidden no) to a (hidden no): same address no, same Contact yes; "
        + "to b (hidden no): same address yes, same Contact no")
    XCTAssertEqual(EngineMergeRule.plan(three[0], three[1], all: three).log, "both are in it already")
  }

  /// One line for a merge that goes ahead, one before a refusal.
  func testEachMergeIsCheckedInTheLogOnce() throws {
    _ = up(party("+61355501234"))
    _ = up(party("+61355501235"))
    try calls.merge("c1", "c2")
    _ = up(party("+61355501234"))
    XCTAssertThrowsError(try calls.merge("c2", "c3"))
    let lines = host.logs.filter { $0.contains(" merge ") || $0.contains("merge c") }
    XCTAssertEqual(lines, [
      "ENGINE merge c1 c2 check: adding c2 (hidden no) to c1 (hidden no): same address no, same Contact yes",
      "ENGINE merge c1 c2",
      "ENGINE merge c2 c3 check: adding c3 (hidden no) to c1 (hidden no): same address yes, same Contact yes; "
        + "to c2 (hidden no): same address no, same Contact yes",
      "ENGINE merge c2 c3 refused: merge_same_number",
    ])
  }

  func testOnlyItsOwnRefusalsAreAReason() {
    XCTAssertEqual(EngineMergeRule.reason(VpEngineError.invalidState(EngineMergeRule.sameNumber)), "merge_same_number")
    XCTAssertEqual(EngineMergeRule.reason(VpEngineError.invalidState(EngineMergeRule.hiddenNumber)), "merge_hidden_number")
    XCTAssertNil(EngineMergeRule.reason(VpEngineError.invalidState("Merge failed")))
    XCTAssertNil(EngineMergeRule.reason(VpEngineError.notRegistered))
    XCTAssertNil(EngineMergeRule.reason(EngineRefused()))
  }

  // MARK: The engine

  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    var next = 0
    calls = EngineCalls(host: host, scheduler: clock, clock: { [clock] in clock!.now }) {
      next += 1
      return "c\(next)"
    }
    calls.reporting = kit
  }

  private func up(_ party: EngineMergeParty) -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    leg.party = party
    for state: LpCallState in [.incomingReceived, .connected, .streamsRunning] {
      leg.state = state
      calls.legChanged(leg, state)
    }
    leg.forget()
    return leg
  }

  func testARefusalTouchesNothing() {
    let a = up(party("+61355501234"))
    a.state = .paused
    calls.legChanged(a, .paused)
    let b = up(party("+61355501234"))
    (host.order, host.events, kit.told) = ([], [], [])
    let muted = [a.microphoneMuted, b.microphoneMuted]
    for (one, other) in [("c1", "c2"), ("c2", "c1")] {
      XCTAssertThrowsError(try calls.merge(one, other)) {
        XCTAssertEqual($0 as? VpEngineError, .invalidState("merge_same_number"))
      }
    }
    clock.advance(EngineCalls.answerWait + 1)
    XCTAssertEqual(host.order, [], "liblinphone isn't asked, and CallKit isn't told")
    XCTAssertEqual(host.failures, [])
    XCTAssertEqual(kit.told, [])
    XCTAssertEqual(host.events, [])
    XCTAssertEqual(a.did + b.did, [])
    XCTAssertEqual([a.microphoneMuted, b.microphoneMuted], muted)
    XCTAssertEqual([calls.state(of: "c1"), calls.state(of: "c2")], [.heldByMe, .connected])
  }

  func testAThirdCallWithANumberThatIsMergedAlready() throws {
    let a = up(party("+61355501234"))
    let b = up(party("+61355501235"))
    try calls.merge("c1", "c2")
    let c = up(party("+61355501234"))
    host.order = []
    // With either of the two: the number may be the other one's.
    for (one, other) in [("c2", "c3"), ("c3", "c2"), ("c1", "c3")] {
      XCTAssertThrowsError(try calls.merge(one, other)) {
        XCTAssertEqual($0 as? VpEngineError, .invalidState("merge_same_number"))
      }
    }
    XCTAssertEqual(host.order, [])
    XCTAssertTrue(a.conference != nil && a.conference === b.conference && c.conference == nil)
  }

  /// The Contact came to be the same while the merge waited for a hold.
  func testARefusalAfterWaitingSaysWhyToo() throws {
    for (user, why) in [("+61355501234", "merge_same_number"), ("anonymous", "merge_hidden_number")] {
      host.failures = []
      let a = up(party(user, contact: "x@192.0.2.10:5061"))
      let b = up(party(user))
      let ids = Array(Set(host.events.map(\.id)).sorted().suffix(2))
      a.state = .pausing
      calls.legChanged(a, .pausing)
      try calls.merge(ids[0], ids[1])
      XCTAssertEqual(host.failures, [], "it waits")
      a.party.contact = b.party.contact
      host.order = []
      a.state = .paused
      calls.legChanged(a, .paused)
      clock.advance(0)
      XCTAssertEqual(host.failures, ["\(ids[0]) merge \(why)"])
      XCTAssertFalse(host.order.contains("merge"))
      XCTAssertEqual([calls.state(of: ids[0]), calls.state(of: ids[1])], [.heldByMe, .connected])
    }
  }

  /// The hidden one first, or liblinphone takes it for the other one's phone.
  func testAHiddenNumberGoesInFirst() throws {
    let a = up(party("+61355501234"))
    let b = up(party("anonymous", host: "anonymous.invalid"))
    host.order = []
    try calls.merge("c1", "c2")
    XCTAssertTrue(host.mixed.elementsEqual([b, a], by: ===))
    XCTAssertEqual(Array(host.order.prefix(2)), ["merging c1 c2", "merge"], "CallKit hears the calls as they were tapped")
  }
}
