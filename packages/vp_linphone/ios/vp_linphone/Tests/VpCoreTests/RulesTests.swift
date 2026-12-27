import XCTest

@testable import VpCore

/// RulesTest in MappingTest.kt. The emergency table itself is tested with
/// EmergencyNumbers; here the rule is a fake and only its place is tested.
final class RulesTests: XCTestCase {

  private func fakeRule(_ number: String) -> String? { number == "emergency" ? "emergency" : nil }

  private func gate(_ number: String, account: Bool = true, registered: Bool = true, microphone: Bool = true)
    -> VpEngineError?
  {
    Rules.callGate(
      number: number, hasAccount: account, registered: registered, microphone: microphone,
      emergencyNumber: fakeRule)
  }

  func testEmergencyIsRefusedFirstWhateverElseHolds() {
    for acc in [true, false] {
      for reg in [true, false] {
        for mic in [true, false] {
          XCTAssertEqual(
            gate("emergency", account: acc, registered: reg, microphone: mic), .emergencyUseDialler,
            "\(acc) \(reg) \(mic)")
        }
      }
    }
  }

  func testTheEmergencyRuleSeesTheNumberAsWritten() {
    var seen: [String] = []
    _ = Rules.callGate(
      number: " +61 (3) 5550-1201", hasAccount: false, registered: false, microphone: false,
      emergencyNumber: {
        seen.append($0)
        return nil
      })
    XCTAssertEqual(seen, [" +61 (3) 5550-1201"], "the number as written, once, as on Android")
  }

  func testNormalNumbersNeedAnAccountRegistrationAndMicrophone() {
    XCTAssertNil(gate("204"))
    XCTAssertEqual(gate("204", account: false, registered: false), .notRegistered)
    XCTAssertEqual(gate("204", account: false), .notRegistered)
    XCTAssertEqual(gate("204", registered: false), .notRegistered)
    XCTAssertEqual(gate("204", registered: false, microphone: false), .notRegistered)
    XCTAssertEqual(gate("204", microphone: false), .microphoneDenied)
  }

  func testDialStrings() {
    XCTAssertEqual(Rules.dialString("0491 570 737"), "0491570737")
    XCTAssertEqual(Rules.dialString(" +61 3 5550 1201"), "+61355501201")
    XCTAssertEqual(Rules.dialString("*97"), "*97")
    XCTAssertEqual(Rules.dialString("61+355501201"), "61355501201")
    XCTAssertEqual(Rules.dialString("(+61) 3 5550 1201"), "61355501201")
    XCTAssertEqual(Rules.dialString("204@evil.example.com;x=1\r\n"), "2041")
    XCTAssertTrue(Rules.isDialable("204"))
    XCTAssertTrue(Rules.isDialable("+61355501201"))
    XCTAssertTrue(Rules.isDialable(String(repeating: "1", count: 32)))
    XCTAssertFalse(Rules.isDialable(String(repeating: "1", count: 33)))
    for bad in ["+", "", "20+4", "204\r\n", "2 04", "204;x"] { XCTAssertFalse(Rules.isDialable(bad), bad) }
  }

  func testDialStringsKeepAsciiDigitsOnly() {
    // Arabic-Indic, Devanagari and full-width digits are not dialled.
    XCTAssertEqual(Rules.dialString("٠١٢"), "")
    XCTAssertEqual(Rules.dialString("०१२"), "")
    XCTAssertEqual(Rules.dialString("1０2"), "12")
    XCTAssertFalse(Rules.isDialable("٢٠٤"))
  }

  func testADigitWithACombiningMarkIsStillADigit() {
    // As in Kotlin and Dart. A keycap emoji is digit + U+FE0F + U+20E3, which
    // Swift would otherwise read as one Character that isn't the digit.
    XCTAssertEqual(Rules.dialString("2\u{FE0F}\u{20E3}0\u{301}4"), "204")
    XCTAssertFalse(Rules.isDialable("204\u{301}"))
    XCTAssertFalse(Rules.isValidDtmf("1\u{301}"))
  }

  func testInstanceIds() {
    let uuid = "0e2f3c4a-5b6c-4d7e-8f90-a1b2c3d4e5f6"
    XCTAssertEqual(Rules.instanceUuid("urn:uuid:\(uuid.uppercased())"), uuid)
    XCTAssertEqual(Rules.instanceUuid(" urn:uuid:\(uuid)\n"), uuid)
    for bad in [
      "", uuid, "urn:uuid:", "urn:uuid:not-a-uuid", "<urn:uuid:\(uuid)>", "urn:uuid:\(uuid)-",
      "urn:uuid:\(uuid)\";x=\"", "urn:uuid:0e2f3c4a5b6c4d7e8f90a1b2c3d4e5f6", "urn:uuid:g\(uuid.dropFirst())",
    ] {
      XCTAssertNil(Rules.instanceUuid(bad), bad)
    }
  }

  func testDtmf() {
    XCTAssertTrue(Rules.isValidDtmf("123*#A"))
    XCTAssertTrue(Rules.isValidDtmf("abcdABCD"))
    XCTAssertTrue(Rules.isValidDtmf(String(repeating: "1", count: 64)))
    for bad in ["12x", "", "1 2", "e", "1,2", String(repeating: "1", count: 65)] {
      XCTAssertFalse(Rules.isValidDtmf(bad), bad)
    }
  }
}
