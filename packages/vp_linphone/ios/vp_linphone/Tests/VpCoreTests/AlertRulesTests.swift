import XCTest

@testable import VpCore

private let deviceA = "0b7a5d0e-6c1f-4f3e-9a57-2f6f0f6b1a01"
private let deviceB = "0b7a5d0e-6c1f-4f3e-9a57-2f6f0f6b1a02"
private let instanceA = "urn:uuid:\(deviceA)"

private func push(_ type: Any?, id: Any? = "p1", more: [AnyHashable: Any] = [:]) -> [AnyHashable: Any] {
  var info: [AnyHashable: Any] = ["aps": ["alert": ["title": "x"]]]
  info["type"] = type
  info["pushId"] = id
  return info.merging(more) { $1 }
}

final class AlertNoticeTests: XCTestCase {
  func testTheFourTypes() {
    XCTAssertEqual(AlertNotice(userInfo: push("voicemail")), AlertNotice(type: .voicemail, pushId: "p1"))
    XCTAssertEqual(AlertNotice(userInfo: push("message")), AlertNotice(type: .message, pushId: "p1"))
    XCTAssertEqual(AlertNotice(userInfo: push("signed_out")), AlertNotice(type: .signedOut, pushId: "p1"))
    XCTAssertEqual(AlertNotice(userInfo: push("config")), AlertNotice(type: .config, pushId: "p1"))
  }

  /// Calls belong to PushKit; one that came here by mistake must not act.
  func testCallTypesAreNotAlerts() {
    XCTAssertNil(AlertNotice(userInfo: push("incoming_call")))
    XCTAssertNil(AlertNotice(userInfo: push("call_cancelled")))
  }

  func testNotOurs() {
    XCTAssertNil(AlertNotice(userInfo: [:]))
    XCTAssertNil(AlertNotice(userInfo: ["aps": ["badge": 3]]))
    XCTAssertNil(AlertNotice(userInfo: push("something_new")))
    XCTAssertNil(AlertNotice(userInfo: push(7)))
    XCTAssertNil(AlertNotice(userInfo: push("voicemail", id: nil)))
    XCTAssertNil(AlertNotice(userInfo: push("voicemail", id: "  ")))
    XCTAssertNil(AlertNotice(userInfo: push("voicemail", id: 4)))
  }

  /// The contract's payloads, the badge missing too, and the shapes there were
  /// before: all the same to us, as nothing is read from `aps`.
  func testEveryShapeOfThePayload() {
    for type in AlertType.allCases {
      let words = ["loc-key": "push.\(type.rawValue)"]
      let shapes: [[AnyHashable: Any]] = [
        ["alert": words, "sound": "default", "badge": 3],
        ["alert": words, "sound": "default"],
        ["alert": words, "content-available": 1, "badge": 0],
        ["content-available": 1],
        ["alert": words, "mutable-content": 1],
        ["alert": ["title": "x"], "sound": "default", "badge": 3],
      ]
      for aps in shapes {
        var info: [AnyHashable: Any] = [
          "aps": aps, "type": type.rawValue, "pushId": "p1", "sentAt": "2026-12-22T01:02:03Z",
        ]
        if type == .signedOut { info["deviceId"] = deviceA }
        XCTAssertEqual(
          AlertNotice(userInfo: info),
          AlertNotice(
            type: type, pushId: "p1", sentAt: "2026-12-22T01:02:03Z",
            deviceId: type == .signedOut ? deviceA : nil))
      }
    }
  }

  func testSentAtAndDevice() {
    let n = AlertNotice(
      userInfo: push("signed_out", more: ["sentAt": "2026-12-22T01:02:03Z", "deviceId": deviceA.uppercased()]))
    XCTAssertEqual(n?.sentAt, "2026-12-22T01:02:03Z")
    XCTAssertEqual(n?.deviceId, deviceA)
    XCTAssertNil(AlertNotice(userInfo: push("voicemail", more: ["deviceId": deviceA]))?.deviceId)
  }
}

