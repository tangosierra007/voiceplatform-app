import XCTest

@testable import VpCore

/// The call gate with the real emergency rule, over the shared table. RulesTests
/// uses a stand-in, so this is the test that the two really fit together.
final class EmergencyGateTests: XCTestCase {
  private func gate(_ number: String, ready: Bool) -> VpEngineError? {
    Rules.callGate(
      number: number, hasAccount: ready, registered: ready, microphone: ready,
      emergencyNumber: EmergencyNumbers.emergencyNumber(in:))
  }

  func testEveryEmergencyRowIsRefusedWhateverTheState() throws {
    let text = try String(contentsOf: Repo.file("packages/vp_linphone/test/fixtures/emergency_numbers.txt"), encoding: .utf8)
    var rows = 0
    for line in text.components(separatedBy: "\n") where line.hasPrefix("E\t") {
      let number = String(line.dropFirst(2))
      XCTAssertEqual(gate(number, ready: false), .emergencyUseDialler, "'\(number)'")
      XCTAssertEqual(gate(number, ready: true), .emergencyUseDialler, "'\(number)'")
      rows += 1
    }
    XCTAssertGreaterThan(rows, 250)
  }

  func testOrdinaryNumbersPassWhenReady() {
    for number in ["0491 570 156", "+61 2 5550 0100", "201", "*97"] {
      XCTAssertNil(gate(number, ready: true), "'\(number)'")
    }
  }
}
