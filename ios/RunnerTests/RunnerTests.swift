import CryptoKit
import Flutter
import Intents
import Security
import UIKit
import VpCore
import XCTest
import linphonesw

@testable import Runner
@testable import vp_linphone

/// The simulator's software key; the Secure Enclave needs a real iPhone.
final class DeviceKeyStoreTests: XCTestCase {
  private let store = DeviceKeyStore(service: "au.com.voiceplatform.app.keys.test")

  override func setUpWithError() throws { try store.deleteKey() }
  override func tearDownWithError() throws { try store.deleteKey() }

  private func decode(_ text: String) throws -> Data {
    XCTAssertNil(text.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")), "base64url without padding")
    var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
    return try XCTUnwrap(Data(base64Encoded: base64))
  }

  func testPublicKeyIsTheSameSpkiAndroidSends() throws {
    let spki = try decode(store.ensureKey().publicKeySpki)
    // SubjectPublicKeyInfo: id-ecPublicKey, prime256v1, an uncompressed point.
    let header: [UInt8] = [
      0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A,
      0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00, 0x04,
    ]
    XCTAssertEqual(spki.count, 91)
    XCTAssertEqual(Array(spki.prefix(header.count)), header)
  }

  func testSignatureVerifiesWithThePublicKey() throws {
    let message = "device.token.2026-12-22T06:00:00.000Z \u{2713}"
    let key = try P256.Signing.PublicKey(derRepresentation: decode(store.ensureKey().publicKeySpki))
    let signature = try P256.Signing.ECDSASignature(derRepresentation: decode(store.sign(message: message)))
    XCTAssertTrue(key.isValidSignature(signature, for: Data(message.utf8)))
  }

  func testKeyIsKeptUntilItIsDeleted() throws {
    let first = try store.ensureKey().publicKeySpki
    XCTAssertEqual(try store.ensureKey().publicKeySpki, first)
    try store.deleteKey()
    XCTAssertThrowsError(try store.sign(message: "m")) { XCTAssertEqual(($0 as? PigeonError)?.code, "no_key") }
    XCTAssertNotEqual(try store.ensureKey().publicKeySpki, first)
  }

  /// Review: a handle the Enclave refuses (the phone was erased, then restored
  /// from its own backup) must read as no key, so that Dart can ask for sign-in.
  func testAKeyThatCannotBeLoadedIsNoKey() throws {
    let item: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "au.com.voiceplatform.app.keys.test",
      kSecAttrAccount as String: DeviceKeyStore.alias,
      kSecValueData as String: Data([1, 2, 3]),
    ]
    XCTAssertEqual(SecItemAdd(item as CFDictionary, nil), errSecSuccess)
    XCTAssertThrowsError(try store.sign(message: "m")) { XCTAssertEqual(($0 as? PigeonError)?.code, "no_key") }
  }
}

/// Never opens a link: the fake only records what would have been opened.
@MainActor final class PhoneChannelTests: XCTestCase {
  private final class FakeLinks: LinkOpening {
    var opened: [URL] = []
    var answer = true
    func canOpen(_ url: URL) -> Bool { answer }
    func open(_ url: URL, completion: @escaping (Bool) -> Void) {
      opened.append(url)
      completion(answer)
    }
  }

  private let links = FakeLinks()
  private var told: [String] = []
  private var fromTestFlight = false

  private func call(_ method: String, _ arguments: [String: Any]? = nil) -> Bool? {
    var answer: Any?
    let willDial: @MainActor (String) -> Void = { [unowned self] number in
      told.append("\(number), \(links.opened.count) opened")
    }
    PhoneChannel(links: links, fromTestFlight: fromTestFlight, willDial: willDial)
      .handle(FlutterMethodCall(methodName: method, arguments: arguments)) { answer = $0 }
    return answer as? Bool
  }

  func testCanDialOnlyAsks() {
    XCTAssertEqual(call("canDial"), true)
    XCTAssertEqual(links.opened, [])
  }

  func testDiallerGetsTheNumberAndTheSystemsAnswer() {
    XCTAssertEqual(call("openDialler", ["number": "000"]), true)
    XCTAssertEqual(links.opened.map(\.absoluteString), ["tel:000"])
    links.answer = false
    XCTAssertEqual(call("openDialler", ["number": "112"]), false)
    XCTAssertEqual(told, ["000, 0 opened", "112, 1 opened"], "a call of ours that waits is dropped first")
  }

  func testServiceCodesAndOtherSchemesAreRefused() {
    for number in ["", "+", "0 00"] {
      XCTAssertEqual(call("openDialler", ["number": number]), false, number)
    }
    for url in ["http://example.com", "tel:000", "not a link", ""] {
      XCTAssertEqual(call("openUrl", ["url": url]), false, url)
    }
    XCTAssertEqual(links.opened, [])
    XCTAssertEqual(call("openUrl", ["url": "https://example.com/app"]), true)
  }

