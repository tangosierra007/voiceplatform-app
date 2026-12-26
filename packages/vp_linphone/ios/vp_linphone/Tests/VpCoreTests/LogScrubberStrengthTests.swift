import XCTest

@testable import VpCore

/// Gaps found by reading the other tests while choosing the faults for
/// tool/ios/mutate.py.
final class LogScrubberStrengthTests: XCTestCase {
  private func scrub(_ line: String) -> String { LogScrubber().scrub(line) }

  /// Every key the rules name, in the cases servers and libraries write.
  func testEveryKeyIsScrubbedInAnyCase() {
    let digest = ["response", "rspauth", "nextnonce", "cnonce", "nonce", "opaque", "nc"]
    let named = [
      "password", "passwd", "pass", "pwd", "ha1", "secret", "pn-prid", "prid", "token", "access_token",
      "refresh_token",
    ]
    for key in digest + named {
      for k in [key, key.uppercased(), key.capitalized] {
        XCTAssertEqual(scrub("x \(k)=zq9x, y"), "x \(k)=[scrubbed], y")
        XCTAssertEqual(scrub("x \(k)=\"z q9x\", y"), "x \(k)=[scrubbed], y")
      }
    }
    for k in named {
      XCTAssertEqual(scrub("x \(k): zq9x, y"), "x \(k): [scrubbed], y")
      XCTAssertEqual(scrub("{\"\(k)\":\"z q9x\"}"), "{\"\(k)\":[scrubbed]}")
    }
  }

  func testHeadersAndBearerTokensInAnyCase() {
    for name in ["authorization", "AUTHORIZATION", "proxy-authorization", "Proxy-Authorization"] {
      XCTAssertEqual(scrub("\(name): Digest a=\"b\", c=\"d\"\r\nx"), "\(name): [scrubbed]\r\nx")
    }
    // Every character RFC 6750 allows in one.
    for word in ["bearer", "BEARER", "Bearer"] {
      XCTAssertEqual(scrub("\(word) aZ0.b_c~d+e/f-g== ok"), "Bearer [scrubbed] ok")
    }
  }

  /// JSON inside a JSON string doubles each backslash, and once more doubles them again.
  func testASecretWithEscapedCharactersInIt() {
    for slashes in ["\\", "\\\\", "\\\\\\\\"] {
      for (character, escaped) in [("\n", "n"), ("\r", "r"), ("\t", "t"), ("ä", "u00e4")] {
        let scrubber = LogScrubber(secrets: ["zq9\(character)x7w"])
        XCTAssertEqual(scrubber.scrub("set zq9\(slashes)\(escaped)x7w ok"), "set [scrubbed] ok", slashes + escaped)
      }
    }
  }

  func testAValueAfterAnyKindOfSpace() {
    for space in ["\t", "\u{0B}", "\u{1680}", "\u{2003}", "\u{202F}", "\u{3000}", "\u{FEFF}"] {
      XCTAssertEqual(scrub("x password:\(space)zq9x7w y"), "x password:\(space)[scrubbed] y", "\(space.unicodeScalars.map(\.value))")
    }
  }

  func testNothingOfAQuotedValueComesBackAfterAKeyInsideIt() {
    XCTAssertEqual(scrub("x password=\"z token=q9 x7\" y"), "x password=[scrubbed] y")
    XCTAssertEqual(scrub("x nonce=\"z nc=q9 x7\" y"), "x nonce=[scrubbed] y")
  }

  /// A rule that ran first would take part of the secret and leave the rest.
  func testAnExactSecretGoesWholeWhateverTheRulesMakeOfIt() {
    for secret in ["horse123456staple", "horse@example.com-staple", "horse,token=staple staple"] {
      XCTAssertEqual(LogScrubber(secrets: [secret]).scrub("set \(secret) ok"), "set [scrubbed] ok")
    }
  }
}
