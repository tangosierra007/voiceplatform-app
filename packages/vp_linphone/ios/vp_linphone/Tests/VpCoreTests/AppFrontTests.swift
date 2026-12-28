import XCTest

@testable import VpCore

final class AppFrontTests: XCTestCase {
  func testOnlyAnActiveAppIsInFront() {
    XCTAssertEqual(AppPlace.allCases.filter { !AppFront.isAway($0) }, [.active])
    XCTAssertTrue(AppFront.isAway(.inactive))
    XCTAssertTrue(AppFront.isAway(.background))
  }
}
