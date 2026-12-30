import XCTest

@testable import VpCore

/// While iOS lists a call that isn't ours, an ordinary mobile call for example, the app
/// never asks it by itself to take one of ours off hold. Whatever the person taps, and
/// whatever iOS does itself, is as ever.
@MainActor final class MobileCallHoldTests: XCTestCase {
  private typealias Leg = CallsTogether.Leg
  private func id(_ phone: CallsTogether, _ leg: Leg) throws -> String { try XCTUnwrap(phone.id(leg)) }

  private func iOSHolds(_ phone: CallsTogether, _ on: Bool, _ legs: Leg...) throws {
    for leg in legs { phone.perform(.hold(try XCTUnwrap(phone.screen(leg)).id, on)) }
  }
  private func isLive(_ phone: CallsTogether, _ legs: Leg..., line: UInt = #line) {
    for leg in legs {
      XCTAssertEqual(phone.state(leg), .connected, line: line)
      XCTAssertEqual(phone.screen(leg)?.held, false, line: line)
      XCTAssertTrue(leg.hearsUs, line: line)
    }
    XCTAssertTrue(phone.isAudioActive, line: line)
    XCTAssertEqual(phone.faults, [], line: line)
  }
  private func isOnHold(_ phone: CallsTogether, _ legs: Leg..., line: UInt = #line) {
    for leg in legs {
      XCTAssertEqual(phone.state(leg), .heldByMe, line: line)
      XCTAssertEqual(phone.screen(leg)?.held, true, line: line)
      XCTAssertFalse(leg.hearsUs, line: line)
    }
    XCTAssertEqual(phone.faults, [], line: line)
  }

  /// Hold & Accept, and back: by iOS, by the person after it or during it.
  func testHeldForAMobileCallAndBack() throws {
    for way in ["iOS", "after", "during"] {
      let phone = CallsTogether()
      let a = phone.up("201")
      phone.settle()
      phone.mobileCall = true
      try iOSHolds(phone, true, a)
      phone.settle()
      isOnHold(phone, a)
      if way != "during" { phone.mobileCall = false }
      if way == "iOS" { try iOSHolds(phone, false, a) } else { try phone.calls.resume(try id(phone, a)) }
      XCTAssertEqual(phone.resumesAsked, way == "iOS" ? 0 : 1, way)
      phone.settle()
      isLive(phone, a)
    }
  }

  /// The same with two that are merged.
  func testAMergeHeldForAMobileCallAndBack() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.settle()
    isLive(phone, a, b)
    phone.mobileCall = true
    try iOSHolds(phone, true, a, b)
    phone.settle()
    isOnHold(phone, a, b)
    phone.mobileCall = false
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    isLive(phone, a, b)
  }

  /// Declined: nothing happens to ours.
  func testAMobileCallThatOnlyRings() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    phone.mobileCall = true
    phone.settle()
    try phone.calls.hold(try id(phone, a))
    phone.settle()
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    phone.mobileCall = false
    phone.settle()
    isLive(phone, a)
  }

  /// In a mobile call ours is answered, on iOS's screen or in the app, or placed.
  func testACallTakenDuringAMobileCall() throws {
    for way in ["iOS", "app", "out"] {
      let phone = CallsTogether()
      phone.mobileCall = true
      let a: Leg
      if way == "out" {
        _ = try phone.place("201", waits: false)
        phone.performRequests()
        a = try XCTUnwrap(phone.legs.first)
        for _ in 0..<3 { phone.answers(a) }
      } else {
        a = phone.invited("201")
        if way == "iOS" {
          phone.perform(.answer(try XCTUnwrap(phone.screen(a)).id))
        } else {
          try phone.calls.answer(try id(phone, a))
          XCTAssertEqual(phone.requests.count, 1, "iOS is asked to answer: it is the person's tap")
        }
      }
      phone.settle()
      isLive(phone, a)
    }
  }

  /// Its far end won't take the hold. It used to come back by itself, over the mobile
  /// call. Now it waits for a tap, also when the mobile call is over or iOS lists it on.
  func testARefusedHold() throws {
    for isOver in [false, true] {
      let phone = CallsTogether()
      let a = phone.up("201")
      phone.settle()
      phone.mobileCall = true
      try iOSHolds(phone, true, a)
      for _ in 0..<3 where a.state == .pausing { phone.answers(a, false) }
      if isOver { phone.mobileCall = false }
      phone.settle()
      phone.clock.advance(60)
      phone.settle()
      XCTAssertEqual(phone.resumesAsked, 0)
      isOnHold(phone, a)
      for _ in 0..<2 {
        try phone.calls.resume(try id(phone, a))
        phone.settle()
        isLive(phone, a)
        try phone.calls.hold(try id(phone, a))
        phone.settle()
        isOnHold(phone, a)
      }
    }
  }

  /// iOS lists the other call only after the far end has said no: as before.
  func testAListThatIsLate() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    try iOSHolds(phone, true, a)
    phone.answers(a, false)
    XCTAssertEqual(phone.resumesAsked, 1)
    phone.mobileCall = true
    phone.settle()
    isLive(phone, a)
  }

  /// Merged with a mobile call on hold behind them. The one that is left takes a tap.
  func testAMergeBesideAMobileCall() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    phone.mobileCall = true
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.settle()
    XCTAssertTrue(a.hearsUs && b.hearsUs && phone.isAudioActive)
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
    phone.over(b)
    phone.settle()
    XCTAssertEqual(phone.resumesAsked, 0)
    isOnHold(phone, a)
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    isLive(phone, a)
  }
}
