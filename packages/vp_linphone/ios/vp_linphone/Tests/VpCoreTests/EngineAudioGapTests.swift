import XCTest

@testable import VpCore

/// Lost audio at answer and at a route change: how a route is taken, and what
/// the call log says of it.
final class EngineAudioGapTests: XCTestCase {
  private typealias Moves = EngineAudioMoves

  // MARK: Moves

  func testBetweenSpeakerAndEarpieceTheSessionGoesFirst() {
    XCTAssertEqual(Moves.steps(from: .earpiece, to: .speaker, active: true), [.speakerOn, .engine])
    XCTAssertEqual(Moves.steps(from: .speaker, to: .earpiece, active: true), [.speakerOff, .engine, .input])
    XCTAssertEqual(Moves.steps(from: .earpiece, to: .earpiece, active: true), [.speakerOff, .engine, .input])
  }

  /// Off first, the sound would stop at the earpiece on its way.
  func testToAHeadsetOrACarLiblinphoneGoesFirst() {
    for from in VpAudioRoute.allCases {
      for to in [VpAudioRoute.bluetooth, .wiredHeadset, .car] {
        XCTAssertEqual(Moves.steps(from: from, to: to, active: true), [.engine, .speakerOff, .input])
      }
    }
    XCTAssertEqual(Moves.steps(from: .bluetooth, to: .earpiece, active: true), [.engine, .speakerOff, .input])
  }

  func testEveryMoveTellsLiblinphoneOnceAndSetsTheSpeakerOnce() {
    for from in VpAudioRoute.allCases {
      for to in VpAudioRoute.allCases {
        let steps = Moves.steps(from: from, to: to, active: true)
        XCTAssertEqual(steps.filter { $0 == .engine }.count, 1)
        XCTAssertEqual(steps.filter { $0 == .speakerOn || $0 == .speakerOff }, [to == .speaker ? .speakerOn : .speakerOff])
        // CallKit's session, not ours to touch until it is active.
        XCTAssertEqual(Moves.steps(from: from, to: to, active: false), [.engine])
      }
    }
  }

  // MARK: The watch

  /// Runs ticks 50 ms apart; `at` gives the counts for each.
  private func run(_ watch: inout EngineAudioWatch, _ ticks: Range<Int>, _ at: (Int) -> (UInt64, UInt64)) -> [String] {
    ticks.flatMap { i -> [String] in
      let (sent, received) = at(i)
      return watch.tick(now: Double(i) * 0.05, call: "a", sent: sent, received: received)
    }
  }

  func testTheFirstPacketsAreTimedFromTheStream() {
    var watch = EngineAudioWatch()
    let lines = run(&watch, 0..<20) { (UInt64(max(0, $0 - 8)) * 5 / 2, UInt64(max(0, $0 - 2)) * 5 / 2) }
    XCTAssertEqual(lines, [
      "audio stream running", "first audio packet received, 150 ms after the stream",
      "first audio packet sent, 450 ms after the stream",
    ])
  }

  func testAGapIsWhatIsMissingNotTheTimeBetweenTicks() {
    var watch = EngineAudioWatch()
    // Nothing sent for 300 ms, then as before.
    let lines = run(&watch, 0..<60) { i in
      (UInt64(i < 20 ? i : i < 26 ? 20 : i - 6) * 5 / 2, UInt64(i) * 5 / 2)
    }
    let gaps = lines.filter { $0.hasPrefix("audio gap") }
    XCTAssertEqual(gaps.count, 1)
    XCTAssertTrue(gaps[0].hasPrefix("audio gap to the network, about 3"), gaps[0])
  }

  func testALateTimerIsNoGap() {
    var watch = EngineAudioWatch()
    _ = watch.tick(now: 0, call: "a", sent: 0, received: 0)
    _ = watch.tick(now: 0.05, call: "a", sent: 2, received: 2)
    XCTAssertEqual(watch.tick(now: 1.05, call: "a", sent: 52, received: 52), [])
    XCTAssertEqual(watch.tick(now: 1.15, call: "a", sent: 52, received: 57), [])
  }

