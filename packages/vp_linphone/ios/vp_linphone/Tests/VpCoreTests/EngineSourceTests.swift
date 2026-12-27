import XCTest

@testable import VpCore

/// The liblinphone side can't be compiled here, so what must never change in it
/// is checked in its source, as MediaSecurityTest.kt and AccountSetupTest.kt do.
final class EngineSourceTests: XCTestCase {
  private func source(_ name: String) throws -> String {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    return try String(contentsOf: package.appendingPathComponent("Sources/vp_linphone/\(name)"), encoding: .utf8)
  }

  private func count(_ needle: String, _ text: String) -> Int { text.components(separatedBy: needle).count - 1 }

  func testSrtpIsMandatoryOnTheCoreAndOnEveryCall() throws {
    let s = try source("LinphoneEngine.swift")
    for line in [
      "try c.setMediaencryption(newValue: .SRTP)", "c.mediaEncryptionMandatory = true",
      "c.capabilityNegociationEnabled = false", "params.mediaEncryption = .SRTP",
      "params.capabilityNegotiationsEnabled = false",
    ] {
      XCTAssertEqual(count(line, s), 1, line)
    }
    // The getter that asks liblinphone. `mediaEncryptionMandatory` only repeats
    // what was last written to it.
    XCTAssertEqual(count("mandatory: core.isMediaEncryptionMandatory)", s), 1)
    XCTAssertEqual(count("mediaEncryptionMandatory", s), 1)
    // Every call's params are made in three places, and all are secured.
    XCTAssertEqual(count("createCallParams(", s), 3)
    XCTAssertEqual(count("ecure(params)", s), 3)
    XCTAssertEqual(count("mediaEncryptionMandatory = false", s), 0)
    XCTAssertEqual(count("NegotiationsEnabled = true", s) + count("NegociationEnabled = true", s), 0)
    XCTAssertEqual(count("call.accept()", s), 0, "that takes liblinphone's own params")
  }

  func testTheSuitesAreSetOnceOnTheCoreAndNowhereElse() throws {
    let s = try source("LinphoneEngine.swift")
    XCTAssertEqual(count("c.srtpCryptoSuites = EngineSrtp.suites", s), 1)
    XCTAssertEqual(count("srtpCryptoSuites = ", s) + count("srtpSuites", s) + count("srtp_crypto_suites", s), 1)
    XCTAssertEqual(EngineSrtp.suites, "AES_CM_128_HMAC_SHA1_80", "never below it, and only what the platform has")
  }

  /// Each is something liblinphone would do by itself.
  func testLiblinphoneNeitherPlacesAnswersNorRefusesACallByItself() throws {
    let s = try source("LinphoneEngine.swift")
    for key in ["auto_accept_refer", "auto_answer_replacing_calls", "reject_duplicated_calls"] {
      XCTAssertEqual(count("config.setInt(section: \"sip\", key: \"\(key)\", value: 0)", s), 1, key)
    }
  }

  /// The wrapper's log service has no lock: see `logging` in the engine. The crash
  /// itself is tested in RunnerTests, with the real library.
  func testTheLogServiceIsKeptAndTheAudioThreadWritesNoFile() throws {
    let s = try source("LinphoneEngine.swift")
    XCTAssertEqual(count("LoggingService.Instance", s), 1)
    XCTAssertEqual(count("self.logging = logging", s), 1)
    XCTAssertEqual(count("logging = nil", s), 0)
    XCTAssertEqual(count("sink.hand(message, level: name)", s), 1, "CallLogQueue")
  }

  /// Without this liblinphone un-REGISTERs what it removes.
  func testAnAccountThatIsReplacedIsNotUnregistered() throws {
    let s = try source("LinphoneEngine.swift")
    let body = try XCTUnwrap(s.range(of: "private func replaceAccount\\(\\) \\{[\\s\\S]*?\\n  \\}", options: .regularExpression))
    let off = try XCTUnwrap(s.range(of: "params.registerEnabled = false", range: body))
    let removed = try XCTUnwrap(s.range(of: "removeAccount(", range: body))
    XCTAssertLessThan(off.lowerBound, removed.lowerBound)
    XCTAssertEqual(count("EngineRegistration.mustLeave(", s), 1)
  }

