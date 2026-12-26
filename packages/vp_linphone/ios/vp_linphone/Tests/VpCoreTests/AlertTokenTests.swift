import XCTest

@testable import VpCore

final class AlertEnvironmentTests: XCTestCase {
  /// A profile is a signature around a plist: bytes that aren't text on both
  /// sides, and other entitlements before ours.
  private func profile(_ aps: String?) -> Data {
    let entry = aps.map { "<key>aps-environment</key><string>\($0)</string>" } ?? ""
    let plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0"><dict>
      <key>Name</key><string>aps-environment</string>
      <key>Entitlements</key><dict><key>get-task-allow</key><true/>\(entry)</dict>
      </dict></plist>
      """
    return Data([0x30, 0x82, 0xff, 0x00]) + Data(plist.utf8) + Data([0xa0, 0x82, 0xfe])
  }

  private func detect(_ p: Data?, simulator: Bool = false) -> AlertEnvironment? {
    AlertEnvironment.detect(profile: p, simulator: simulator)
  }

  func testRunFromXcode() { XCTAssertEqual(detect(profile("development")), .sandbox) }
  func testAdHoc() { XCTAssertEqual(detect(profile("production")), .production) }
  func testTestFlightAndAppStoreHaveNoProfile() { XCTAssertEqual(detect(nil), .production) }

  /// It has no profile either, and would pass for a store build.
  func testSimulator() { XCTAssertEqual(detect(nil, simulator: true), .sandbox) }

  func testUnreadableIsUnknownNotAGuess() {
    XCTAssertNil(detect(Data()))
    XCTAssertNil(detect(Data("<?xml no end".utf8)))
    XCTAssertNil(detect(Data("<?xml ?><nonsense></plist>".utf8)))
    XCTAssertNil(detect(profile(nil)))
    XCTAssertNil(detect(profile("something-new")))
  }

  /// A slice keeps its parent's indices.
  func testSlice() {
    let padded = Data(repeating: 1, count: 40) + profile("development")
    XCTAssertEqual(detect(padded.dropFirst(40)), .sandbox)
  }
}

@MainActor final class AlertTokenTests: XCTestCase {
  private final class Receiver: AlertTokenReceiving {
    var tokens: [AlertToken] = []
    func alertTokenChanged(_ token: AlertToken) { tokens.append(token) }
  }

  func testHexOfAnyLength() {
    let keeper = AlertTokenKeeper(environment: .sandbox)
    keeper.registered(Data([0x00, 0x0f, 0xa0, 0xff]))
    XCTAssertEqual(keeper.current?.token, "000fa0ff")
    keeper.registered(Data(repeating: 0xab, count: 100))
    XCTAssertEqual(keeper.current?.token.count, 200)
  }

  func testOnlyAChangeIsTold() {
    let keeper = AlertTokenKeeper(environment: .production)
    let receiver = Receiver()
    keeper.receiver = receiver
    keeper.registered(Data([1]))
    keeper.registered(Data([1]))
    keeper.registered(Data([2]))
    XCTAssertEqual(receiver.tokens.map(\.token), ["01", "02"])
  }

  func testAskedAgainUntilThereIsOne() {
    let keeper = AlertTokenKeeper(environment: nil)
    XCTAssertTrue(keeper.shouldAskAgain)
    keeper.registered(Data())
    XCTAssertTrue(keeper.shouldAskAgain)
    keeper.registered(Data([1]))
    XCTAssertFalse(keeper.shouldAskAgain)
  }

  func testTheMapForDart() {
    XCTAssertEqual(
      AlertToken(token: "0a", environment: .sandbox).channelMap,
      ["token": "0a", "environment": "sandbox", "kind": "alert"])
    XCTAssertEqual(AlertToken(token: "0a", environment: nil).channelMap, ["token": "0a", "kind": "alert"])
  }

  func testPrintingNeverShowsTheToken() {
    let t = AlertToken(token: "feedbead", environment: .sandbox)
    var dumped = ""
    dump(t, to: &dumped)
    for s in ["\(t)", String(reflecting: t), dumped, "\(Optional(t) as Any)"] {
      XCTAssertFalse(s.contains("feedbead"), s)
    }
  }
}
