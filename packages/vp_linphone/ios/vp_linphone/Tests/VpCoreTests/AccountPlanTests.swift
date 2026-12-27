import XCTest

@testable import VpCore

/// AccountSetupTest.kt's pure parts. Example names only.
final class AccountPlanTests: XCTestCase {

  // What POST /devices/me/sip-credentials returns, in shape.
  private static let user = "app-abcde12345"
  private static let domain = "democo.sip.example.com"
  private static let proxy = "sip:edge.example.com:5061;transport=tls"
  // Made up: a team id and a 32-byte token in hex.
  private static let apnsParam = "TEAMID1234.au.com.voiceplatform.app.voip"
  private static let apnsToken = String(repeating: "0a1b2c3d", count: 8)

  private func plan(
    user: String = user, domain: String = domain, proxy: String = proxy, name: String = "Ava Nguyen",
    provider: String? = nil, prid: String? = nil, param: String? = nil
  ) throws -> AccountPlan {
    try AccountPlan(
      authUsername: user, sipDomain: domain, outboundProxy: proxy, displayName: name,
      pushProvider: provider, pushPrid: prid, pushParam: param)
  }

  /// Records what the engine would set on liblinphone's AccountParams, in order.
  private final class FakeParams: AccountPlanParams {
    var calls: [String] = []
    var contact = [AccountPlan.ContactUriParameter(key: "pn-prid", value: "old")]
    func setIdentity(uri: String, displayName: String) { calls.append("identity \(uri) \(displayName)") }
    func setServer(uri: String) { calls.append("server \(uri)") }
    func setOutboundProxyEnabled(_ enabled: Bool) { calls.append("outboundProxy \(enabled)") }
    func setContactUriParameters(_ parameters: [AccountPlan.ContactUriParameter]) { contact = parameters }
  }

  func testRegisterGoesToTheOutboundProxyNotTheTenantDomain() throws {
    let p = try plan()
    XCTAssertEqual(p.server, "sip:edge.example.com:5061;transport=tls")
    XCTAssertFalse(p.server.contains(Self.domain), "never the tenant domain, which has no DNS")
    // And the proxy is the route for every other request (calls, SUBSCRIBE).
    XCTAssertEqual(p.route, p.server)
    XCTAssertEqual(p.identity, "sip:app-abcde12345@democo.sip.example.com")
    XCTAssertEqual(p.tlsHost, "edge.example.com")
  }

  func testTheServerIsSetBeforeTheOutboundProxyIsEnabled() throws {
    // liblinphone refuses to enable the outbound proxy without a server address.
    let params = FakeParams()
    try plan().apply(to: params)
    XCTAssertEqual(
      params.calls,
      [
        "identity sip:app-abcde12345@democo.sip.example.com Ava Nguyen",
        "server sip:edge.example.com:5061;transport=tls",
        "outboundProxy true",
      ])
    XCTAssertEqual(params.contact, [], "no push clears an earlier token")
  }

  func testTheProxyIsAlwaysPlainSipOverTls() throws {
    let cases = [
      "sip:edge.example.com:5061;transport=tls": "sip:edge.example.com:5061;transport=tls",
      "sip:edge.example.com:5061": "sip:edge.example.com:5061;transport=tls",
      "sip:edge.example.com;transport=tcp": "sip:edge.example.com;transport=tls",
      "sips:edge.example.com:5061": "sip:edge.example.com:5061;transport=tls",
      "<sip:edge.example.com:5061;transport=TLS;lr>": "sip:edge.example.com:5061;transport=tls",
      "  sip:edge.example.com  ": "sip:edge.example.com;transport=tls",
      "sip:someone@edge.example.com": "sip:edge.example.com;transport=tls",
      "sip:[2001:db8::1]:5061;transport=tls": "sip:[2001:db8::1]:5061;transport=tls",
    ]
    for (given, server) in cases { XCTAssertEqual(try plan(proxy: given).server, server, given) }
    XCTAssertEqual(try plan(proxy: "sip:[2001:db8::1]:5061").tlsHost, "2001:db8::1")
  }

  private func assertRefused(
    _ message: String, _ make: @autoclosure () throws -> AccountPlan, _ note: String = "", line: UInt = #line
  ) {
    XCTAssertThrowsError(try make(), note, line: line) {
      XCTAssertEqual($0 as? VpEngineError, .invalidState(message), note, line: line)
    }
  }