final class AlertRulesTests: XCTestCase {
  func testArrivalNeverOpensAScreen() {
    for type in AlertType.allCases {
      let a = AlertRules.arrived(push(type.rawValue), signedInInstance: instanceA)
      XCTAssertEqual(a.notice?.type, type)
      XCTAssertNil(a.destination)
    }
  }

  func testOnlySignOutKeepsTheAppAwake() {
    for type in AlertType.allCases {
      let a = AlertRules.arrived(push(type.rawValue), signedInInstance: nil)
      XCTAssertEqual(a.stayAwake > 0, type == .signedOut, type.rawValue)
      XCTAssertLessThan(a.stayAwake, 30)
    }
  }

  func testTapOpensTheRightPlace() {
    func opens(_ type: String) -> AlertDestination? {
      AlertRules.acted(push(type), tapped: true, signedInInstance: instanceA).destination
    }
    XCTAssertEqual(opens("voicemail"), .voicemail)
    XCTAssertEqual(opens("message"), .messages)
    XCTAssertNil(opens("signed_out"))
    XCTAssertNil(opens("config"))
    XCTAssertNil(opens("something_new"))
  }

  /// The tap may be the first the app hears of it, so it also fetches.
  func testTapAlsoHandsTheNoticeOver() {
    for type in AlertType.allCases {
      let a = AlertRules.acted(push(type.rawValue), tapped: true, signedInInstance: nil)
      XCTAssertEqual(a.notice?.type, type)
    }
  }

  func testDismissedIsNotATap() {
    XCTAssertEqual(AlertRules.acted(push("voicemail"), tapped: false, signedInInstance: nil), .ignore)
  }

  func testLateSignOutOfAnEarlierSignInIsIgnored() {
    let late = push("signed_out", more: ["deviceId": deviceB])
    XCTAssertEqual(AlertRules.arrived(late, signedInInstance: instanceA), .ignore)
    XCTAssertEqual(AlertRules.acted(late, tapped: true, signedInInstance: instanceA), .ignore)
  }

  func testSignOutOfThisDevice() {
    let ours = push("signed_out", more: ["deviceId": deviceA])
    XCTAssertEqual(AlertRules.arrived(ours, signedInInstance: instanceA).notice?.type, .signedOut)
    XCTAssertEqual(AlertRules.arrived(ours, signedInInstance: "urn:uuid:\(deviceA.uppercased())").notice?.type, .signedOut)
  }

  /// The phone forgets its account only for a push that names this device.
  func testOnlyOurOwnDeviceIdSignsOut() throws {
    func signsOut(_ device: String?, here: String?, type: String = "signed_out") throws -> Bool {
      let info = push(type, more: device.map { ["deviceId": $0] } ?? [:])
      return AlertRules.signsOut(try XCTUnwrap(AlertNotice(userInfo: info)), signedInInstance: here)
    }
    XCTAssertTrue(try signsOut(deviceA, here: instanceA))
    XCTAssertTrue(try signsOut(deviceA.uppercased(), here: instanceA), "a UUID, however it is written")
    XCTAssertFalse(try signsOut(deviceB, here: instanceA), "an earlier sign-in")
    XCTAssertFalse(try signsOut(nil, here: instanceA), "names nobody")
    XCTAssertFalse(try signsOut(deviceA, here: nil), "nobody here, or the keychain is still locked")
    XCTAssertFalse(try signsOut(nil, here: nil))
    XCTAssertFalse(try signsOut(deviceA, here: "not one"))
    for type in ["voicemail", "message", "config"] { XCTAssertFalse(try signsOut(deviceA, here: instanceA, type: type)) }
  }

  /// When either side is unknown the app still hears of it: it asks the server,
  /// which has the last word.
  func testSignOutWithADeviceUnknown() {
    XCTAssertNotNil(AlertRules.arrived(push("signed_out"), signedInInstance: instanceA).notice)
    XCTAssertNotNil(
      AlertRules.arrived(push("signed_out", more: ["deviceId": deviceB]), signedInInstance: nil).notice)
    XCTAssertNotNil(
      AlertRules.arrived(push("signed_out", more: ["deviceId": deviceB]), signedInInstance: "not one").notice)
  }

