import XCTest

@testable import VpCore

final class EngineRulesTests: XCTestCase {

  // MARK: Registration events

  private func event(
    _ s: LpRegistrationState, code: Int = 0, reason: LpReason = .none, open: Bool = true
  ) -> EngineRegistrationEvent? {
    EngineRegistration.event(s, code: code, reason: reason, phrase: nil, linkOpen: open)
  }

  func testRegistrationEvents() {
    XCTAssertEqual(event(.ok), EngineRegistrationEvent(.ok, sipCode: 200))
    XCTAssertEqual(event(.progress), EngineRegistrationEvent(.progress))
    XCTAssertEqual(event(.cleared), EngineRegistrationEvent(.cleared))
    XCTAssertNil(event(.refreshing), "still registered")
    XCTAssertEqual(
      event(.failed, code: 403), EngineRegistrationEvent(.failed, failure: .forbidden, sipCode: 403))
    XCTAssertEqual(event(.failed, reason: .ioError), EngineRegistrationEvent(.failed, failure: .network))
    XCTAssertEqual(event(.none), EngineRegistrationEvent(.none))
    XCTAssertNil(event(.none, open: false), "we closed the connection: nothing has failed")
  }

  private func current(
    account: Bool = true, _ s: LpRegistrationState, reachable: Bool = true, open: Bool = true,
    last: EngineRegistrationEvent? = nil
  ) -> EngineRegistrationEvent {
    EngineRegistration.current(hasAccount: account, state: s, reachable: reachable, linkOpen: open, last: last)
  }

  func testCurrentRegistration() {
    XCTAssertEqual(current(.ok), .ok)
    XCTAssertEqual(current(.refreshing), .ok)
    XCTAssertEqual(current(.ok, reachable: false), .offline, "FU47")
    XCTAssertEqual(current(account: false, .none, reachable: false), EngineRegistrationEvent(.none))
    XCTAssertEqual(current(.none), EngineRegistrationEvent(.progress), "about to register")
    XCTAssertEqual(current(.none, reachable: false, open: false, last: .ok), .ok, "a push still reaches it")
    XCTAssertEqual(current(.none, open: false), EngineRegistrationEvent(.progress))
  }

  func testWhichFailuresAreWorthAnotherTry() {
    XCTAssertTrue(EngineRegistration.canRetry(.network))
    XCTAssertTrue(EngineRegistration.canRetry(.timeout))
    XCTAssertFalse(EngineRegistration.canRetry(.badCredentials))
    XCTAssertFalse(EngineRegistration.canRetry(.forbidden))
  }

  // MARK: Audio

  private func audio(
    _ outputs: [VpAudioPort], _ inputs: [VpAudioPort] = [.builtInMic], receiver: Bool = true, active: Bool = true
  ) -> EngineAudioState {
    EngineAudio.state(outputs: outputs, inputs: inputs, hasReceiver: receiver, active: active)
  }

  func testAudioRoutes() {
    XCTAssertEqual(audio([.builtInReceiver]), .init(route: .earpiece, available: [.earpiece, .speaker]))
    XCTAssertEqual(audio([.builtInSpeaker]), .init(route: .speaker, available: [.earpiece, .speaker]))
    XCTAssertEqual(
      audio([.bluetoothHFP], [.builtInMic, .bluetoothHFP]),
      .init(route: .bluetooth, available: [.earpiece, .speaker, .bluetooth]))
    XCTAssertEqual(
      audio([.carAudio], [.builtInMic, .carAudio]), .init(route: .car, available: [.earpiece, .speaker, .car]))
    XCTAssertEqual(
      audio([.headphones], [.builtInMic]), .init(route: .wiredHeadset, available: [.speaker, .wiredHeadset]),
      "no receiver with headphones in, a microphone on them or not")
    XCTAssertEqual(audio([.builtInSpeaker], receiver: false), .init(route: .speaker, available: [.speaker]), "iPad")
  }

  func testBeforeTheSessionIsActiveTheSpeakerIsNotTheRoute() {
    XCTAssertEqual(audio([.builtInSpeaker], active: false).route, .earpiece)
    XCTAssertEqual(audio([.builtInSpeaker], [.headsetMic], active: false).route, .wiredHeadset)
    XCTAssertEqual(audio([.builtInSpeaker], receiver: false, active: false).route, .speaker)
    XCTAssertEqual(audio([], active: false).route, .earpiece)
  }

  func testPreferredInput() {
    let inputs: [VpAudioPort] = [.builtInMic, .bluetoothHFP, .carAudio]
    XCTAssertEqual(EngineAudio.input(for: .earpiece, among: inputs), 0)
    XCTAssertEqual(EngineAudio.input(for: .bluetooth, among: inputs), 1)
    XCTAssertEqual(EngineAudio.input(for: .car, among: inputs), 2)
    XCTAssertNil(EngineAudio.input(for: .wiredHeadset, among: inputs))
  }

  // MARK: Codecs

