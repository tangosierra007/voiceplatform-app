import Flutter
import MachO
import UIKit
import XCTest
import vp_linphone

@testable import Runner

/// What was really built and started. No server needed.
@MainActor final class PluginTests: XCTestCase {
  private var plist: [String: Any] { Bundle.main.infoDictionary ?? [:] }

  /// The plugin gets its engine from the scene, which may come up after the tests start.
  func testThePluginIsRegistered() async throws {
    let app = try XCTUnwrap(UIApplication.shared.delegate as? AppDelegate)
    for _ in 0..<100 where app.plugins == nil { try await Task.sleep(nanoseconds: 100_000_000) }
    let plugins = try XCTUnwrap(app.plugins, "no Flutter engine after 10 s")
    XCTAssertTrue(plugins.hasPlugin("VpLinphonePlugin"))
    XCTAssertTrue(plugins.valuePublished(byPlugin: "VpLinphonePlugin") is VpLinphonePlugin)
  }

  func testCallKitsPlaceIsTaken() {
    XCTAssertTrue(EngineAccess.hasCallKit, "nothing reports calls, so no call would have audio")
  }

  /// IOS-7: nothing we use links them, so liblinphone must start without them.
  /// EnginePolicyTests starts it; this shows they really aren't there.
  func testTheUnusedCodecFrameworksAreNotInTheApp() throws {
    let unwanted = ["msamr", "mscodec2", "msopenh264", "linphonetester", "bctoolbox-tester"]
    let folder = try XCTUnwrap(Bundle.main.privateFrameworksURL)
    let built = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    XCTAssertTrue(built.contains("linphone.framework"), "\(built)")
    // Nothing links this one, but bctoolbox opens it by path and throws without it.
    XCTAssertTrue(built.contains("bctoolbox-ios.framework"), "\(built)")
    for name in unwanted { XCTAssertFalse(built.contains("\(name).framework"), name) }

    try EngineAccess.start()
    let loaded = (0..<_dyld_image_count()).compactMap { _dyld_get_image_name($0).map { String(cString: $0) } }
    XCTAssertTrue(loaded.contains { $0.hasSuffix("/linphone.framework/linphone") })
    for name in unwanted { XCTAssertFalse(loaded.contains { $0.contains("/\(name).framework/") }, name) }
  }

  /// IOS-5: push here is Apple's own.
  func testFirebaseIsNotInTheApp() {
    XCTAssertNil(NSClassFromString("FIRApp"))
    XCTAssertNil(NSClassFromString("FIRMessaging"))
  }

  func testTheInfoPlist() {
    XCTAssertEqual(plist["MinimumOSVersion"] as? String, "17.0")
    XCTAssertEqual(Set(plist["UIBackgroundModes"] as? [String] ?? []), ["audio", "voip"])
    XCTAssertFalse((plist["NSMicrophoneUsageDescription"] as? String ?? "").isEmpty)
    // Beside the real app on one phone, never instead of it.
    XCTAssertNotEqual(Bundle.main.bundleIdentifier, "au.com.voiceplatform.app")
  }

  /// The certificate only (G8). Empty when the build was given none.
  func testTheTestCaHoldsNoKey() throws {
    guard let value = plist["VPTestCa"] as? String, !value.isEmpty else { return }
    let pem = try XCTUnwrap(Data(base64Encoded: value).map { String(decoding: $0, as: UTF8.self) })
    XCTAssertTrue(pem.contains("BEGIN CERTIFICATE"))
    XCTAssertFalse(pem.contains("PRIVATE KEY"))
  }
}