  func testAnUnusableAccountIsRefusedNotSentToTheDomain() {
    for bad in [
      "", "edge.example.com", "http://edge.example.com", "sip:", "sip:edge.example.com:0",
      "sip:edge.example.com:70000", "sip:edge example.com",
    ] {
      assertRefused("Bad SIP account: outbound proxy", try plan(proxy: bad), bad)
    }
    assertRefused("Bad SIP account: username", try plan(user: ""))
    assertRefused("Bad SIP account: username", try plan(user: "a@b"))
    assertRefused("Bad SIP account: domain", try plan(domain: ""))
    assertRefused("Bad SIP account: domain", try plan(domain: "dom ain"))
  }

  /// None of these may reach a header, whichever field they arrive in.
  private let injections = [
    "x\r\nVia: evil", "x\n", "\nx", "x\r", "x;lr", "x>", "<x", "x\"", "x y", "x\0", "x\t", "x?a=b", "x%0d%0a",
    "x,\r\n<sip:evil.example.com>",
    // Equal to K for a Swift Character, but not ASCII.
    "\u{212A}", "x\u{301}",
  ]

  func testValuesThatCouldAddSipSyntaxAreRefused() {
    for bad in injections {
      assertRefused("Bad SIP account: username", try plan(user: bad), bad)
      assertRefused("Bad SIP account: domain", try plan(domain: bad), bad)
      assertRefused(
        "Bad push parameter: pn-provider", try plan(provider: bad, prid: "t", param: "p"), bad)
      assertRefused("Bad push parameter: pn-prid", try plan(provider: "apns", prid: bad, param: "p"), bad)
      assertRefused("Bad push parameter: pn-param", try plan(provider: "apns", prid: "t", param: bad), bad)
    }
    for bad in ["sip:edge.example.com\r\nVia: evil", "sip:edge.example.com;a\r\nb", "sip:e\u{301}dge.example.com"] {
      assertRefused("Bad SIP account: outbound proxy", try plan(proxy: bad), bad)
    }
  }

  func testLineBreaksInTheDisplayNameBecomeSpaces() throws {
    XCTAssertEqual(try plan(name: "Ava\r\nVia: evil\0").displayName, "Ava  Via: evil")
    // Quoting is liblinphone's; joiners are part of names in some scripts.
    XCTAssertEqual(try plan(name: "Ava \"AJ\" Nguyen").displayName, "Ava \"AJ\" Nguyen")
    let joined = "\u{0DC1}\u{0DCA}\u{200D}\u{0DBB}\u{0DD3}"
    XCTAssertEqual(try plan(name: joined).displayName, joined)
  }

  func testApnsParametersGoOnTheContact() throws {
    let params = FakeParams()
    try plan(provider: "apns", prid: Self.apnsToken, param: Self.apnsParam).apply(to: params)
    XCTAssertEqual(
      params.contact,
      [
        .init(key: "pn-provider", value: "apns"),
        .init(key: "pn-prid", value: "0a1b2c3d0a1b2c3d0a1b2c3d0a1b2c3d0a1b2c3d0a1b2c3d0a1b2c3d0a1b2c3d"),
        .init(key: "pn-param", value: "TEAMID1234.au.com.voiceplatform.app.voip"),
      ])
  }

  func testFcmParametersStillFit() throws {
    let p = try plan(provider: "fcm", prid: "dXk3:APA91bH-x_y", param: "voiceplatform-app")
    XCTAssertEqual(p.contactUriParameters.map(\.value), ["fcm", "dXk3:APA91bH-x_y", "voiceplatform-app"])
  }

  func testNoContactParametersUnlessAllThreeAreThere() throws {
    let all: [String?] = ["apns", Self.apnsToken, Self.apnsParam]
    XCTAssertEqual(try plan().contactUriParameters, [])
    for missing in 0..<3 {
      for absent in [nil, ""] as [String?] {
        var v = all
        v[missing] = absent
        XCTAssertEqual(try plan(provider: v[0], prid: v[1], param: v[2]).contactUriParameters, [])
      }
    }
  }