  /// What liblinphone 5.5.49 offered in the iPhone simulator, 22 December 2026
  /// (names only; the order here is not the point). An allow list: whatever an
  /// upgrade adds is off until it is named in Mapping.preferredCodecs.
  func testOnlyOurFourCodecsAreOnWhateverLiblinphoneOffers() {
    let offered =
      ["speex", "speex", "speex", "GSM", "BV16", "L16", "L16"] + Array(repeating: "mpeg4-generic", count: 5)
      + ["PCMU", "PCMA", "G722", "opus", "something-new"]
    let plan = Mapping.codecPlan(offered)
    XCTAssertEqual(plan.filter(\.enabled).map { offered[$0.index] }, ["opus", "G722", "PCMA", "PCMU"])
    XCTAssertEqual(plan.prefix(4).map(\.enabled), [true, true, true, true], "first, in our order")
    XCTAssertEqual(plan.map(\.index).sorted(), Array(offered.indices), "every one is set, on or off")
  }

  // MARK: The stored account

  private let record = EngineAccountRecord(
    authUsername: "app-1", password: "hunter-secret", domain: "democo.sip.example.com",
    outboundProxy: "sip:sip.example.com:5061;transport=tls", displayName: "Mia", expiresSeconds: 3600,
    instanceId: "urn:uuid:x", pushProvider: "apns", pushPrid: "aabbcc", pushParam: "p")

  func testTheTimeOfARefusalIsKeptWithTheAccount() throws {
    var refused = record
    refused.refusedAt = Date(timeIntervalSince1970: 1_800_000_000)
    XCTAssertEqual(EngineAccountRecord.decode(try refused.encoded()), refused)
    XCTAssertEqual(refused.withPushToken("ddeeff")?.refusedAt, refused.refusedAt, "a new token is no new password")
  }

  /// An older version kept none, and one that can't be read must not cost the account.
  func testAnAccountWithNoReadableRefusalIsStillTheAccount() throws {
    var kept = try XCTUnwrap(JSONSerialization.jsonObject(with: record.encoded()) as? [String: Any])
    XCTAssertNil(kept["refusedAt"])
    for odd in ["yesterday", NSNull(), [1]] as [Any] {
      kept["refusedAt"] = odd
      XCTAssertEqual(EngineAccountRecord.decode(try JSONSerialization.data(withJSONObject: kept)), record)
    }
  }

  func testTheAccountComesBackAsItWas() throws {
    XCTAssertEqual(EngineAccountRecord.decode(try record.encoded()), record)
    var plain = record
    plain.pushProvider = nil
    plain.pushPrid = nil
    plain.pushParam = nil
    XCTAssertEqual(EngineAccountRecord.decode(try plain.encoded()), plain)
    XCTAssertNil(EngineAccountRecord.decode(Data("{}".utf8)))
  }

  func testPrintingTheAccountNeverShowsASecret() {
    var reflected = ""
    dump(record, to: &reflected)
    let texts = ["\(record)", String(reflecting: record), "\([record])", "\(["a": record as Any])", reflected]
    for text in texts {
      XCTAssertFalse(text.contains("hunter-secret"), text)
      XCTAssertFalse(text.contains("aabbcc"), text)
    }
  }

  func testANewPushToken() {
    XCTAssertEqual(record.withPushToken("ddeeff")?.pushPrid, "ddeeff")
    XCTAssertNil(record.withPushToken("aabbcc"), "the same one")
    var plain = record
    plain.pushPrid = nil
    XCTAssertNil(plain.withPushToken("ddeeff"), "registered without push")
  }

  func testALabSessionsAccountHasNoPush() {
    let lab = record.withoutPush()
    XCTAssertEqual([lab.pushProvider, lab.pushPrid, lab.pushParam], [nil, nil, nil])
    XCTAssertEqual([lab.authUsername, lab.password, lab.instanceId], [record.authUsername, record.password, record.instanceId])
    XCTAssertNil(lab.withPushToken("ddeeff"), "a new token doesn't bring it back")
    XCTAssertTrue(EngineDialOnly("201").isOn)
    XCTAssertTrue(EngineDialOnly("").isOn, "a mistyped list too")
    XCTAssertFalse(EngineDialOnly.off.isOn)
  }

  // MARK: The build

  private let pem = "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----"