  func testAppOpenedHandsOverWhatIsStillShowing() {
    let sweep = AlertRules.appOpened(
      [
        AlertDelivered(id: "a", userInfo: push("voicemail", id: "p1")),
        AlertDelivered(id: "b", userInfo: push("something_new", id: "p2")),
        AlertDelivered(id: "c", userInfo: push("message", id: "p3")),
      ], signedInInstance: instanceA)
    XCTAssertEqual(sweep.notices.map(\.pushId), ["p1", "p3"])
    XCTAssertEqual(sweep.remove, ["a", "c"])
  }

  func testAppOpenedClearsALateSignOutAndDoesNotActOnIt() {
    let sweep = AlertRules.appOpened(
      [AlertDelivered(id: "a", userInfo: push("signed_out", more: ["deviceId": deviceB]))],
      signedInInstance: instanceA)
    XCTAssertEqual(sweep, AlertSweep(notices: [], remove: ["a"]))
  }

  func testSignOutLeavesOnlyItsOwnNotice() {
    let left = AlertRules.removeAfterSignOut([
      AlertDelivered(id: "a", userInfo: push("voicemail")),
      AlertDelivered(id: "b", userInfo: push("signed_out")),
      AlertDelivered(id: "c", userInfo: push("something_new")),
    ])
    XCTAssertEqual(left, ["a", "c"])
  }

  func testOneTapToldTwice() {
    var taps = AlertTaps()
    XCTAssertTrue(taps.isFirst("p1"))
    XCTAssertFalse(taps.isFirst("p1"))
    XCTAssertTrue(taps.isFirst("p2"))
  }

  func testBadgeIsTheTwoTabBadges() {
    XCTAssertEqual(AlertBadge.total(recents: 2, messages: 3, showsMessages: true), 5)
    XCTAssertEqual(AlertBadge.total(recents: 2, messages: 3, showsMessages: false), 2)
    XCTAssertEqual(AlertBadge.total(recents: 0, messages: 0, showsMessages: true), 0)
    XCTAssertEqual(AlertBadge.total(recents: -1, messages: 4, showsMessages: true), 4)
  }
}

final class AlertPermissionTests: XCTestCase {
  private func step(
    _ m: AlertPermission.Moment, _ s: AlertPermissionStatus, offered: Bool = false, callUp: Bool = false
  ) -> AlertPermission.Step {
    AlertPermission.step(at: m, status: s, offered: offered, callUp: callUp)
  }

  func testOfferedOnceOnTheTabsWithBadges() {
    XCTAssertEqual(step(.recents, .notAsked), .explain)
    XCTAssertEqual(step(.messages, .notAsked), .explain)
    XCTAssertEqual(step(.recents, .notAsked, offered: true), .nothing)
  }

  func testNeverOverACall() {
    XCTAssertEqual(step(.recents, .notAsked, callUp: true), .nothing)
  }

  func testTheSystemPromptOnlyAfterAYesToOurs() {
    for m in [AlertPermission.Moment.recents, .messages] {
      for s in [AlertPermissionStatus.notAsked, .refused, .allowed] {
        XCTAssertNotEqual(step(m, s), .systemPrompt)
      }
    }
    XCTAssertEqual(step(.turnOn, .notAsked, offered: true), .systemPrompt)
  }

  func testRefusedIsNotNaggedButMeLeadsToSettings() {
    XCTAssertEqual(step(.recents, .refused), .nothing)
    XCTAssertEqual(step(.turnOn, .refused), .openSettings)
    XCTAssertEqual(AlertPermission.meRow(.refused), .openSettings)
  }

  func testAllowedShowsNothing() {
    for m in [AlertPermission.Moment.recents, .messages, .turnOn] { XCTAssertEqual(step(m, .allowed), .nothing) }
    XCTAssertEqual(AlertPermission.meRow(.allowed), .hidden)
    XCTAssertEqual(AlertPermission.meRow(.notAsked), .turnOn)
  }
}