  func testTestFlightOpensOnlyForABuildThatCameFromIt() {
    XCTAssertEqual(call("openTestFlight"), false)
    XCTAssertEqual(links.opened, [])
    fromTestFlight = true
    XCTAssertEqual(call("openTestFlight"), true)
    XCTAssertEqual(links.opened.map(\.absoluteString), ["itms-beta://"])
    links.answer = false
    XCTAssertEqual(call("openTestFlight"), false, "the TestFlight app was deleted")
  }

  func testWhereTheBuildCameFrom() {
    let sandbox = URL(fileURLWithPath: "/app/StoreKit/sandboxReceipt")
    let store = URL(fileURLWithPath: "/app/StoreKit/receipt")
    let profile = URL(fileURLWithPath: "/app/embedded.mobileprovision")
    XCTAssertTrue(PhoneChannel.isFromTestFlight(receipt: sandbox, profile: nil))
    XCTAssertFalse(PhoneChannel.isFromTestFlight(receipt: sandbox, profile: profile), "from Xcode")
    XCTAssertFalse(PhoneChannel.isFromTestFlight(receipt: store, profile: nil), "the App Store")
    XCTAssertFalse(PhoneChannel.isFromTestFlight(receipt: nil, profile: nil))
  }
}

/// The real liblinphone Core, as `LinphoneEngine` sets it up. No server: the
/// account registers to a closed port on this Mac, so that liblinphone has
/// real errors to log. Simulator only, because it signs the engine out.
@MainActor final class EngineSettingsTests: XCTestCase {
  private let engine = LinphoneEngine.shared
  private let password = "planted-password-1"
  private let token = "planted-push-token-1"

  override func setUp() async throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("Signs the engine out, so never on a real phone")
    #endif
    try engine.start()
  }

  override func tearDown() async throws {
    #if targetEnvironment(simulator)
      engine.unregister {}
      engine.stop()
    #endif
  }

  /// `LinphoneEngine.core` is private, and nothing but this test needs it.
  private func core() throws -> Core {
    let value = Mirror(reflecting: engine).children.first { $0.label == "core" }?.value
    return try XCTUnwrap(value as? Core)
  }

  func testOnlyOurCodecsAreOn() throws {
    let core = try core()
    let on = core.audioPayloadTypes.filter { $0.enabled() }.map { "\($0.mimeType.lowercased())/\($0.clockRate)" }
    XCTAssertEqual(on, ["opus/48000", "g722/8000", "pcma/8000", "pcmu/8000"])
    XCTAssertTrue(core.videoPayloadTypes.isEmpty)
    XCTAssertFalse(core.videoCaptureEnabled)
    XCTAssertFalse(core.videoDisplayEnabled)
  }

  func testMediaIsAlwaysEncryptedAndSipIsTlsOnly() throws {
    let core = try core()
    XCTAssertEqual(core.mediaEncryption, .SRTP)
    XCTAssertEqual(core.mediaEncryptionMandatory, true)
    let ports = try XCTUnwrap(core.transportsUsed)
    XCTAssertEqual([ports.udpPort, ports.tcpPort, ports.dtlsPort], [0, 0, 0])
    XCTAssertNotEqual(ports.tlsPort, 0)
  }

  func testDtmfIsRfc4733NeverSipInfo() throws {
    let core = try core()
    XCTAssertTrue(core.useRfc2833ForDtmf)
    XCTAssertFalse(core.useInfoForDtmf)
  }

  /// Nothing links it: bctoolbox opens it by path and throws without it.
  func testBctoolboxIosIsInTheApp() throws {
    let frameworks = try XCTUnwrap(Bundle.main.privateFrameworksURL)
    let binary = frameworks.appendingPathComponent("bctoolbox-ios.framework/bctoolbox-ios")
    XCTAssertTrue(FileManager.default.fileExists(atPath: binary.path))
  }

  func testLiblinphonesLogIsScrubbed() async throws {
    try engine.register(
      EngineAccountRecord(
        authUsername: "app-testtesttt", password: password, domain: "demo.example",
        outboundProxy: "sip:127.0.0.1:5999;transport=tls", displayName: "Ava", expiresSeconds: 600,
        instanceId: "urn:uuid:11111111-2222-4333-8444-555555555555", pushProvider: "apns", pushPrid: token,
        pushParam: "voip-test"))
    engine.callLog.callStarted()
    LoggingService.Instance.warning(message: "planted: \(password) end")
    var log = ""
    for _ in 0..<50 where !(log.contains("planted: ") && log.contains("Cannot connect")) {
      try await Task.sleep(nanoseconds: 100_000_000)
      log = String(decoding: try engine.callLog.exportText(), as: UTF8.self)
    }
    XCTAssertTrue(log.contains("ERROR Cannot connect"), "liblinphone's own errors reach the log")
    XCTAssertTrue(log.contains("WARNING planted: "), "a line through liblinphone's logger reaches the log")
    XCTAssertFalse(log.contains(password))
    XCTAssertFalse(log.contains(token))
  }
}