  func testTheTestCaIsForDebugBuildsOnly() throws {
    func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }
    XCTAssertNil(try EngineBuild.rootCaData(debug: false, testCa: b64(pem), bundled: "ROOTS"))
    XCTAssertNil(try EngineBuild.rootCaData(debug: true, testCa: nil, bundled: "ROOTS"))
    XCTAssertNil(try EngineBuild.rootCaData(debug: true, testCa: "", bundled: "ROOTS"))
    XCTAssertEqual(try EngineBuild.rootCaData(debug: true, testCa: b64(pem), bundled: "ROOTS\n"), "ROOTS\n\(pem)\n")
    XCTAssertEqual(try EngineBuild.rootCaData(debug: true, testCa: b64(pem + "\n"), bundled: nil), "\(pem)\n")
    for bad in ["%%%", b64("nonsense"), b64("\(pem)\nPRIVATE KEY")] {
      XCTAssertThrowsError(try EngineBuild.rootCaData(debug: true, testCa: bad, bundled: nil), bad)
    }
  }

  // MARK: The phone's dialler. Links are made and compared here, never opened (IOS-3).

  func testOnlyAnEmergencyNumberGetsADiallerLink() {
    for (number, link) in [
      ("000", "tel:000"), ("+61 000", "tel:000"), ("112", "tel:112"), ("1831 106", "tel:106"),
    ] {
      XCTAssertEqual(EngineDialler.emergencyLink(for: number)?.absoluteString, link, number)
    }
    for number in ["0355501234", "0001", "", "Mia", "*97"] {
      XCTAssertNil(EngineDialler.emergencyLink(for: number), number)
    }
  }

  func testAPhoneThatIsNotConnectedYetIsToldSo() {
    XCTAssertEqual(EngineSystemCallFailure.words(.notRegistered).title, "Not connected yet. Try again in a moment.")
  }

  func testAWaitingLinkGoesStale() {
    let since = Date(timeIntervalSince1970: 1_800_000_000)
    XCTAssertTrue(EngineDialler.isStillWanted(since: since, now: since.addingTimeInterval(9)))
    XCTAssertFalse(EngineDialler.isStillWanted(since: since, now: since.addingTimeInterval(11)))
    XCTAssertFalse(EngineDialler.isStillWanted(since: since, now: since.addingTimeInterval(-60)))
  }

  func testThePushEnvironment() {
    func profile(_ value: String) -> Data {
      Data([0x30, 0x82, 0xff]) + Data("<key>aps-environment</key>\n\t<string>\(value)</string>".utf8) + Data([0])
    }
    XCTAssertEqual(EngineBuild.pushEnvironment(profile: nil), "production", "TestFlight and the App Store")
    XCTAssertEqual(EngineBuild.pushEnvironment(profile: profile("development")), "sandbox")
    XCTAssertEqual(EngineBuild.pushEnvironment(profile: profile("production")), "production")
    XCTAssertEqual(EngineBuild.pushEnvironment(profile: Data("no push".utf8)), "production")
  }

  func testAnEarlierInstallsAccountIsRecognisedOnlyWhenUnlocked() {
    XCTAssertTrue(EngineBuild.isLeftover(marked: false, unlocked: true))
    XCTAssertFalse(EngineBuild.isLeftover(marked: false, unlocked: false))
    XCTAssertFalse(EngineBuild.isLeftover(marked: true, unlocked: true))
  }
}

@MainActor final class EngineInboxTests: XCTestCase {
  func testReadingANotice() {
    let info: [AnyHashable: Any] = [
      "aps": ["content-available": 1], "type": "voicemail", "pushId": "p1", "sentAt": "2026-12-22T01:00:00Z",
    ]
    XCTAssertEqual(
      EngineNotice(userInfo: info), EngineNotice(type: .voicemail, pushId: "p1", sentAt: "2026-12-22T01:00:00Z"))
    XCTAssertEqual(EngineNotice(userInfo: ["type": "signed_out", "pushId": "p2"])?.type, .signedOut)
    XCTAssertNil(EngineNotice(userInfo: ["type": "incoming_call", "pushId": "p3"]), "PushKit's only")
    XCTAssertNil(EngineNotice(userInfo: ["type": "voicemail"]))
    XCTAssertNil(EngineNotice(userInfo: ["type": "voicemail", "pushId": " "]))
    XCTAssertNil(EngineNotice(userInfo: ["aps": ["alert": "x"]]))
  }

  private func notice(_ n: Int) -> EngineNotice { EngineNotice(type: .message, pushId: "p\(n)", sentAt: nil) }

  func testNoticesWaitForTheAppOnceAndInOrder() {
    let box = EngineInbox()
    for n in 0..<25 where box.isNew(notice(n)) { box.keep(notice(n)) }
    XCTAssertFalse(box.isNew(notice(24)))
    XCTAssertEqual(box.takeNotices().map(\.pushId), (5..<25).map { "p\($0)" })
    XCTAssertEqual(box.takeNotices(), [])
  }

  func testTheScreenRequest() {
    let box = EngineInbox()
    let first = EngineUiRequest(callId: "a")
    let second = EngineUiRequest(callId: "b")
    box.keep(first)
    box.keep(second)
    box.delivered(first)
    XCTAssertEqual(box.takeUiRequest(), second, "an old answer doesn't drop a newer request")
    XCTAssertNil(box.takeUiRequest())
    box.keep(second)
    box.callEnded("b")
    XCTAssertNil(box.takeUiRequest())
  }

  func testSignOutEmptiesIt() {
    let box = EngineInbox()
    box.keep(notice(1))
    box.keep(EngineUiRequest(callId: "a"))
    box.clear()
    XCTAssertEqual(box.takeNotices(), [])
    XCTAssertNil(box.takeUiRequest())
  }
}