  func testARefusalNeverRepeatsTheValue() {
    XCTAssertThrowsError(try AccountPlan.pushParameters(provider: "apns", prid: "topsecret;", param: "p")) {
      XCTAssertFalse("\($0)".contains("topsecret"))
    }
  }

  func testWithPushTheApisExpiryIsSentAsIs() {
    // The contract: 30 days with a pushParam, 7 days otherwise.
    for s in [2_592_000, 604_800, 600, 86_400, 60] {
      XCTAssertEqual(AccountPlan.expires(Int64(s), withPush: true), s)
    }
  }

  func testExpiriesOutsideTheRangeAreClamped() {
    XCTAssertEqual(AccountPlan.expires(2_592_001, withPush: true), 2_592_000)
    XCTAssertEqual(AccountPlan.expires(.max, withPush: true), 2_592_000)
    for push in [true, false] {
      for s: Int64 in [30, 0, -1, .min] { XCTAssertEqual(AccountPlan.expires(s, withPush: push), 60) }
    }
  }

  func testWithoutPushTheContactIsKeptForMinutes() {
    for s: Int64 in [2_592_000, 604_800, .max] { XCTAssertEqual(AccountPlan.expires(s, withPush: false), 600) }
    XCTAssertEqual(AccountPlan.expires(300, withPush: false), 300)
  }

  /// belle-sip: `int delay = obtained_expires * weight`, in ms. Its own 90 per
  /// cent of 30 days doesn't fit, and then it never refreshes.
  func testTheWaitForTheRefreshFitsACInt() {
    XCTAssertGreaterThan(AccountPlan.maxExpires * 900, Int(Int32.max), "why it isn't left at 90")
    XCTAssertLessThan(AccountPlan.maxExpires * AccountPlan.refreshPercent * 10, Int(Int32.max))
    XCTAssertGreaterThanOrEqual(AccountPlan.refreshPercent, 50)
  }

  func testAnApnsTokenIs64To200HexCharacters() {
    func hex(_ n: Int) -> String { String(String(repeating: "0a1B2c3D", count: 30).prefix(n)) }
    for n in [64, 65, 160, 200] { XCTAssertTrue(AccountPlan.isApnsToken(hex(n)), "\(n)") }
    for n in [0, 1, 63, 201] { XCTAssertFalse(AccountPlan.isApnsToken(hex(n)), "\(n)") }
    XCTAssertFalse(AccountPlan.isApnsToken(hex(63) + "g"))
    XCTAssertFalse(AccountPlan.isApnsToken(hex(63) + "\u{0661}"), "a digit, but not hex")
  }

  /// Refused for its token, a REGISTER would leave the user no calls at all.
  func testATokenThePlatformWouldRefuseMeansNoPushNotNoAccount() throws {
    for bad in ["ab12", String(repeating: "a", count: 63), String(repeating: "a", count: 201), String(repeating: "g", count: 64)] {
      XCTAssertEqual(try plan(provider: "apns", prid: bad, param: Self.apnsParam).contactUriParameters, [], bad)
    }
  }

  // Every POST /devices/me/sip-credentials rotates the password: the new
  // account must be kept for push wakes even when the register fails.
  func testTheAccountIsKeptBeforeTheRegisterAndStaysKeptWhenItFails() {
    var steps: [String] = []
    XCTAssertThrowsError(
      try AccountPlan.keepThenRegister(
        keep: { steps.append("keep new password") },
        onKeepFailed: { _ in steps.append("keep failed") },
        register: {
          steps.append("register")
          throw VpEngineError.invalidState("Engine not started")
        })
    ) { XCTAssertEqual($0 as? VpEngineError, .invalidState("Engine not started")) }
    XCTAssertEqual(steps, ["keep new password", "register"])
  }

  func testAKeepThatFailsIsReportedAndTheRegisterStillRuns() throws {
    struct NoKeychain: Error {}
    var steps: [String] = []
    let r = try AccountPlan.keepThenRegister(
      keep: { throw NoKeychain() },
      onKeepFailed: { steps.append("reported \(type(of: $0))") },
      register: {
        steps.append("register")
        return 42
      })
    XCTAssertEqual(r, 42)
    XCTAssertEqual(steps, ["reported NoKeychain", "register"])
  }
}
