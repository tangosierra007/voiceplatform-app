import XCTest

@testable import VpCore

@MainActor private final class FakeLinesMemory: EngineLinesMemory {
  var firstLine: String?
  var hasSeveral = false
  var toldSeveral = false
}

/// The line called, on the system's call screen: only for a user with more than
/// one, and only from a header that is whole.
@MainActor final class EngineLineCalledTests: XCTestCase {
  private func label(_ header: String?) -> String? { EngineLineCalled(header)?.label }

  // MARK: The header

  func testTheHeader() {
    let line = EngineLineCalled("+61355501201;label=\"Sales group\"")
    XCTAssertEqual(line?.number, "+61355501201")
    XCTAssertEqual(line?.label, "Sales", "as in the app")
    XCTAssertEqual(label(" +61355501201 ; Label = Sales "), "Sales")
    XCTAssertEqual(label(";label=\"Front desk\""), "Front desk")
    XCTAssertEqual(label("+61355501201;x=1;label=\"A \\\"B\\\"; C\""), nil, "quotes are not in a name")
    XCTAssertEqual(label("+61355501201;x=\"a;b\";label=\"O'Brien & Co (VIC)\""), "O'Brien & Co (VIC)")
    XCTAssertEqual(label("+61355501201;label=\"Büro 2\""), "Büro 2")
    XCTAssertEqual(label("+61355501201;label=\"बिक्री\""), "बिक्री")
    XCTAssertNotNil(EngineLineCalled("+61355501201"), "a line without a name is still a line")
    XCTAssertNil(label("+61355501201"))
  }

  func testAnOddHeaderIsNoHeader() {
    for odd in [
      nil, "", " ", ";", "Sales", "201;label=\"Sales\"", "+0355501201;label=\"Sales\"", "+61355501201;",
      "+61355501201;label", "+61355501201;label=", "+61355501201;label=\"\"", "+61355501201;label=\"Sales",
      "+61355501201;label=Sales\"", "+61355501201;label=\"Sales\"x", "+61355501201;label=\"A\";label=\"B\"",
      "+61355501201;label=\"0355501299\"", "+61355501201;label=\"000\"", "+61355501201;label=\"---\"",
      "+61355501201;label=\"Sa\u{202E}les\"", "+61355501201;label=\"Sa\u{200B}les\"", "+61355501201;label=\"Sa\nles\"",
      "+61355501201;label=\"<b>Sales</b>\"", "+61355501201;label=\"Sales\\\"", "+6135550120\u{0661};label=\"Sales\"",
      "+61355501201;label=\"" + String(repeating: "a", count: 65) + "\"",
      "+61355501201;label=\"Sales\";x=" + String(repeating: "a", count: 256),
    ] as [String?] {
      XCTAssertNil(EngineLineCalled(odd), odd ?? "nil")
    }
  }

  // MARK: Who sees it

  func testOnlyAUserWithMoreThanOneLine() throws {
    let sales = try XCTUnwrap(EngineLineCalled("+61355501201;label=\"Sales\""))
    let renamed = try XCTUnwrap(EngineLineCalled("+61355501201;label=\"New sales\""))
    let rentals = try XCTUnwrap(EngineLineCalled(";label=\"Rentals\""))
    let memory = FakeLinesMemory()
    XCTAssertFalse(EngineLines(memory: memory).called(sales))
    XCTAssertFalse(EngineLines(memory: memory).called(renamed), "the same number")
    XCTAssertTrue(EngineLines(memory: memory).called(rentals))
    XCTAssertTrue(EngineLines(memory: memory).called(sales), "from now on, also after a push started the app")
    EngineLines(memory: memory).clear()
    XCTAssertFalse(EngineLines(memory: memory).called(rentals), "the next user")
    EngineLines(memory: memory).told(count: 1)
    XCTAssertFalse(EngineLines(memory: memory).called(rentals))
    EngineLines(memory: memory).told(count: 2)
    XCTAssertTrue(EngineLines(memory: memory).called(rentals))
    EngineLines(memory: memory).told(count: 1)
    XCTAssertFalse(EngineLines(memory: memory).called(rentals), "one was taken away")
    XCTAssertTrue(EngineLines(memory: memory).called(sales), "a group's calls ring here")
    EngineLines(memory: memory).told(count: 1)
    XCTAssertTrue(EngineLines(memory: memory).called(sales), "and the app's one number doesn't change that")
    EngineLines(memory: memory).told(count: 2)
    EngineLines(memory: memory).clear()
    XCTAssertFalse(EngineLines(memory: memory).called(sales))
  }

  // MARK: The words