  /// `EngineUnregister`: a None counts only once liblinphone was told to un-REGISTER.
  func testASignOutSaysSentAfterItIsAndHearsEveryAnswer() throws {
    let s = try source("LinphoneEngine.swift")
    let body = try XCTUnwrap(
      s.range(of: "  func unregister\\(_ done[\\s\\S]*?\\n  \\}", options: .regularExpression))
    let off = try XCTUnwrap(s.range(of: "params.registerEnabled = false", range: body))
    let given = try XCTUnwrap(s.range(of: "acc.params = params", range: body))
    let sent = try XCTUnwrap(s.range(of: "unregistering.sent()", range: body))
    XCTAssertLessThan(off.lowerBound, given.lowerBound)
    XCTAssertLessThan(given.lowerBound, sent.lowerBound)
    XCTAssertEqual(count("unregistering.sent()", s), 1)
    XCTAssertEqual(count("unregistering.changed(lp)", s), 1)
    XCTAssertEqual(count("unregistering.finish()", s), 1, "when the Core stops")
  }

  /// liblinphone doesn't list telephone-event among its payload types on iOS, so
  /// the plan can't switch it on: this setting is what asks for RFC 4733.
  func testDtmfIsRfc4733AndNeverSipInfo() throws {
    let s = try source("LinphoneEngine.swift")
    XCTAssertEqual(count("c.useRfc2833ForDtmf = true", s), 1)
    XCTAssertEqual(count("c.useInfoForDtmf = false", s), 1)
    XCTAssertEqual(count("type.enable(enabled: on)", s), 1)
    XCTAssertEqual(count(".enable(enabled:", s), 1, "nothing else switches a codec")
    XCTAssertEqual(count("EngineCodecs.apply(to: c.audioPayloadTypes.map(LinphoneCodec.init))", s), 1)
    XCTAssertEqual(count("applyCodecOrder(c)", s), 1, "on every Core")
  }

  func testTlsIsCheckedAndNothingElseIsListening() throws {
    let s = try source("LinphoneEngine.swift")
    for line in [
      "verifyServerCertificates(yesno: true)", "verifyServerCn(yesno: true)", "t.udpPort = 0", "t.tcpPort = 0",
    ] {
      XCTAssertEqual(count(line, s), 1, line)
    }
    XCTAssertEqual(count("yesno: false", s), 0)
  }

  func testNothingIsKeptOnDiskByLiblinphone() throws {
    let s = try source("LinphoneEngine.swift")
    for line in [
      "createConfigFromString(data: \"\")", "config.setBool(section: \"misc\", key: \"use_database\", value: false)",
      "[\"uri\", \"call_logs_db_uri\", \"zrtp_secrets_db_uri\", \"friends_db_uri\"]",
      "config.setBool(section: \"lime\", key: \"enabled\", value: false)", "enableLogCollection(state: .Disabled)",
      "logging.logLevel = .Warning", "params.unregisterAtStopEnabled = false",
    ] {
      XCTAssertEqual(count(line, s), 1, line)
    }
    // Read once, when the Core starts.
    let off = try XCTUnwrap(s.range(of: "\"use_database\""))
    let made = try XCTUnwrap(s.range(of: "createCoreWithConfig("))
    XCTAssertLessThan(off.lowerBound, made.lowerBound)
  }

  /// Its return value says the opposite of what liblinphone's Swift makes of it.
  func testAMergeAddsItsCallsOneByOne() throws {
    XCTAssertEqual(count(".addParticipants(", try source("LinphoneEngine.swift")), 0)
  }

  /// liblinphone puts its own sample track back whenever it reads its config, so
  /// the rule comes after the start.
  func testNoHoldMusicOfLiblinphonesOwn() throws {
    let s = try source("LinphoneEngine.swift")
    let start = try XCTUnwrap(s.range(of: "try c.start()"))
    let silence = try XCTUnwrap(s.range(of: "EngineHold.silence(LinphoneHoldSettings(c))"))
    XCTAssertLessThan(start.lowerBound, silence.lowerBound)
    XCTAssertEqual(count("c.start()", s), 1)
    XCTAssertFalse(s.contains("inactive_audio_on_pause"), "a hold is a=sendonly")
  }

  /// addAuthInfo keeps a copy, so removing our own object does nothing.
  func testNoPasswordStaysInTheCore() throws {
    let s = try source("LinphoneEngine.swift")
    XCTAssertEqual(count("removeAuthInfo(", s), 1)
    XCTAssertEqual(count("let auth = c.authInfoList.first", s), 1, "the Core's copy")
    XCTAssertEqual(count("c.clearAllAuthInfo()", s), 1)
    XCTAssertEqual(count("key: \"save_auth_info\", value: false", s), 1, "nor in its config")
  }

  func testTheCallerIdHeaderIsAddedInOnePlaceFromACheckedValue() throws {
    let s = try source("LinphoneEngine.swift")
    XCTAssertEqual(count("addCustomHeader(", s), 1)
    XCTAssertEqual(count("addCustomHeader(headerName: EngineCallerId.header, headerValue: callerId.value)", s), 1)
    XCTAssertEqual(count("callerId: EngineCallerId?", s), 1)
  }

