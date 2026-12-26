import XCTest

@testable import VpCore

/// The example app's EngineAccess.callKitIds reads these private names by
/// reflection. If this fails, change it there too.
@MainActor final class CallCoordinatorNamesTests: XCTestCase {
  func testTheTestAppFindsTheCallsOfTheCoordinator() throws {
    let h = Harness()
    h.connectedCall("a")
    h.invite("b", from: "+61255501235")
    let calls = try XCTUnwrap(Mirror(reflecting: h.coordinator as any VpCallReporting).descendant("calls"))
    var ids: [String: UUID] = [:]
    for entry in Mirror(reflecting: calls).children {
      let entry = Mirror(reflecting: entry.value)
      ids[try XCTUnwrap(entry.descendant("callId") as? String)] = try XCTUnwrap(entry.descendant("uuid") as? UUID)
    }
    XCTAssertEqual(ids, ["a": Harness.id(1), "b": Harness.id(2)])
  }
}
