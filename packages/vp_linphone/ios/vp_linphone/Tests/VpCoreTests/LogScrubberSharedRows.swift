import XCTest

@testable import VpCore

/// Rows for the scrubber's table that Dart, Kotlin and Swift share, kept here
/// until its owners take them. ACMA fictional numbers only.
enum LogScrubberSharedRows {
  /// For packages/vp_linphone/test/shared_scrub_cases.dart. A made-up token only.
  static let scrubCases: [(String, String)] = [
    // A quoted value with no closing quote: to the end of the line.
    (#"password="abc def"#, "password=[scrubbed]"),
    ("password=\"abc def\r\nExpires: 60", "password=[scrubbed]\r\nExpires: 60"),
    (#""token": "abc"#, #""token": [scrubbed]"#),
    (#"nonce="5f2c1a"#, "nonce=[scrubbed]"),
    // An escaped quote inside, or JSON inside a JSON string.
    (#"{"password":"ab\"cd","user":"ava"}"#, #"{"password":[scrubbed],"user":"ava"}"#),
    (#"{"password":"ab\\","user":"ava"}"#, #"{"password":[scrubbed],"user":"ava"}"#),
    (#"{\"password\":\"ab cd\",\"user\":\"ava\"}"#, #"{\"password\":[scrubbed],\"user\":\"ava\"}"#),
    (#"{\"token\":\"ab\\\"cd\"}"#, #"{\"token\":[scrubbed]}"#),
    (#"password="abc\", token="xyz""#, "password=[scrubbed]"),
    // liblinphone's own words for the push token.
    (
      "Push notification information updated: param [app], prid [dXk3:APA91bH-x_y]",
      "Push notification information updated: param [app], prid [scrubbed]"
    ),
    ("prid [abc def", "prid [scrubbed]"),
    ("token [scrubbed]", "token [scrubbed]"),
    ("passed [3 of 5]", "passed [3 of 5]"),
    // Phone numbers, however they are spaced.
    ("dial 0491\u{A0}570\u{A0}156 now", "dial [n] now"),
    ("dial 0491\u{2011}570\u{2011}156 now", "dial [n] now"),
    ("dial 0491%20570%20156 now", "dial [n] now"),
    ("dial 0491%2D570%2d156 now", "dial [n] now"),
    ("dial 0491%C2%A0570%C2%A0156 now", "dial [n] now"),
    ("dial 0491_570_156 now", "dial [n] now"),
    ("dial 0491,570,156 now", "dial [n] now"),
    ("dial 0491   570   156 now", "dial [n] now"),
    ("dial (03) \u{2013}5550 1201 now", "dial ([n] now"),
    ("dial 0491\t570\t156 now", "dial [n] now"),
    // Addresses stay, in a list too.
    ("dns 192.0.2.1, 192.0.2.20", "dns 192.0.2.1, 192.0.2.20"),
    ("dns 192.0.2.1,192.0.2.20", "dns 192.0.2.1,192.0.2.20"),
    ("https://example.com/a%20b/12%2034", "https://example.com/a%20b/12%2034"),
  ]
}

final class LogScrubberSharedRowsTests: XCTestCase {
  func testScrubCases() {
    let s = LogScrubber()
    for (input, expected) in LogScrubberSharedRows.scrubCases {
      XCTAssertEqual(s.scrub(input), expected)
      XCTAssertEqual(s.scrub(expected), expected, "idempotent")
    }
  }
}