  func testAtTheAppsEndNothingIsUnregistered() throws {
    let s = try source("LinphoneEngine.swift")
    let end = try XCTUnwrap(s.range(of: "private func appIsEnding\\(\\) \\{[\\s\\S]*?\\n  \\}", options: .regularExpression))
    for word in ["unregister", "dropAccount", "stopCore", "c.stop", "after("] {
      XCTAssertFalse(s[end].contains(word), word)
    }
    XCTAssertTrue(s.contains("UIApplication.willTerminateNotification, object: nil, queue: nil"), "runs before it returns")
  }

  /// liblinphone is stopped by its own switch, and the time of a refusal goes
  /// nowhere but the keychain.
  func testARefusedAccountIsStoppedAndRemembered() throws {
    let s = try source("LinphoneEngine.swift")
    XCTAssertEqual(count("func stopRegistering() { setRegistering(false) }", s), 1)
    XCTAssertEqual(count("func resumeRegistering() { setRegistering(true) }", s), 1)
    XCTAssertEqual(count("params.registerEnabled = on", s), 1)
    XCTAssertEqual(count("r.refusedAt = at\n    do { try store.save(r) }", s), 1)
    XCTAssertEqual(count("refusedAt", s), 2)
    XCTAssertEqual(count("func pushCannotConnect() { reporting?.pushCannotConnect() }", s), 1)
  }

  func testTheKeychainItemStaysOnThisPhone() throws {
    let s = try source("CredentialStore.swift")
    XCTAssertEqual(count("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly", s), 1)
    XCTAssertEqual(count("kSecAttrSynchronizable as String: false", s), 1)
  }

  func testTheOnlyLinkOpenedIsAnEmergencyNumbers() throws {
    let receiver = try source("SystemCallReceiver.swift")
    XCTAssertEqual(count("UIApplication.shared.open(", receiver), 1)
    XCTAssertEqual(count("EngineDialler.handoff(for: emergencyNumber, isPad: Self.isPad)", receiver), 1)
    for name in [
      "LinphoneEngine.swift", "VpLinphonePlugin.swift", "PushChannel.swift", "AudioRoutes.swift", "CredentialStore.swift", "CallIntents.swift",
      "CallKitProvider.swift", "PushKitReceiver.swift",
    ] {
      let s = try source(name)
      XCTAssertFalse(s.contains("tel:") || s.contains("shared.open("), name)
    }
  }

  func testCallKitActivatesTheAudioSessionNotUs() throws {
    for name in ["LinphoneEngine.swift", "AudioRoutes.swift", "VpLinphonePlugin.swift"] {
      XCTAssertEqual(count("setActive(", try source(name)), 0, name)
    }
    XCTAssertEqual(count("configureAudioSession()", try source("LinphoneEngine.swift")), 1)
  }

  /// Said early, liblinphone's idea of the session has to follow iOS's from then on:
  /// always after liblinphone has heard, and with no Core left, not at all (IOS-70).
  func testTheEarlyCloseHearsWhatIOSDoes() throws {
    let s = try source("LinphoneEngine.swift")
    for lines in [
      "core?.activateAudioSession(activated: true)\n    earlyClose.opened()\n",
      "core?.activateAudioSession(activated: false)\n    routes.deactivated()\n    earlyClose.closed()\n",
      "earlyClose.forget()\n    routes.deactivated()\n    callLog.callsEnded()\n",
      "if !calls.hasLiveCall {\n      routes.forgetAsked()\n      earlyClose.callsEnded()\n",
      "func sayAudioClosed() { earlyClose.say() }\n",
      "var isAudioActive: Bool { routes.isActive }\n",
      "var isAudioInterrupted: Bool { routes.isInterrupted }\n",
    ] {
      XCTAssertEqual(count(lines, s), 1, lines)
    }
    XCTAssertEqual(count("activateAudioSession(", s), 3, "iOS's two words, and ours")
    // iOS doesn't always say that an interruption is over, but it opens the session.
    XCTAssertEqual(count("isInterrupted = false", try source("AudioRoutes.swift")), 3)
  }

  func testTheTestCaIsCompiledOutOfARelease() throws {
    let s = try source("LinphoneEngine.swift")
    let debugOnly = try XCTUnwrap(s.range(of: "#if DEBUG[\\s\\S]*?#endif", options: .regularExpression))
    XCTAssertTrue(s[debugOnly].contains("rootCaData"))
    XCTAssertEqual(count("rootCaData", String(s[debugOnly])), count("rootCaData", s))
  }
}
