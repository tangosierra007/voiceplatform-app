import XCTest

@testable import VpCore

/// The merge cure (iOS leaves the first call on hold after a merge) together with
/// the app's End beside each caller, and Hang up for both.
@MainActor final class HangupTrialTests: XCTestCase {
  private enum Goes: CaseIterable { case second, first, secondByFarEnd, firstByFarEnd }

  /// One goes at any moment after the merge, also before iOS has done anything: the
  /// other is live in the app and on iOS's screen, with sound.
  func testTheOneWhoStaysHasSound() throws {
    for goes in Goes.allCases {
      for steps in 0...8 {
        let what = "\(goes) after \(steps) steps"
        let phone = CallsTogether()
        let a = phone.up("201"), b = phone.up("202")
        phone.settle()
        try phone.calls.merge(try XCTUnwrap(phone.id(a)), try XCTUnwrap(phone.id(b)))
        for i in 0..<steps { i.isMultiple(of: 2) ? phone.performOne() : phone.turn() }
        let (gone, stays) = goes == .second || goes == .secondByFarEnd ? (b, a) : (a, b)
        if goes == .second || goes == .first {
          try phone.calls.hangUp(try XCTUnwrap(phone.id(gone)))
        } else {
          phone.over(gone)
        }
        phone.settle()
        XCTAssertEqual(phone.state(stays), .connected, what)
        XCTAssertEqual(phone.screen(stays)?.held, false, what)
        XCTAssertTrue(phone.isAudioActive, what)
        XCTAssertTrue(stays.hearsUs, what)
        XCTAssertEqual(phone.faults, [], what)
      }
    }
  }

  func testHangUpForBoth() throws {
    for steps in 0...8 {
      let phone = CallsTogether()
      let a = phone.up("201"), b = phone.up("202")
      phone.settle()
      let ids = [try XCTUnwrap(phone.id(a)), try XCTUnwrap(phone.id(b))]
      try phone.calls.merge(ids[0], ids[1])
      for i in 0..<steps { i.isMultiple(of: 2) ? phone.performOne() : phone.turn() }
      for id in ids { try phone.calls.hangUp(id) }
      phone.settle()
      XCTAssertEqual(phone.screens.count, 0)
      XCTAssertFalse(phone.isAudioActive)
      XCTAssertEqual(phone.faults, [])
    }
  }
}