  private func text(
    _ name: String?, _ number: String = "+61491570006", _ line: String = "Sales", contacts: [String: String] = [:]
  ) -> String {
    EngineCallerLine.text(name: name, number: number, line: line, contact: { contacts[$0] })
  }

  func testTheWords() {
    XCTAssertEqual(text("Jordan Price"), "Jordan Price (Sales)")
    XCTAssertEqual(text(nil), "0491 570 006 (Sales)")
    XCTAssertEqual(text(nil, "+61355501987"), "03 5550 1987 (Sales)")
    XCTAssertEqual(text("0491570006"), "0491 570 006 (Sales)", "a name that is only the number")
    XCTAssertEqual(text(nil, "201"), "201 (Sales)")
    XCTAssertEqual(text(nil, "+61491570006", contacts: ["+61491570006": "Mum"]), "Mum (Sales)")
    XCTAssertEqual(text("Jordan Price", contacts: ["+61491570006": "Mum"]), "Jordan Price (Sales)")
    XCTAssertEqual(text(nil, "anonymous", contacts: ["anonymous": "Mum"]), "Private (Sales)")
    XCTAssertEqual(text("Anonymous", "anonymous"), "Private (Sales)")
    XCTAssertEqual(text("Jordan\u{202E} Price\n"), "Jordan Price (Sales)", "the line can't be turned around")
  }

  func testLongTextsStayReadable() {
    XCTAssertEqual(
      text("Bartholomew Featherstonehaugh-Smythe", "+61491570006", "Residential property management"),
      "Bartholomew Featherston… (Residential…)")
    XCTAssertEqual(text("Jordan Price", "+61491570006", "Rentals and new leases"), "Jordan Price (Rentals and new…)")
    for name in ["J", String(repeating: "Jo ", count: 30), String(repeating: "j", count: 90)] {
      let t = text(name, "+61491570006", String(repeating: "Line ", count: 9))
      XCTAssertLessThanOrEqual(t.count, 24 + 18 + 3)
      XCTAssertTrue(t.hasSuffix("…)"))
    }
  }

  // MARK: In a call

  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    calls = EngineCalls(host: host, scheduler: clock, clock: { [clock] in clock!.now }, newId: { "c1" })
    calls.reporting = kit
    kit.calls = calls
  }

  private func arrive(_ header: String?, _ change: (EngineFakeLeg) -> Void = { _ in }) -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    leg.headers["X-VP-Called"] = header
    change(leg)
    calls.legChanged(leg, .incomingReceived)
    return leg
  }

  func testCallKitGetsTheLineAndTheAppTheHeader() {
    host.severalLines = true
    let leg = arrive("+61355501201;label=\"Sales\"") { $0.headers["X-VP-Push-Id"] = "p1" }
    XCTAssertEqual(kit.callers, [VpCallerDisplay(number: "+61355501234", name: "Mia Chen (Sales)", line: "Sales")])
    XCTAssertEqual(kit.pushIds, ["p1"])
    XCTAssertEqual(host.events.last?.name, "Mia Chen")
    XCTAssertEqual(host.events.last?.called, "+61355501201;label=\"Sales\"")
    kit.told = []
    leg.state = .streamsRunning
    calls.legChanged(leg, .streamsRunning)
    XCTAssertEqual(kit.told, ["connected c1"], "no news of the caller")
    leg.remoteName = "Jordan Price"
    calls.legChanged(leg, .streamsRunning)
    XCTAssertEqual(kit.told.last, "updated c1 +61355501234 Jordan Price (Sales)")
  }

  func testOneLineChangesNothing() {
    _ = arrive("+61355501201;label=\"Sales\"")
    XCTAssertEqual(kit.callers, [VpCallerDisplay(number: "+61355501234", name: "Mia Chen")])
    XCTAssertEqual(host.linesAsked.map(\.label), ["Sales"])
  }

  func testAMissingOrOddHeaderChangesNothing() {
    host.severalLines = true
    for header in [nil, "Sales", "+61355501201", "+61355501201;label=\"\u{202E}\""] {
      kit.callers = []
      _ = arrive(header)
      XCTAssertEqual(kit.callers, [VpCallerDisplay(number: "+61355501234", name: "Mia Chen")], header ?? "nil")
    }
  }

  func testAnEmergencyNumberIsNeverMadeIntoAName() {
    host.severalLines = true
    _ = arrive("+61355501201;label=\"Sales\"") {
      $0.remoteUser = "000"
      $0.remoteName = nil
    }
    XCTAssertEqual(kit.callers, [VpCallerDisplay(number: "000", name: nil)])
  }
}
