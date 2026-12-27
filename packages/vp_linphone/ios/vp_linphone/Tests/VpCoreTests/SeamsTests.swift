import XCTest

@testable import VpCore

final class SeamsTests: XCTestCase {
  func testErrorCodesMatchTheKotlinSide() {
    XCTAssertEqual(VpEngineError.emergencyUseDialler.code, "emergency_use_dialler")
    XCTAssertEqual(VpEngineError.notRegistered.code, "not_registered")
    XCTAssertEqual(VpEngineError.microphoneDenied.code, "microphone_denied")
    XCTAssertEqual(VpEngineError.noSuchCall("1").code, "no_such_call")
    XCTAssertEqual(VpEngineError.invalidState("x").code, "invalid_state")
  }
}
