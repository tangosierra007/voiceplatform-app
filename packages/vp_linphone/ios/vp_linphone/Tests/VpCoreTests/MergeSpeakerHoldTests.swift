import XCTest

@testable import VpCore

/// Merged on an iPhone, 29 December 2026, with the speaker on: the sound went to
/// the earpiece, and the person had to tap Speaker again.
@MainActor final class MergeSpeakerHoldTests: XCTestCase {
  /// The first is on hold and the second live. Merged on Apple's screen, either of
  /// the two can be the one that is named first.
  private enum Way: CaseIterable { case app, appleHeldFirst, appleLiveFirst }

  private func merged(_ way: Way, speaker: Bool) throws -> (CallsTogether, CallsTogether.Leg, CallsTogether.Leg) {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    phone.isOnSpeaker = speaker
    let held = try XCTUnwrap(phone.screen(a)).id, live = try XCTUnwrap(phone.screen(b)).id
    switch way {
    case .app: try phone.calls.merge(try XCTUnwrap(phone.id(a)), try XCTUnwrap(phone.id(b)))
    case .appleHeldFirst: XCTAssertTrue(phone.perform(.group(held, with: live)))
    case .appleLiveFirst: XCTAssertTrue(phone.perform(.group(live, with: held)))
    }
    return (phone, a, b)
  }

  func testTheSpeakerStaysOnThroughAMerge() throws {
    for way in Way.allCases {
      for speaker in [true, false] {
        let (phone, a, b) = try merged(way, speaker: speaker)
        phone.settle()
        XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected], "\(way)")
        XCTAssertEqual(phone.isOnSpeaker, speaker, "\(way)")
      }
    }
  }

  /// It is for the moment of the merge alone.
  func testHoldAndResumeAfterItDontTurnTheSpeakerOn() throws {
    let (phone, a, _) = try merged(.app, speaker: true)
    phone.settle()
    phone.isOnSpeaker = false
    let id = try XCTUnwrap(phone.id(a))
    try phone.calls.hold(id)
    phone.settle()
    try phone.calls.resume(id)
    phone.settle()
    XCTAssertFalse(phone.isOnSpeaker, "the person chose the earpiece after the merge")
  }

  /// Hold in the app goes to the engine itself and waits for nothing of Apple's: at
  /// every moment after a merge nobody hears us, and both screens say so.
  func testHoldInTheAppAfterAMergeIsNeverSwallowed() throws {
    for way in Way.allCases {
      for drops in [false, true] {
        for steps in 0...8 {
          for onFirst in [true, false] {
            let what = "\(way), drops \(drops), \(steps) steps, on the first \(onFirst)"
            let (phone, a, b) = try merged(way, speaker: false)
            phone.dropsWhatChangesNothing = drops
            for i in 0..<steps { i.isMultiple(of: 2) ? phone.performOne() : phone.turn() }
            try phone.calls.hold(try XCTUnwrap(phone.id(onFirst ? a : b)))
            XCTAssertFalse(a.hearsUs || b.hearsUs, "at once: \(what)")
            phone.settle()
            XCTAssertFalse(a.hearsUs || b.hearsUs, what)
            XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .heldByMe], what)
            XCTAssertEqual([phone.screen(a)?.held, phone.screen(b)?.held], [true, true], what)
            XCTAssertEqual(phone.faults, [], what)
          }
        }
      }
    }
  }
}