/// The privacy cover, in a window of its own.
@MainActor final class AppCoverTests: XCTestCase {
  private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
  private let cover = AppCover()

  private func settle() async throws {
    try await Task.sleep(nanoseconds: UInt64((AppCover.settle + 0.3) * 1_000_000_000))
  }

  func testItHidesEverythingAndComesOffWhenActive() async throws {
    cover.show(over: [window])
    let view = try XCTUnwrap(window.subviews.last)
    XCTAssertEqual(view.frame, window.bounds)
    var alpha: CGFloat = 0
    view.backgroundColor?.getRed(nil, green: nil, blue: nil, alpha: &alpha)
    XCTAssertEqual(alpha, 1)
    cover.hideSoon()
    try await settle()
    XCTAssertTrue(window.subviews.isEmpty)
  }

  /// Back in the background before it came off.
  func testAQuickReturnToTheBackgroundKeepsIt() async throws {
    cover.show(over: [window])
    cover.hideSoon()
    cover.show(over: [window])
    try await settle()
    XCTAssertEqual(window.subviews.count, 1)
  }

  /// A cancelled app switch, or a first start.
  func testActiveWithNoCoverDoesNothing() async throws {
    cover.hideSoon()
    try await settle()
    XCTAssertTrue(window.subviews.isEmpty)
  }
}

@MainActor final class WiringTests: XCTestCase {
  func testCallKitIconIsATemplateOf40Points() throws {
    let icon = try XCTUnwrap(UIImage(named: "CallKitIcon"))
    XCTAssertEqual(icon.size, CGSize(width: 40, height: 40))
    XCTAssertEqual(icon.renderingMode, .alwaysTemplate)
    XCTAssertNotNil(icon.pngData())
  }

  func testACallFromAContactTakesOnePhoneNumber() {
    let person = INPerson(
      personHandle: INPersonHandle(value: "+61491570006", type: .phoneNumber), nameComponents: nil, displayName: nil,
      image: nil, contactIdentifier: nil, customIdentifier: nil)
    XCTAssertEqual(CallIntents.number(in: [person]), "+61491570006")
    XCTAssertNil(CallIntents.number(in: [person, person]))
  }

  /// What must work with the app closed, also with no scene and no Flutter: only
  /// the receiver.
  /// Simulator only, because it signs the engine out.
  func testSignedOutPushForgetsTheAccount() throws {
    #if targetEnvironment(simulator)
      let engine = LinphoneEngine.shared
      let store = CredentialStore()
      try store.save(
        EngineAccountRecord(
          authUsername: "app-testtesttt", password: "planted-password-1", domain: "demo.example",
          outboundProxy: "sip:127.0.0.1:5999;transport=tls", displayName: "Ava", expiresSeconds: 600,
          instanceId: "urn:uuid:11111111-2222-4333-8444-555555555555", pushProvider: nil, pushPrid: nil,
          pushParam: nil))
      XCTAssertTrue(engine.hasStoredAccount)
      XCTAssertEqual(
        AlertReceiver.shared.signedInInstance, "urn:uuid:11111111-2222-4333-8444-555555555555")
      // One that names nobody forgets nothing: the app asks the server.
      AlertReceiver.shared.alertArrived(AlertNotice(type: .signedOut, pushId: UUID().uuidString))
      XCTAssertTrue(engine.hasStoredAccount)
      AlertReceiver.shared.alertArrived(
        AlertNotice(
          type: .signedOut, pushId: UUID().uuidString, deviceId: "11111111-2222-4333-8444-555555555555"))
      XCTAssertFalse(engine.hasStoredAccount)
    #else
      throw XCTSkip("Signs the engine out, so never on a real phone")
    #endif
  }
}

/// One real call to the test bench's echo number (`tool/sip_bench`), and the
/// sound that comes back. Simulator only, and skipped unless the bench is up and:
///
/// - the app was built with `VP_TEST_CA_B64`, base64 of the bench's `run/ca.pem`
/// - `xcodebuild` ran with `TEST_RUNNER_VP_BENCH_USERS`, the path of its `run/users.json`
@MainActor final class BenchCallTests: XCTestCase {
  private struct Bench: Decodable {
    struct User: Decodable {
      let authUsername, password, displayName, instanceId: String
      let expiresSeconds: Int
    }
    let domain, outboundProxy: String
    let users: [User]
  }

