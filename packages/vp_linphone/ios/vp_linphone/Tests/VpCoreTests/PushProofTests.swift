import XCTest

@testable import VpCore

/// The recorder of the push proof: it must change nothing, and give nothing away.
@MainActor final class PushProofTests: XCTestCase {
  private let file = FileManager.default.temporaryDirectory.appendingPathComponent("push-proof-\(UUID().uuidString)")
  private let id = "0a1b2c3d-0000-4000-8000-000000000001"

  override func tearDown() async throws { try? FileManager.default.removeItem(at: file) }

  private func lines() throws -> [[String: Any]] {
    try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
  }
  private func events() throws -> [String] { try lines().compactMap { $0["event"] as? String } }

  private func recorder(_ h: Harness, _ mode: PushProofMode = .report(.callsOwn), controlUsed: @escaping () -> Bool = { true })
    -> (PushProofRecorder, CallCoordinator)
  {
    let recorder = PushProofRecorder(
      kit: h.kit, log: PushProofLog(file: file, run: "r1"), scheduler: h.clock, mode: mode, controlUsed: controlUsed,
      state: { ["app": "background"] })
    let coordinator = CallCoordinator(
      kit: recorder, scheduler: h.clock, emergencyNumber: { _ in nil }, isSignedIn: { true },
      newId: { UUID() })
    coordinator.control = h.engine
    return (recorder, coordinator)
  }

  private func send(_ type: String, _ h: Harness, _ r: (PushProofRecorder, CallCoordinator), id: String? = nil) {
    r.0.push(["type": type, "pushId": id ?? self.id], handle: { r.1.pushArrived($0, done: $1) }) { h.log.add("push done") }
  }

  func testACallAndItsCancel() throws {
    let h = Harness()
    let r = recorder(h)
    send("incoming_call", h, r)
    send("call_cancelled", h, r)
    XCTAssertEqual(h.log.count("push done"), 2)
    let answers = try lines().filter { $0["event"] as? String == "answer" }
    XCTAssertEqual(answers.compactMap { $0["code"] as? Int }, [-1, CallKitRefusal.alreadyExists.rawValue])
    XCTAssertEqual(answers.compactMap { $0["own"] as? Bool }, [false, true])
    XCTAssertEqual(answers.compactMap { $0["push"] as? Int }, [1, 2])
    let returned = try lines().filter { $0["event"] as? String == "returned" }
    XCTAssertEqual(returned.compactMap { $0["reported"] as? Bool }, [true, true])
    XCTAssertEqual(try events().filter { $0 == "ended" }.count, 1)
    h.clock.advance(9)
    XCTAssertEqual(try events().filter { $0 == "alive" }.count, 4)
  }

  func testAPushThatNobodyReportsIsWrittenDown() throws {
    let h = Harness()
    recorder(h).0.push(["type": "call_cancelled"], handle: { $1() }) {}
    XCTAssertEqual(try lines().first { $0["event"] as? String == "returned" }?["reported"] as? Bool, false)
  }

  func testTheControlLeavesOnePushOutOnce() throws {
    let h = Harness()
    let r = recorder(h, .unreportedOnce)
    send("incoming_call", h, r)
    XCTAssertEqual(h.log.lines, ["push done"])
    XCTAssertEqual(try events(), ["push", "control"])
    send("incoming_call", h, r)
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("report") }.count, 1)
  }

  func testTheControlReportsWhenItCannotBeTurnedOff() throws {
    let h = Harness()
    let r = recorder(h, .unreportedOnce, controlUsed: { false })
    send("incoming_call", h, r)
    XCTAssertEqual(h.log.lines.filter { $0.hasPrefix("report") }.count, 1)
  }

  func testNothingPrivateIsWritten() throws {
    let h = Harness()
    let r = recorder(h)
    r.0.token(Data([0xde, 0xad, 0xbe, 0xef, 0x12, 0x34]))
    send("incoming_call", h, r, id: "+61255501234")
    send("Mia Example", h, r)
    r.1.incomingInvite(callId: "a", caller: VpCallerDisplay(number: "+61255501234", name: "Mia Example"))
    let text = try String(contentsOf: file, encoding: .utf8)
    for secret in ["deadbeef", "61255501234", "Mia", id] { XCTAssertFalse(text.contains(secret), secret) }
    XCTAssertEqual(try lines().first?["last4"] as? String, "1234")
    XCTAssertEqual(try lines().compactMap { $0["id"] as? String }, ["odd", "0a1b2c3d"])
    XCTAssertEqual(try lines().compactMap { $0["type"] as? String }, ["incoming_call", "other"])
  }

  func testTheModeFile() {
    XCTAssertEqual(PushProofMode.parse("own\n"), .report(.callsOwn))
    XCTAssertEqual(PushProofMode.parse("fresh"), .report(.freshWhileRinging))
    XCTAssertEqual(PushProofMode.parse("always-fresh"), .report(.alwaysFresh))
    XCTAssertEqual(PushProofMode.parse("unreported"), .unreportedOnce)
    XCTAssertNil(PushProofMode.parse("off"))
    XCTAssertNil(PushProofMode.parse(""))
  }
}
