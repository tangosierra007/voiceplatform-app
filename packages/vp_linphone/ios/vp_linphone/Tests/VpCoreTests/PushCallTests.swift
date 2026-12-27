import XCTest

@testable import VpCore

@MainActor final class PushCallTests: XCTestCase {
  func testParsesTheContractsPush() {
    XCTAssertEqual(
      PushCallPayload.parse(["aps": [:] as [String: Any], "type": "incoming_call", "pushId": "p1", "sentAt": "2026-12-22T06:00:00Z"]),
      .incomingCall(pushId: "p1", sentAt: "2026-12-22T06:00:00Z"))
  }

  func testAPushWithNoIdStillRings() {
    XCTAssertEqual(PushCallPayload.parse(["type": "incoming_call"]), .incomingCall(pushId: nil, sentAt: nil))
    XCTAssertEqual(PushCallPayload.parse(["type": "incoming_call", "pushId": " "]), .incomingCall(pushId: nil, sentAt: nil))
    XCTAssertEqual(PushCallPayload.parse(["type": "incoming_call", "pushId": 7]), .incomingCall(pushId: nil, sentAt: nil))
  }

  func testACancelNamesItsCall() {
    XCTAssertEqual(
      PushCallPayload.parse(["type": "call_cancelled", "pushId": "p1", "sentAt": "2026-12-22T06:00:00Z"]),
      .callCancelled(pushId: "p1"))
    XCTAssertEqual(PushCallPayload.parse(["type": "call_cancelled", "pushId": "p1"]), .callCancelled(pushId: "p1"))
    XCTAssertEqual(PushCallPayload.parse(["type": "call_cancelled"]), .notACall)
    XCTAssertEqual(PushCallPayload.parse(["type": "call_cancelled", "pushId": 7]), .notACall)
  }

  func testAnythingElseIsNotACall() {
    for type in ["voicemail", "signed_out", "", "INCOMING_CALL"] {
      XCTAssertEqual(PushCallPayload.parse(["type": type, "pushId": "p1"]), .notACall, type)
    }
    XCTAssertEqual(PushCallPayload.parse([:]), .notACall)
    XCTAssertEqual(PushCallPayload.parse(["type": 1]), .notACall)
  }

  private final class Receiver: PushCallTokenReceiving {
    var told: [String?] = []
    func voipTokenChanged(_ token: String?) { told.append(token) }
  }

  func testTokenIsHexAndOnlyChangesAreTold() {
    let token = PushCallToken()
    let receiver = Receiver()
    token.receiver = receiver
    XCTAssertNil(token.current)
    token.update(Data([0x00, 0x0f, 0xa0, 0xff]))
    XCTAssertEqual(token.current, "000fa0ff")
    token.update(Data([0x00, 0x0f, 0xa0, 0xff]))
    token.update(Data([0x01]))
    token.invalidate()
    token.invalidate()
    XCTAssertNil(token.current)
    XCTAssertEqual(receiver.told, ["000fa0ff", "01", nil])
  }

  func testTokenIsKeptForAReceiverThatComesLater() {
    let token = PushCallToken()
    token.update(Data([0xab]))
    XCTAssertEqual(token.current, "ab")
  }
}
