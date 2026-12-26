import XCTest

@testable import VpCore

/// The platform team builds its sender from the examples in
/// docs/ios/NOTIFICATIONS.md, so they are held to the app's own rules here.
final class AlertDocExamplesTests: XCTestCase {
  private func examples() throws -> [[String: Any]] {
    let doc = try String(contentsOf: Repo.file("docs/ios/NOTIFICATIONS.md"), encoding: .utf8)
    return try doc.components(separatedBy: "```json\n").dropFirst().map {
      let json = $0.components(separatedBy: "```")[0]
      return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], json)
    }
  }

  private func aps(_ type: String) throws -> [String: Any] {
    let example = try XCTUnwrap(try examples().first { $0["type"] as? String == type }, type)
    return try XCTUnwrap(example["aps"] as? [String: Any])
  }

  func testEveryTypeHasAnExampleTheAppUnderstands() throws {
    let types = try examples().map { try XCTUnwrap(AlertNotice(userInfo: $0)).type }
    XCTAssertEqual(types, [.voicemail, .message, .signedOut, .config])
  }

  /// APP5: only these keys, and no words, just the name of ours.
  func testNothingPersonal() throws {
    for e in try examples() {
      let type = try XCTUnwrap(e["type"] as? String)
      let ours: Set<String> = ["aps", "type", "pushId", "sentAt"]
      XCTAssertEqual(Set(e.keys), type == "signed_out" ? ours.union(["deviceId"]) : ours, type)
      if let alert = try aps(type)["alert"] {
        XCTAssertEqual(alert as? [String: String], ["loc-key": "push.\(type)"])
      }
    }
  }

  func testVoicemailAndMessageHaveASoundAndTheCount() throws {
    for type in ["voicemail", "message"] {
      let aps = try aps(type)
      XCTAssertEqual(Set(aps.keys), ["alert", "sound", "badge"], "\(type): it doesn't wake the app")
      XCTAssertEqual(aps["sound"] as? String, "default")
      XCTAssertNotNil(aps["badge"] as? Int)
    }
  }

  /// The words iOS shows. A key that isn't in the file would show nothing.
  func testTheAppHasWordsForEveryKey() throws {
    let file = try String(contentsOf: Repo.file("ios/Runner/en.lproj/Localizable.strings"), encoding: .utf8)
    var words: [String: String] = [:]
    for m in file.matches(of: #/(?m)^"([^"]+)" = "([^"]+)";$/#) { words[String(m.1)] = String(m.2) }
    XCTAssertEqual(
      words,
      [
        "push.voicemail": "New voicemail", "push.message": "New message",
        "push.signed_out": "You've been signed out", "push.config": "Your settings have changed",
      ])
    XCTAssertEqual(Set(words.keys), Set(AlertType.allCases.map { "push.\($0.rawValue)" }))
    let project = try String(contentsOf: Repo.file("ios/Runner.xcodeproj/project.pbxproj"), encoding: .utf8)
    XCTAssertTrue(project.contains("/* Localizable.strings in Resources */,"), "built into the app")
  }

  func testConfigIsAPureBackgroundPush() throws {
    XCTAssertEqual(try aps("config") as? [String: Int], ["content-available": 1])
  }

  func testSignOutShowsAndWakesAndClearsTheBadge() throws {
    let aps = try aps("signed_out")
    XCTAssertEqual(Set(aps.keys), ["alert", "content-available", "badge"])
    XCTAssertEqual(aps["content-available"] as? Int, 1)
    XCTAssertEqual(aps["badge"] as? Int, 0)
  }
}
