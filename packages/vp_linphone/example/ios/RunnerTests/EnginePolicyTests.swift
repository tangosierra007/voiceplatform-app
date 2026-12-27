import Foundation
import VpCore
import XCTest
import linphone
import linphonesw

@testable import Runner

/// The started Core, asked what it is really set to. No server needed: there is
/// no account, so nothing is sent.
@MainActor final class EnginePolicyTests: XCTestCase {
  private func startedCore() throws -> Core {
    try EngineAccess.start()
    XCTAssertTrue(EngineAccess.knowsTheCore, "the engine's Core has a new name: update EngineAccess.core")
    return try XCTUnwrap(EngineAccess.core)
  }

  func testItIsOnAndHasNoAccount() throws {
    let core = try startedCore()
    XCTAssertEqual(core.globalState, .On)
    XCTAssertEqual(Core.getVersion.prefix(6), "5.5.49")
    XCTAssertTrue(core.accountList.isEmpty)
    XCTAssertTrue(core.authInfoList.isEmpty)
  }

  /// Many threads log at once: the Core's, liblinphone's own and Apple's audio
  /// thread. Without the engine's `logging` this crashes the app within seconds.
  func testManyThreadsMayLogAtOnce() throws {
    _ = try startedCore()
    let started = expectation(description: "every thread has logged")
    started.expectedFulfillmentCount = 8
    for n in 0..<8 {
      Thread.detachNewThread {
        for i in 0..<20_000 {
          // As liblinphone's own code logs: through C, with no Swift object held.
          linphone_logging_service_warning(linphone_logging_service_get(), "thread \(n) line \(i)")
        }
        started.fulfill()
      }
    }
    wait(for: [started], timeout: 120)
  }

  func testOnlyTls() throws {
    let core = try startedCore()
    for (what, transports) in [("asked for", core.transports), ("in use", core.transportsUsed)] {
      let t = try XCTUnwrap(transports, what)
      XCTAssertEqual(t.udpPort, 0, "UDP \(what)")
      XCTAssertEqual(t.tcpPort, 0, "TCP \(what)")
      XCTAssertEqual(t.dtlsPort, 0, "DTLS \(what)")
      XCTAssertNotEqual(t.tlsPort, 0, "TLS \(what)")
    }
  }

  func testTheServersCertificateAndNameAreChecked() throws {
    let core = try startedCore()
    XCTAssertTrue(core.isVerifyServerCertificates)
    XCTAssertTrue(core.isVerifyServerCn)
  }

  func testSrtpIsMandatory() throws {
    let core = try startedCore()
    XCTAssertEqual(core.mediaEncryption, .SRTP)
    // This one asks liblinphone; `mediaEncryptionMandatory` only repeats what was
    // last written to it.
    XCTAssertTrue(core.isMediaEncryptionMandatory)
    XCTAssertFalse(core.capabilityNegociationEnabled, "it could offer plain RTP beside SRTP")
  }

  func testTheCodecsAndTheirOrder() throws {
    let types = try startedCore().audioPayloadTypes
    let on = types.filter { $0.enabled() }.map { "\($0.mimeType.lowercased())/\($0.clockRate)" }
    // The rest are in the build, and off. liblinphone lists no telephone-event
    // here; the outgoing suite sees it in the offer.
    XCTAssertEqual(on, ["opus/48000", "g722/8000", "pcma/8000", "pcmu/8000"])
  }

  func testKeypadTonesAreRfc4733() throws {
    let core = try startedCore()
    XCTAssertTrue(core.useRfc2833ForDtmf)
    XCTAssertFalse(core.useInfoForDtmf)
  }

  func testNoVideo() throws {
    let core = try startedCore()
    XCTAssertFalse(core.videoCaptureEnabled)
    XCTAssertFalse(core.videoDisplayEnabled)
  }

  func testNoChatAndNoDatabase() throws {
    let core = try startedCore()
    // `chatEnabled` answers the wrong way round in 5.5.49: true once chat is off.
    // `databaseEnabled` reads true whatever the config says, so it proves nothing.
    // What counts is that there is no file to open: "null" for each of them here,
    // and storage_test.dart looks at the disk after a call.
    for key in ["uri", "call_logs_db_uri", "zrtp_secrets_db_uri", "friends_db_uri"] {
      XCTAssertEqual(core.config?.getString(section: "storage", key: key, defaultString: "none"), "null", key)
    }
  }

  func testPushIsOursNotLiblinphones() throws {
    XCTAssertFalse(try startedCore().pushNotificationEnabled)
  }

  func testCallKitOpensTheAudio() throws {
    XCTAssertTrue(try startedCore().callkitEnabled)
  }

  func testThePolicyIsTheSameAfterARestart() throws {
    let first = try startedCore()
    EngineAccess.stop()
    XCTAssertNil(EngineAccess.core)
    let second = try startedCore()
    XCTAssertFalse(first === second)
    try testOnlyTls()
    try testSrtpIsMandatory()
    try testTheCodecsAndTheirOrder()
  }

  /// Through the seam CallKit uses, so past the Dart check: refused first, with
  /// the engine stopped as well as running, and never "not registered".
  func testAnEmergencyNumberIsRefusedInEveryState() throws {
    let engine = EngineAccess.control
    for running in [false, true] {
      if running { try EngineAccess.start() } else { EngineAccess.stop() }
      for number in ["000", "112", "106", "0 0 0", "+61 000", "0011 61 112", "1831 000", "#31#106"] {
        XCTAssertThrowsError(try engine.placeCall(number: number, callerId: nil), number) {
          XCTAssertEqual($0 as? VpEngineError, .emergencyUseDialler, "\(number), running \(running)")
        }
      }
    }
    // Any other number gets as far as the next check.
    XCTAssertThrowsError(try engine.placeCall(number: "101", callerId: nil)) {
      XCTAssertEqual($0 as? VpEngineError, .notRegistered)
    }
  }
}
