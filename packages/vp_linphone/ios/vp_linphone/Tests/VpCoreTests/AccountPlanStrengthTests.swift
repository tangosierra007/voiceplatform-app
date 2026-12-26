import XCTest

@testable import VpCore

/// Gaps found by reading the other tests while choosing the faults for
/// tool/ios/mutate.py.
final class AccountPlanStrengthTests: XCTestCase {
  func testEveryLineBreakInTheDisplayNameBecomesASpace() throws {
    // CR, LF, next line, line separator, paragraph separator, tab, escape.
    for c in ["\r", "\n", "\u{85}", "\u{2028}", "\u{2029}", "\t", "\u{1B}"] {
      let plan = try AccountPlan(
        authUsername: "app-abcde12345", sipDomain: "democo.sip.example.com", outboundProxy: "sip:edge.example.com",
        displayName: "Ava\(c)Nguyen", pushProvider: nil, pushPrid: nil, pushParam: nil)
      XCTAssertEqual(plan.displayName, "Ava Nguyen")
    }
  }

  /// Every ASCII character, one at a time, in every field that goes into a
  /// header: exactly the ones meant are let through.
  func testOnlyTheCharactersMeantAreAllowed() {
    let word = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
    func allowed(_ make: (String) throws -> Void) -> String {
      String((0...127).map { Character(Unicode.Scalar($0)) }.filter { (try? make("x\($0)x")) != nil })
    }
    func sorted(_ s: String) -> String { String(s.sorted { $0.asciiValue! < $1.asciiValue! }) }
    func plan(user: String = "u", domain: String = "d") throws {
      _ = try AccountPlan(
        authUsername: user, sipDomain: domain, outboundProxy: "sip:edge.example.com", displayName: "",
        pushProvider: nil, pushPrid: nil, pushParam: nil)
    }
    XCTAssertEqual(allowed { try plan(user: $0) }, sorted(word + "._~!$&'()*+,=-"))
    XCTAssertEqual(allowed { try plan(domain: $0) }, sorted(word + ".-"))
    for field in 0..<3 {
      let push = allowed {
        var v = ["a", "b", "c"]
        v[field] = $0
        _ = try AccountPlan.pushParameters(provider: v[0], prid: v[1], param: v[2])
      }
      XCTAssertEqual(push, sorted(word + "-_.~:+/&"), "field \(field)")
    }
  }
}
