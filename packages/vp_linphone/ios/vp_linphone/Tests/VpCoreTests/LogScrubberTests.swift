import XCTest

@testable import VpCore

// Every case of the Kotlin LogScrubberTest and the Dart shared table, then
// what only iOS logs. ACMA fictional numbers only.
final class LogScrubberTests: XCTestCase {
  private let password = "testpasswordtestpassword"

  /// A made-up token: a real one's length, nothing for the secret scan to flag.
  private let token = String(repeating: "deadbeef", count: 8)

  private func scrub(_ line: String) -> String { LogScrubber().scrub(line) }
  private func scrubKnown(_ line: String) -> String { LogScrubber(secrets: [password]).scrub(line) }

  // MARK: The shared table

  func testTheTableSharedWithDart() throws {
    let source = try String(contentsOf: Repo.file("packages/vp_linphone/test/shared_scrub_cases.dart"), encoding: .utf8)
    let cases = try DartCases.parse(source)
    XCTAssertGreaterThanOrEqual(cases.count, 25)
    let s = LogScrubber()
    for (input, expected) in cases {
      XCTAssertEqual(s.scrub(input), expected)
      XCTAssertEqual(s.scrub(expected), expected, "idempotent")
    }
  }

  // MARK: The Kotlin tests

  func testAuthorizationHeaderValueIsRemoved() {
    let line =
      #"Authorization: Digest username="app-abcde12345", realm="democo.sip.voiceplatform.com.au", "#
      + #"nonce="5f2c1a", uri="sip:democo.sip.voiceplatform.com.au", response="6629fae49393a05397450978507c4ef1""#
    XCTAssertEqual(scrubKnown(line), "Authorization: [scrubbed]")
  }

  func testProxyAuthorizationInsideAMultiLineMessage() {
    let out = scrubKnown(
      "INVITE sip:204@democo.sip.voiceplatform.com.au SIP/2.0\r\n"
        + "Proxy-Authorization: Digest username=\"app-abcde12345\", response=\"0a4f113eab\"\r\n"
        + "Max-Forwards: 70\r\n")
    XCTAssertEqual(
      out,
      "INVITE sip:204@democo.sip.voiceplatform.com.au SIP/2.0\r\n"
        + "Proxy-Authorization: [scrubbed]\r\nMax-Forwards: 70\r\n")
  }