  func testAHoldAndACountThatStartsAgainAreNoGap() {
    var watch = EngineAudioWatch()
    _ = run(&watch, 0..<20) { (UInt64($0) * 5 / 2, UInt64($0) * 5 / 2) }
    XCTAssertEqual(watch.tick(now: 1, call: nil), [])
    XCTAssertEqual(watch.tick(now: 9, call: "a", sent: 50, received: 50), ["audio stream running"])
    XCTAssertEqual(watch.tick(now: 9.05, call: "a", sent: 53, received: 50).count, 1)
    XCTAssertEqual(watch.tick(now: 10, call: "a", sent: 2, received: 50), [], "a new stream counts from nothing")
  }

  func testABadNetworkDoesNotFillTheLog() {
    var watch = EngineAudioWatch()
    var lines: [String] = []
    for i in 0..<200 { lines += watch.tick(now: Double(i) * 0.5, call: "a", sent: 0, received: UInt64(i)) }
    XCTAssertEqual(lines.filter { $0.hasPrefix("audio gap") }.count, EngineAudioWatch.maxGaps)
    XCTAssertEqual(lines.last, "no more audio gaps are logged for this call")
  }

  func testTheFirstSoundIsSaidOnce() {
    var watch = EngineAudioWatch()
    let quiet = watch.tick(now: 0, call: "a", playLevel: -120)
    let loud = watch.tick(now: 0.4, call: "a", playLevel: -30) + watch.tick(now: 0.45, call: "a", playLevel: -30)
    XCTAssertEqual(quiet, ["audio stream running"])
    XCTAssertEqual(loud, ["first sound in the received audio, 400 ms after the stream"])
  }

  // MARK: The words

  func testTheLogNamesKindsOfPortAndTheScrubberLeavesTheLinesAlone() {
    XCTAssertEqual(EngineAudioWords.ports([.bluetoothHFP]), "bluetoothHFP")
    XCTAssertEqual(EngineAudioWords.ports([]), "none")
    XCTAssertEqual(EngineAudioWords.routeChange(4), "override")
    XCTAssertEqual(EngineAudioWords.routeChange(nil), "unknown")
    XCTAssertEqual(EngineAudioWords.interruption(type: 1, reason: nil), "began")
    XCTAssertEqual(EngineAudioWords.interruption(type: 0, reason: nil), "ended")
    XCTAssertEqual(EngineAudioWords.sinceMove(0.24), ", 240 ms after the move")
    XCTAssertEqual(EngineAudioWords.sinceMove(60), "")
    let scrubber = LogScrubber()
    for line in [
      "audio session: builtInReceiver, 48000 Hz, buffer 23 ms",
      "audio route changed (override): builtInReceiver -> builtInSpeaker, 240 ms after the move",
      "first audio packet received, 1250 ms after the stream", "audio gap to the network, about 1250 ms",
    ] {
      XCTAssertEqual(scrubber.scrub(line), line)
    }
  }

  // MARK: The source, which can't be compiled here

  private func source(_ name: String) throws -> String {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    return try String(contentsOf: package.appendingPathComponent("Sources/vp_linphone/\(name)"), encoding: .utf8)
  }

  func testLiblinphoneHearsTheRouteBeforeItStartsTheSound() throws {
    let s = try source("LinphoneEngine.swift")
    let route = try XCTUnwrap(s.range(of: "routes.activated(core: core)"))
    let start = try XCTUnwrap(s.range(of: "core?.activateAudioSession(activated: true)"))
    XCTAssertLessThan(route.lowerBound, start.lowerBound)
  }

  func testOnlyCallKitActivatesTheSessionAndNoPortNameIsLogged() throws {
    let s = try source("AudioRoutes.swift")
    XCTAssertFalse(s.contains("setActive("))
    for line in s.split(separator: "\n") where line.contains("log?(") {
      XCTAssertFalse(line.contains("portName"), String(line))
    }
  }
}
