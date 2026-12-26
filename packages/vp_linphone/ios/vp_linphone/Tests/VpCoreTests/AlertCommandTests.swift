import XCTest

@testable import VpCore

final class AlertCommandTests: XCTestCase {
  private func parse(_ method: String, _ arguments: [String: Any]? = nil) throws -> AlertCommand? {
    try AlertCommand.parse(method, arguments)
  }

  func testEveryMethodInTheTable() throws {
    XCTAssertEqual(try parse("alertToken"), .token)
    XCTAssertEqual(try parse("alertStatus"), .status)
    XCTAssertEqual(try parse("askAlerts"), .ask)
    XCTAssertEqual(try parse("openAlertSettings"), .openSettings)
    XCTAssertEqual(try parse("alertStep", ["moment": "recents", "callUp": false]), .step(.recents, callUp: false))
    XCTAssertEqual(try parse("alertStep", ["moment": "turnOn", "callUp": true]), .step(.turnOn, callUp: true))
    XCTAssertEqual(
      try parse("setBadge", ["recents": 2, "messages": 1, "showsMessages": true]),
      .badge(recents: 2, messages: 1, showsMessages: true))
    XCTAssertEqual(try parse("userLines", ["count": 2]), .userLines(2))
    XCTAssertEqual(
      try parse("logLine", ["line": "api: GET /me failed", "signingIn": false]),
      .logLine("api: GET /me failed", signingIn: false))
    XCTAssertEqual(try parse("logLine", ["line": "x", "signingIn": true]), .logLine("x", signingIn: true))
  }

  /// What lib/net/api_log.dart writes. Its own test has every path.
  func testTheScrubberLeavesTheAppsLinesWhole() {
    for line in [
      "api: PUT /devices/me/push-token failed, status 503 token_expired, 20123 ms",
      "api: POST /devices/me/sip-credentials failed, no connection in time, 10004 ms",
      "api: GET /media/{id} failed, status 404 not_found, 87 ms",
      "api: POST /auth/refresh not readable, field accessToken, got nothing, wanted String, 412 ms",
      "api: GET /history not readable, field items[].number, got a number, wanted String, 412 ms",
    ] {
      XCTAssertEqual(LogScrubber().scrub(line), line)
    }
  }

  func testAnUnknownMethodIsNotOurs() throws {
    XCTAssertNil(try parse("voipToken"))
    XCTAssertNil(try parse(""))
  }

  func testWrongArgumentsAreRefusedNotGuessed() {
    let wrong: [(String, [String: Any]?)] = [
      ("alertStep", nil), ("alertStep", ["moment": "start", "callUp": false]), ("alertStep", ["moment": "recents"]),
      ("userLines", nil), ("userLines", ["count": "2"]), ("userLines", ["count": -1]),
      ("logLine", nil), ("logLine", ["line": "x"]), ("logLine", ["line": "", "signingIn": false]),
      ("logLine", ["line": 5, "signingIn": false]), ("logLine", ["line": "one\ntwo", "signingIn": false]),
      ("logLine", ["line": "one\rtwo", "signingIn": false]), ("logLine", ["line": "one\u{2028}two", "signingIn": false]),
      ("logLine", ["line": String(repeating: "a", count: 401), "signingIn": false]),
      ("setBadge", ["recents": 2]), ("setBadge", ["recents": "2", "messages": 1, "showsMessages": true]),
    ]
    for (method, arguments) in wrong {
      XCTAssertThrowsError(try parse(method, arguments), method) {
        XCTAssertEqual($0 as? AlertCommand.BadArguments, .init())
      }
    }
  }
}

@MainActor final class AlertOpeningTests: XCTestCase {
  private let opening = AlertOpening()

  func testKeptUntilDartHasItAndGivenOnce() {
    XCTAssertNil(opening.take())
    opening.keep(.voicemail)
    XCTAssertEqual(opening.take(), .voicemail)
    XCTAssertNil(opening.take())
    opening.keep(.messages)
    opening.delivered(.messages)
    XCTAssertNil(opening.take(), "told live")
  }

  func testALaterTapIsNotLostWhenTheEarlierOneIsDelivered() {
    opening.keep(.voicemail)
    opening.keep(.messages)
    opening.delivered(.voicemail)
    XCTAssertEqual(opening.take(), .messages)
  }

  func testSignOutForgetsIt() {
    opening.keep(.voicemail)
    opening.clear()
    XCTAssertNil(opening.take())
  }
}