  private final class Listener: EngineListener {
    var calls: [EngineCallSnapshot] = []
    func onRegistration(_ event: EngineRegistrationEvent) {}
    func onCall(_ call: EngineCallSnapshot) { calls.append(call) }
    func onAudio(_ audio: EngineAudioState) {}
    func onInputLevel(_ dbm0: Double) {}
    func onCallQuality(_ quality: EngineCallQuality) {}
    func onNotice(_ notice: EngineNotice) {}
    func onUiRequest(_ request: EngineUiRequest) {}
  }

  private func wait(_ seconds: Double, until done: () -> Bool) async throws -> Bool {
    for _ in 0..<Int(seconds * 10) where !done() { try await Task.sleep(nanoseconds: 100_000_000) }
    return done()
  }

  func testEchoCallIsEncryptedAndTheSoundComesBack() async throws {
    #if targetEnvironment(simulator)
      guard let path = ProcessInfo.processInfo.environment["VP_BENCH_USERS"],
        Bundle.main.object(forInfoDictionaryKey: "VPTestCa") != nil
      else { throw XCTSkip("Needs the test bench") }
      let bench = try JSONDecoder().decode(Bench.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
      let user = try XCTUnwrap(bench.users.first)

      let engine = LinphoneEngine.shared
      let listener = Listener()
      let callKit = engine.reporting
      engine.addListener(listener)
      try engine.start()
      // The simulator has no call screen, so its CallKit ends every call at once.
      engine.reporting = nil
      defer {
        engine.unregister {}
        engine.stop()
        engine.reporting = callKit
        engine.removeListener(listener)
      }
      try engine.register(
        EngineAccountRecord(
          authUsername: user.authUsername, password: user.password, domain: bench.domain,
          outboundProxy: bench.outboundProxy, displayName: user.displayName, expiresSeconds: user.expiresSeconds,
          instanceId: user.instanceId, pushProvider: nil, pushPrid: nil, pushParam: nil))
      let registered = try await wait(10) { engine.isRegistered }
      try XCTSkipIf(!engine.microphoneGranted, "Allow the microphone: xcrun simctl privacy <device> grant microphone <app>")
      guard registered else { return XCTFail("not registered") }

      // Files for the sound: a Mac may have no microphone.
      let tone = FileManager.default.temporaryDirectory.appendingPathComponent("bench-tone.wav")
      let back = FileManager.default.temporaryDirectory.appendingPathComponent("bench-back.wav")
      try? FileManager.default.removeItem(at: back)
      try Self.toneWav(hertz: 440, seconds: 20).write(to: tone)
      // After register: a new instance id restarts the Core.
      let core = try XCTUnwrap(Mirror(reflecting: engine).children.first { $0.label == "core" }?.value as? Core)
      core.callkitEnabled = false
      core.useFiles = true
      core.playFile = tone.path
      core.recordFile = back.path

      let id = try engine.call(number: "701", callerId: nil)
      let connected = try await wait(10) { listener.calls.last?.encrypted == true }
      guard connected else { return XCTFail("no encrypted call: \(String(describing: listener.calls.last))") }
      try await Task.sleep(nanoseconds: 5_000_000_000)
      XCTAssertEqual(core.currentCall?.currentParams?.mediaEncryption, .SRTP)
      XCTAssertEqual(core.currentCall?.currentParams?.usedAudioPayloadType?.mimeType.lowercased(), "opus")
      try engine.hangUp(callId: id)
      let ended = try await wait(5) { listener.calls.last?.endReason != nil }
      XCTAssertTrue(ended)
      XCTAssertEqual(listener.calls.last?.endReason, .local)

      // The third second of what came back: 48 kHz, 16 bit, one channel.
      let sound = try Data(contentsOf: back).dropFirst(44 + 2 * 2 * 48_000).prefix(2 * 48_000)
      guard sound.count == 2 * 48_000 else { return XCTFail("too little sound came back") }
      let samples = Array(sound).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
      let rises = zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
      XCTAssertEqual(Double(rises), 440, accuracy: 5, "the tone's pitch")
      XCTAssertGreaterThan(samples.map { abs(Int($0)) }.max() ?? 0, 1000, "loud enough to be the tone")
    #else
      throw XCTSkip("Simulator only")
    #endif
  }

  /// 16 kHz, 16 bit, one channel.
  private static func toneWav(hertz: Double, seconds: Int) -> Data {
    let rate = 16_000
    var wav = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
    let bytes = UInt32(2 * rate * seconds)
    wav.append(Data("RIFF".utf8)); put(36 + bytes); wav.append(Data("WAVEfmt ".utf8)); put(UInt32(16))
    put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(2 * rate)); put(UInt16(2)); put(UInt16(16))
    wav.append(Data("data".utf8)); put(bytes)
    for i in 0..<(rate * seconds) { put(Int16(2000 * sin(2 * .pi * hertz * Double(i) / Double(rate)))) }
    return wav
  }
}
