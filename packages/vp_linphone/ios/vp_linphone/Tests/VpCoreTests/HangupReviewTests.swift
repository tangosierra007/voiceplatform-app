import XCTest

@testable import VpCore

@MainActor final class HangupReviewTests: XCTestCase {
  /// The far end refuses the hold, also when it is asked again: two live calls
  /// that nobody merged, and not for a moment.
  func testARefusedHoldLeavesTwoLive() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    let b = phone.invited("202")
    try phone.calls.answer(try XCTUnwrap(phone.id(b)))
    for _ in 0..<50 {
      for leg in phone.legs where EngineHoldPlan.isBusy(leg.state) { phone.answers(leg, leg !== a) }
      phone.performRequests()
      phone.turn()
    }
    phone.clock.advance(5)
    phone.turn()
    XCTAssertNotEqual([phone.state(a), phone.state(b)], [.connected, .connected], "\(phone.failures)")
  }

  /// The same with Swap.
  func testARefusedHoldInASwap() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    try phone.calls.hold(try XCTUnwrap(phone.id(b)))
    try phone.calls.resume(try XCTUnwrap(phone.id(a)))
    for _ in 0..<50 {
      for leg in phone.legs where EngineHoldPlan.isBusy(leg.state) { phone.answers(leg, leg !== b) }
      phone.performRequests()
      phone.turn()
    }
    phone.clock.advance(5)
    phone.turn()
    XCTAssertNotEqual([phone.state(a), phone.state(b)], [.connected, .connected], "\(phone.failures)")
  }

  /// The app ends a merged call for everybody, so it has to hear of a merge, though
  /// both calls may be live before it and after it; and of its end.
  func testTheAppHearsWhoIsMerged() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    let one = try XCTUnwrap(phone.id(a)), two = try XCTUnwrap(phone.id(b))
    let merged = { [one, two].map { phone.shown[$0]?.merged } }
    XCTAssertEqual(merged(), [false, false])
    try phone.calls.merge(one, two)
    phone.settle()
    XCTAssertEqual(merged(), [true, true])
    try phone.calls.hold(one)
    phone.settle()
    XCTAssertEqual(merged(), [true, true], "on hold together")
    try phone.calls.hangUp(two)
    phone.settle()
    XCTAssertEqual(merged(), [false, false], "one has gone, and one is left")
  }
}