  func testDigestParametersOutsideAuthorization() {
    XCTAssertEqual(
      scrubKnown(#"challenge: nonce="abc123def", opaque="xyz", cnonce=a1b2c3"#),
      "challenge: nonce=[scrubbed], opaque=[scrubbed], cnonce=[scrubbed]")
  }

  func testKnownPasswordAnywhere() {
    XCTAssertEqual(
      scrubKnown("auth info for app-abcde12345 with \(password) set"), "auth info for app-abcde12345 with [scrubbed] set")
  }

  func testPasswordKeyValuePairs() {
    XCTAssertEqual(scrub("password=hunter2hunter next"), "password=[scrubbed] next")
    XCTAssertEqual(scrub(#"passwd: "q w e""#), "passwd: [scrubbed]")
    XCTAssertEqual(scrub("ha1 = 5ebe2294ecd0e0f08eab7690d2a6ee69;"), "ha1 = [scrubbed];")
  }

  func testPushTokenAndBearer() {
    XCTAssertEqual(
      scrub("Contact: <sip:app-x@192.0.2.10;transport=tls;pn-provider=fcm;pn-prid=dXk3:APA91bH-x_y;pn-param=voiceplatform-app>"),
      "Contact: <sip:app-x@192.0.2.10;transport=tls;pn-provider=fcm;pn-prid=[scrubbed];pn-param=voiceplatform-app>")
    XCTAssertEqual(scrub("Authorisation Bearer abc.def-ghi_jkl ok"), "Authorisation Bearer [scrubbed] ok")
  }

  func testFullPhoneNumbersAreRemoved() {
    XCTAssertEqual(
      scrub("From: <sip:+61491570737@democo.sip.voiceplatform.com.au>"), "From: <sip:[n]@democo.sip.voiceplatform.com.au>")
    XCTAssertEqual(scrub("dial 0491 570 737 now"), "dial [n] now")
    XCTAssertEqual(scrub("dial 0491-570-737 now"), "dial [n] now")
    XCTAssertEqual(scrub("dial (03) 5550 1201 now"), "dial ([n] now")
    XCTAssertEqual(scrub("a 0355501201 b 61355501201"), "a [n] b [n]")
  }

  func testShortNumbersAndAddressesSurvive() {
    for line in ["ext 204 port 5061 ip 192.0.2.20 code 486", "sip:204@democo.sip.voiceplatform.com.au"] {
      XCTAssertEqual(scrub(line), line)
    }
  }

  func testEmailsGoButSipUrisStay() {
    XCTAssertEqual(scrub("user ava.nguyen@example.com signed in"), "user [email] signed in")
    XCTAssertEqual(scrub("<sip:app-abc@democo.sip.voiceplatform.com.au>"), "<sip:app-abc@democo.sip.voiceplatform.com.au>")
  }

  func testAuthenticationInfoParameters() {
    XCTAssertEqual(
      scrub(#"Authentication-Info: nextnonce="47364c23432d2e", qop=auth, rspauth="6629fae4", cnonce="0a4f""#),
      "Authentication-Info: nextnonce=[scrubbed], qop=auth, rspauth=[scrubbed], cnonce=[scrubbed]")
  }

  func testJsonStyleKeys() {
    XCTAssertEqual(scrub(#"{"password":"hunter2hunter","user":"ava"}"#), #"{"password":[scrubbed],"user":"ava"}"#)
    XCTAssertEqual(scrub(#"{"token": "abc.def"}"#), #"{"token": [scrubbed]}"#)
    XCTAssertEqual(scrub("{password: hunter2hunter}"), "{password: [scrubbed]}")
    XCTAssertEqual(scrub(#"{"access_token":abcdef}"#), #"{"access_token":[scrubbed]}"#)
    XCTAssertEqual(scrub("pass=hunter2hunter&u=1"), "pass=[scrubbed]&u=1")
    // Two push tokens in one contact go together. Another key's value ends there.
    XCTAssertEqual(scrub("<sip:a@x;pn-prid=one:remote&two:voip;pn-param=p>"), "<sip:a@x;pn-prid=[scrubbed];pn-param=p>")
    XCTAssertEqual(scrub("prid=one&u=1"), "prid=[scrubbed]&u=1")
  }

  func testNumbersWithDotsAndSlashes() {
    XCTAssertEqual(scrub("dial 0491.570.737 now"), "dial [n] now")
    XCTAssertEqual(scrub("dial 03/5550/1201 now"), "dial [n] now")
    XCTAssertEqual(scrub("dial +61.3.5550.1201 now"), "dial [n] now")
    XCTAssertEqual(scrub("via 192.0.2.20:5061"), "via 192.0.2.20:5061")
  }

  func testClearSecretsForgetsThePassword() {
    let s = LogScrubber(secrets: [password])
    s.clearSecrets()
    XCTAssertEqual(s.scrub("with \(password) set"), "with \(password) set")
    // Still caught by the rules when it appears as a key/value pair.
    XCTAssertEqual(s.scrub("password=\(password)"), "password=[scrubbed]")
  }

  func testScrubbingIsIdempotent() {
    let once = scrubKnown("Authorization: Digest response=\"x\" from 0491 570 737 \(password)")
    XCTAssertEqual(scrubKnown(once), once)
  }

  func testSdesKeysInTheSdpAreRemoved() {
    let a = String(repeating: "FAKE", count: 10)
    let b = String(repeating: "TEST", count: 10)
    let c = String(repeating: "sdes", count: 10)
    XCTAssertEqual(
      scrub(
        "m=audio 49170 RTP/SAVP 0\r\n"
          + "a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:\(a)|2^20|1:32\r\n"
          + "a=crypto:2 AES_CM_128_HMAC_SHA1_32 INLINE:\(b);inline:\(c)\r\n"
          + "a=rtpmap:0 PCMU/8000\r\n"),
      "m=audio 49170 RTP/SAVP 0\r\n"
        + "a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:[scrubbed]\r\n"
        + "a=crypto:2 AES_CM_128_HMAC_SHA1_32 inline:[scrubbed];inline:[scrubbed]\r\n"
        + "a=rtpmap:0 PCMU/8000\r\n")
  }

  // MARK: Secrets

  func testSecretsAreExactAndLongestFirst() {
    let s = LogScrubber(secrets: ["abcd", "abcdefgh", "a.c*", "abc"])
    XCTAssertEqual(s.scrub("x abcdefgh y"), "x [scrubbed] y")
    XCTAssertEqual(s.scrub("a.c* aXcc"), "[scrubbed] aXcc", "not read as a pattern")
    XCTAssertEqual(s.scrub("abc"), "abc", "under 4 characters is too common to remove")
    s.addSecret(nil)
    s.addSecret("later-secret")
    XCTAssertEqual(s.scrub("later-secret"), "[scrubbed]")
  }

  func testASecretNextToACombiningMarkOrCrLfIsStillRemoved() {
    let s = LogScrubber(secrets: ["hunter\r", password])
    XCTAssertEqual(s.scrub("\(password)\u{301}"), "[scrubbed]\u{301}")
    XCTAssertEqual(s.scrub("hunter\r\n"), "[scrubbed]\n")
  }

  func testARegisteredSecretGoesHoweverItIsEncoded() throws {
    // Every character that some encoder changes, and one outside ASCII.
    let secret = #"p&ss w0rd/+"é\ü😀'=~"#
    let s = LogScrubber(secrets: [secret])
    let inJson = String(decoding: try JSONSerialization.data(withJSONObject: [secret]), as: UTF8.self)
    let json = String(inJson.dropFirst(2).dropLast(2))
    let json2 = String(decoding: try JSONSerialization.data(withJSONObject: [json]), as: UTF8.self)
    XCTAssertNotEqual(json, secret)
    let strict = try XCTUnwrap(secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
    for shown in [
      secret, json, String(json2.dropFirst(2).dropLast(2)),
      strict, strict.lowercased().replacingOccurrences(of: "%20", with: "+"),
      try XCTUnwrap(secret.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed)),
      try XCTUnwrap(secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)),
      #"p\u0026ss w0rd\/+\"\u00e9\\\u00FC\ud83d\uDE00\u0027=~"#,
    ] {
      XCTAssertEqual(s.scrub("a <\(shown)> b"), "a <[scrubbed]> b", shown)
    }
    XCTAssertEqual(s.scrub("p&ss w0rd"), "p&ss w0rd", "only the whole of it")
  }

  func testARegisteredSecretGoesInBase64WhereverItStarts() {
    // Every length and every place in a group of three, "+" and "/" included.
    for secret in ["abcd", "hunter2", "hunter22", "hunter2?>~?>~", password] {
      let s = LogScrubber(secrets: [secret])
      for before in ["", "a", "ab", "abc", "user:"] {
        for after in ["", "z", "zz", "zzz"] {
          let base64 = Data((before + secret + after).utf8).base64EncodedString()
          let urlSafe = base64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
          let escaped = base64.replacingOccurrences(of: "/", with: #"\/"#)
          let percent = base64.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
          for shown in [base64, urlSafe, escaped, percent] {
            let out = s.scrub("a <\(shown)> b")
            XCTAssertTrue(out.contains("[scrubbed]"), "\(before)|\(secret)|\(after): \(shown)")
            // What is left holds no more than what was around the secret.
            let around = (before.utf8.count * 8 + 5) / 6 + (after.utf8.count * 8 + 5) / 6
            XCTAssertLessThanOrEqual(out.count - "a <[scrubbed]> b".count, around + "%3D%3D".count, out)
            if before.isEmpty && after.isEmpty { XCTAssertEqual(out, "a <[scrubbed]> b") }
          }
        }
      }
    }
  }

  func testTheSameSecretTwiceIsKeptOnceAndSpellingsAreTheirOwn() {
    let s = LogScrubber(secrets: ["caf\u{E9}-1", "caf\u{E9}-1", "cafe\u{301}-1"])
    XCTAssertEqual(s.scrub("caf\u{E9}-1 cafe\u{301}-1"), "[scrubbed] [scrubbed]")
  }

  func testATokenAfterBearerGoesUnderAKeyToo() {
    XCTAssertEqual(scrub("token: Bearer abc.def ok"), "token: [scrubbed] [scrubbed] ok")
  }

  // MARK: iOS

  func testApnsTokensGoWithOrWithoutAKey() {
    XCTAssertEqual(scrub("didUpdate pushCredentials \(token) for voIP"), "didUpdate pushCredentials [scrubbed] for voIP")
    XCTAssertEqual(scrub("device token: \(token)"), "device token: [scrubbed]")
    XCTAssertEqual(scrub("t\(token.uppercased())."), "t[scrubbed].")
    XCTAssertEqual(scrub("0x\(token)\(token)"), "0x[scrubbed]", "Apple says a token may get longer")
    // Printed as a Data, in groups of 8.
    let groups = Array(repeating: "deadbeef", count: 8).joined(separator: " ")
    XCTAssertEqual(scrub("<\(groups)>"), "<[scrubbed]>")
    XCTAssertEqual(scrub("{length = 32, bytes = 0x\(groups)}"), "{length = 32, bytes = 0x[scrubbed]}")
    // Shorter hex is an id or a checksum, and helps support.
    let md5 = String(repeating: "deadbeef", count: 4)
    XCTAssertEqual(scrub("call id \(md5)"), "call id \(md5)")
  }

  func testBothTokensInLiblinphonesContactGo() {
    XCTAssertEqual(
      scrub(
        "Contact: <sip:app-x@192.0.2.10;transport=tls;pn-provider=apns.dev;"
          + "pn-param=TEAMID.com.example.app.voip&remote;pn-prid=\(token):voip&\(token):remote>"),
      "Contact: <sip:app-x@192.0.2.10;transport=tls;pn-provider=apns.dev;"
        + "pn-param=TEAMID.com.example.app.voip&remote;pn-prid=[scrubbed]>")
  }

  func testIosLogLines() {
    XCTAssertEqual(scrub("CXHandle(type: .phoneNumber, value: \"+61491570737\")"), "CXHandle(type: .phoneNumber, value: \"[n]\")")
    XCTAssertEqual(scrub("tel:0491570737 <tel:+61355501201>"), "tel:[n] <tel:[n]>")
    XCTAssertEqual(
      scrub("Error Domain=com.apple.CallKit.error.requesttransaction Code=4 \"(null)\""),
      "Error Domain=com.apple.CallKit.error.requesttransaction Code=4 \"(null)\"")
    XCTAssertEqual(
      scrub("[AnyHashable(\"token\"): \"abc.def\", AnyHashable(\"password\"): hunter2]"),
      "[AnyHashable(\"token\"): \"abc.def\", AnyHashable(\"password\"): hunter2]",
      "not covered: never log a push payload")
    let route = "AVAudioSession route changed: BluetoothHFP -> Speaker, 48000 Hz, 0.02 s"
    XCTAssertEqual(scrub(route), route)
  }

  // MARK: The same as Dart, whatever the regex engine does by itself

  func testUnicodeDigitsAndLettersFollowDart() {
    XCTAssertEqual(scrub("٠١٢٣٤٥٦٧٨٩"), "٠١٢٣٤٥٦٧٨٩")
    // A letter outside ASCII is not part of the word, so the key still counts.
    XCTAssertEqual(scrub("épassword=hunter2hunter"), "épassword=[scrubbed]")
    XCTAssertEqual(scrub("password=hunter2\u{A0}next"), "password=[scrubbed]\u{A0}next")
    XCTAssertEqual(scrub("mypassword=ok my_token=ok"), "mypassword=ok my_token=ok")
  }

  func testOnlyDottedIpv4IsKept() {
    for kept in ["10.10.10.10", "255.255.255.255", "192.0.2.1"] { XCTAssertEqual(scrub(kept), kept) }
    for number in ["256.100.100.1", "1.2.3.4.5.6", "192.0.2.010", "192-0-2-20", "+192.0.2.20", "192.0.2.20 5061"] {
      XCTAssertEqual(scrub(number), "[n]", number)
    }
    XCTAssertEqual(scrub("12345 12  3"), "[n]")
    XCTAssertEqual(scrub("12345   6"), "[n]")
    XCTAssertEqual(scrub("12345    6"), "12345    6")
    XCTAssertEqual(scrub("+ +12345 x+123456"), "+ +12345 x[n]")
    XCTAssertEqual(scrub("123456. "), "[n]. ")
  }

  func testAVeryLongSecretDoesNotGetThrough() {
    // The regex engine finds nothing, silently, when it runs out of room.
    let long = String(repeating: "Zz9x", count: 500_000)
    XCTAssertEqual(scrub("password=\(long) next"), "password=[scrubbed] next")
    XCTAssertEqual(scrub("password=\"\(long)\" next"), "password=[scrubbed] next")
    XCTAssertEqual(scrub("nonce=\(long), pn-prid=\(long);"), "nonce=[scrubbed], pn-prid=[scrubbed];")
    XCTAssertEqual(scrub("inline:\(long) Bearer \(long)"), "inline:[scrubbed] Bearer [scrubbed]")
    XCTAssertEqual(scrub("Authorization: \(long)\r\n"), "Authorization: [scrubbed]\r\n")
    let letters = String(repeating: "a", count: 2_000_000)
    XCTAssertEqual(scrub("a\(long)@example.\(letters) password=x"), "[email] password=[scrubbed]")
    XCTAssertEqual(scrub("a\(long)@example.com password=x"), "[email] password=[scrubbed]")
    XCTAssertEqual(scrub(String(repeating: "7", count: 2_000_000) + " x"), "[scrubbed] x")
    XCTAssertEqual(scrub(String(repeating: "7 ", count: 1_000_000) + "x"), "[n] x")
  }
}

/// 200 KB of what each rule could get stuck on, in under a second. By the
/// processor's time, as the machine may be busy with something else.
final class LogScrubberSpeedTests: XCTestCase {
  func testHostileInput() {
    let secrets = [#"aaaaaaaaaaaaaaaaaaaaaaaaaaaab"#, #"\\\\"quote"#, String(repeating: "deadbeef", count: 8)]
    let s = LogScrubber(secrets: secrets)
    var rising = ""
    var depth = 1
    while rising.utf8.count < 200_000 {
      rising += "pwd=" + String(repeating: "\\", count: depth) + "\""
      depth += 1
    }
    let units = [
      "a", "7", "7 ", "7,", "7%20", "7\u{A0}", "7\u{2011}", "7.7.7.7,", "1.2.3.", "%", "%2", "%E2", "\u{2011}", "+",
      "\"", "\\", "\\\"", " ", "[", "@", "a@", "a@a.", "a.", "-", "\r\n", "\u{A0}",
      "password=", "password=\"", "password=\"\\", "password=\\\"", "password=\"\\\"", "password=\\\\\"",
      "password=\\\"a\\\\\\\"", "password=\"\n", "password ", "password\\", "password\\\"", "password:\n",
      "prid [", "prid [a", "prid  ", "nonce=", "nonce=\"", "nonce = ", "pass=nonce=", "token=\"nonce=\"",
      "Bearer ", "Bearer a", "Authorization", "Authorization:", "Authorization  ", "inline:", "inline:a",
      "deadbeef", "deadbeef ", "deadbeefg", "YWFh", "sip:a", "é", "😀",
    ]
    var texts = units.map { String(repeating: $0, count: 200_000 / $0.utf8.count) }
    texts.append(rising)
    texts += ["password=\"", "password=\\\"", "prid [", "nonce=\"", "a@"].map { $0 + String(repeating: "\\\"a", count: 66_000) }
    for text in texts {
      let began = clock()
      _ = s.scrub(text)
      let seconds = Double(clock() - began) / Double(CLOCKS_PER_SEC)
      XCTAssertLessThan(seconds, 1, "\(text.prefix(24).debugDescription)")
    }
  }
}

/// Reads the `(input, output)` string pairs out of shared_scrub_cases.dart, so
/// the table isn't copied. Knows only what that file uses: single-quoted
/// strings, side by side ones joined, and simple escapes.
private enum DartCases {
  struct Unreadable: Error {}

  static func parse(_ source: String) throws -> [(String, String)] {
    guard let list = source.range(of: "sharedScrubCases = <(String, String)>[") else { throw Unreadable() }
    var fields: [String] = []
    var joined: String?
    var cases: [(String, String)] = []
    var rest = Array(source[list.upperBound...].unicodeScalars)[...]
    while let c = rest.popFirst() {
      switch c {
      case "'":
        joined = (joined ?? "") + (try string(&rest))
      case ",", ")":
        if let field = joined { fields.append(field) }
        joined = nil
        if c == ")" {
          guard fields.count == 2 else { throw Unreadable() }
          cases.append((fields[0], fields[1]))
          fields = []
        }
      case "]": return cases
      case "(", " ", "\n": break
      // A comment, to the end of its line.
      case "/": while let c = rest.popFirst(), c != "\n" {}
      default: throw Unreadable()
      }
    }
    throw Unreadable()
  }

  private static func string(_ rest: inout ArraySlice<Unicode.Scalar>) throws -> String {
    var out = String.UnicodeScalarView()
    while let c = rest.popFirst() {
      switch c {
      case "'": return String(out)
      case "$": throw Unreadable()
      case "\\":
        switch rest.popFirst() {
        case "r": out.append("\r")
        case "n": out.append("\n")
        case "'": out.append("'")
        case "\\": out.append("\\")
        default: throw Unreadable()
        }
      default: out.append(c)
      }
    }
    throw Unreadable()
  }
}
