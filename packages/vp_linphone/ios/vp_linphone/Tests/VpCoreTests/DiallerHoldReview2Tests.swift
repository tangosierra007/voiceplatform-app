import XCTest

@testable import VpCore

/// From a second look at IOS-74.
@MainActor final class DiallerHoldReview2Tests: XCTestCase {
  private typealias Leg = CallsTogether.Leg
  private func id(_ phone: CallsTogether, _ leg: Leg) throws -> String { try XCTUnwrap(phone.id(leg)) }
  private func isSplit(_ r: CallKitRequest) -> Bool { if case .group(_, nil) = r { return true } else { return false } }
  private func iOSHolds(_ phone: CallsTogether, _ leg: Leg, _ on: Bool = true) throws {
    phone.perform(.hold(try XCTUnwrap(phone.screen(leg)).id, on))
  }
  private func iOSMerges(_ phone: CallsTogether, _ a: Leg, _ b: Leg) throws {
    phone.perform(.group(try XCTUnwrap(phone.screen(a)).id, with: try XCTUnwrap(phone.screen(b)).id))
  }
  private func isLive(_ phone: CallsTogether, _ legs: Leg..., line: UInt = #line) {
    for leg in legs {
      XCTAssertEqual(phone.state(leg), .connected, line: line)
      XCTAssertEqual(phone.screen(leg)?.held, false, line: line)
      XCTAssertTrue(leg.hearsUs, line: line)
    }
    XCTAssertTrue(phone.isAudioActive, line: line)
    XCTAssertEqual(phone.faults, [], line: line)
  }
  private func isOnHold(_ phone: CallsTogether, _ legs: Leg..., line: UInt = #line) {
    for leg in legs {
      XCTAssertEqual(phone.state(leg), .heldByMe, line: line)
      XCTAssertEqual(phone.screen(leg)?.held, true, line: line)
      XCTAssertFalse(leg.hearsUs, line: line)
    }
    XCTAssertEqual(phone.faults, [], line: line)
  }

  /// Dropped as the dialler opened, merged again, in the app or on iOS's screen, and
  /// then resumed: iOS isn't asked to split what is merged now.
  func testMergedAgainAfterItWasDropped() throws {
    for onScreen in [false, true] {
      let phone = CallsTogether()
      let a = phone.up("201"), b = phone.up("202")
      phone.settle()
      try iOSHolds(phone, b)
      try iOSMerges(phone, b, a)
      phone.opensDiallerForEmergency()
      phone.settle()
      phone.emergency = false
      if onScreen { try iOSMerges(phone, a, b) } else { try phone.calls.merge(try id(phone, a), try id(phone, b)) }
      phone.settle()
      isOnHold(phone, a, b)
      try phone.calls.resume(try id(phone, a))
      XCTAssertFalse(phone.requests.contains(where: isSplit))
      phone.settle()
      isLive(phone, a, b)
      XCTAssertNotNil(phone.screen(a)?.group)
    }
  }

  /// The same with no dialler: beside a mobile call the merge on iOS's screen has failed.
  func testMergedAgainBesideAMobileCall() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    phone.mobileCall = true
    try iOSHolds(phone, b)
    try iOSMerges(phone, b, a)
    phone.clock.advance(11)
    phone.settle()
    phone.mobileCall = false
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.settle()
    isLive(phone, a, b)
    try phone.calls.hold(try id(phone, a))
    phone.settle()
    isOnHold(phone, a, b)
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    isLive(phone, a, b)
  }

  /// One of them leaves, and iOS has no merge left to undo.
  func testDroppedAndThenOneLeaves() throws {
    for firstLeaves in [false, true] {
      let phone = CallsTogether()
      let a = phone.up("201"), b = phone.up("202")
      phone.settle()
      try iOSHolds(phone, b)
      try iOSMerges(phone, b, a)
      phone.opensDiallerForEmergency()
      phone.settle()
      phone.emergency = false
      let (gone, last) = firstLeaves ? (a, b) : (b, a)
      phone.over(gone)
      phone.settle()
      if phone.state(last) == .connected { try phone.calls.hold(try id(phone, last)) }
      phone.settle()
      try phone.calls.resume(try id(phone, last))
      XCTAssertFalse(phone.requests.contains(where: isSplit), "\(firstLeaves)")
      phone.settle()
      isLive(phone, last)
    }
  }

  /// Another call that comes and goes meanwhile has nothing to do with it.
  func testDroppedAndThenAnotherCallIsRefused() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    try iOSHolds(phone, b)
    try iOSMerges(phone, b, a)
    phone.opensDiallerForEmergency()
    phone.settle()
    phone.emergency = false
    _ = try? phone.place("203", waits: false)
    XCTAssertFalse(phone.requests.contains { if case .start = $0 { return true } else { return false } }, "iOS said no")
    phone.settle()
    XCTAssertNotNil(phone.screen(a)?.group)
    try phone.calls.resume(try id(phone, b))
    phone.settle()
    XCTAssertNil(phone.screen(a)?.group)
    isLive(phone, b)
  }

  /// iOS says no to the one request that a tap on Resume makes: on hold in the app as
  /// well, and the next tap asks again.
  func testIOSRefusesTheResume() throws {
    for how in ["dialler", "mobile", "neither"] {
      let phone = CallsTogether()
      let a = phone.up("201")
      phone.settle()
      if how == "dialler" { phone.opensDiallerForEmergency() }
      phone.mobileCall = how == "mobile"
      try iOSHolds(phone, a)
      phone.settle()
      phone.emergency = false
      phone.refusesResumes = true
      for n in 1...2 {
        try phone.calls.resume(try id(phone, a))
        phone.settle()
        phone.clock.advance(60)
        phone.settle()
        isOnHold(phone, a)
        XCTAssertEqual(phone.resumesAsked, n, how)
      }
      phone.refusesResumes = false
      try phone.calls.resume(try id(phone, a))
      phone.settle()
      isLive(phone, a)
    }
  }

  /// And for the last one of a merge, which iOS had left on hold.
  func testIOSRefusesToLiftTheLastOne() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    phone.refusesResumes = true
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.settle()
    XCTAssertTrue(a.hearsUs && b.hearsUs && phone.isAudioActive)
    phone.over(b)
    phone.settle()
    isOnHold(phone, a)
    phone.refusesResumes = false
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    isLive(phone, a)
  }

  /// Resume while the merge waits, and iOS says no. The other one leaves: it isn't asked
  /// again for that tap.
  func testOneTapForAMergeAndItsLastOne() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.mobileCall = true
    let b = phone.invited("202")
    phone.perform(.answer(try XCTUnwrap(phone.screen(b)).id))
    phone.refusesResumes = true
    XCTAssertEqual(a.state, .pausing)
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    XCTAssertTrue(a.hearsUs && b.hearsUs && phone.isAudioActive)
    XCTAssertEqual(phone.resumesAsked, 1)
    phone.over(b)
    phone.settle()
    XCTAssertEqual(phone.resumesAsked, 1)
    isOnHold(phone, a)
  }

  /// A merge is bringing it back, the other one leaves, and somebody taps Resume. The
  /// dialler opens, and only then its far end says no: nothing goes out again.
  func testAResumeThatIsRefusedBehindTheDialler() throws {
    let phone = CallsTogether()
    let a = phone.up("201"), b = phone.up("202")
    phone.settle()
    try phone.calls.hold(try id(phone, b))
    phone.settle()
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.performRequests()
    phone.over(b)
    XCTAssertEqual(a.state, .resuming)
    phone.turn()
    try phone.calls.resume(try id(phone, a))
    phone.opensDiallerForEmergency()
    phone.answers(a, false)
    phone.settle()
    isOnHold(phone, a)
  }

  /// A Resume that has done its work doesn't count for a later hold.
  func testATapCountsOnce() throws {
    let phone = CallsTogether()
    let a = phone.up("201")
    phone.settle()
    phone.opensDiallerForEmergency()
    phone.emergency = false
    try iOSHolds(phone, a)
    phone.settle()
    try iOSHolds(phone, a, false)
    phone.settle()
    isLive(phone, a)
    let before = phone.resumesAsked
    try iOSHolds(phone, a)
    for _ in 0..<2 { phone.answers(a, false) }
    phone.settle()
    XCTAssertEqual(phone.resumesAsked, before)
    isOnHold(phone, a)
  }

  /// Both on hold for a mobile call, and merged: they wait for Resume. Without one the
  /// merge brings them back.
  func testMergedWithBothOnHold() throws {
    for mobile in [false, true] {
      let phone = CallsTogether()
      let a = phone.up("201"), b = phone.up("202")
      phone.settle()
      phone.mobileCall = mobile
      try iOSHolds(phone, b)
      phone.settle()
      try phone.calls.merge(try id(phone, a), try id(phone, b))
      phone.settle()
      if mobile {
        isOnHold(phone, a, b)
        try phone.calls.resume(try id(phone, a))
        phone.settle()
      }
      isLive(phone, a, b)
    }
  }

  /// iOS's screen goes on showing a merge that failed beside a mobile call, until a Resume.
  func testAMergeThatFailsBesideAMobileCall() throws {
    for mobile in [false, true] {
      let phone = CallsTogether()
      let a = phone.up("201"), b = phone.up("202")
      phone.settle()
      phone.mobileCall = mobile
      try phone.calls.resume(try id(phone, a))
      phone.performRequests()
      try iOSMerges(phone, a, b)
      phone.clock.advance(11)
      for leg in [a, b] { for _ in 0..<2 { phone.answers(leg) } }
      phone.settle()
      XCTAssertEqual(phone.screen(a)?.group != nil, mobile)
      isOnHold(phone, a, b)
      try phone.calls.resume(try id(phone, a))
      phone.settle()
      XCTAssertNil(phone.screen(a)?.group)
      isLive(phone, a)
      isOnHold(phone, b)
    }
  }

  /// One of ours that rang as the dialler opened, or began soon after, waits for a tap as
  /// well, whatever iOS lists. Half an hour later none does.
  func testACallThatBeginsAfterTheDialler() throws {
    for (when, asked) in [("rang", 0), ("soon", 0), ("29 minutes", 0), ("30 minutes", 1)] {
      let phone = CallsTogether()
      phone.listsDialler = false
      var a = phone.invited("201")
      phone.opensDiallerForEmergency()
      if when != "rang" { phone.over(a) }
      phone.turn()
      if when.hasSuffix("minutes") { phone.clock.advance(when == "29 minutes" ? 29 * 60 : 30 * 60) }
      if when != "rang" { a = phone.invited("202") }
      phone.emergency = false
      phone.perform(.answer(try XCTUnwrap(phone.screen(a)).id))
      phone.settle()
      isLive(phone, a)
      try iOSHolds(phone, a)
      for _ in 0..<2 { phone.answers(a, false) }
      phone.settle()
      XCTAssertEqual(phone.resumesAsked, asked, when)
      if asked == 0 { isOnHold(phone, a) } else { isLive(phone, a) }
      if asked == 0 { try phone.calls.resume(try id(phone, a)) }
      phone.settle()
      isLive(phone, a)
    }
  }

  /// The dialler was opened and cancelled. A new call is answered in the app, or placed,
  /// held and resumed as ever, and two of them are merged.
  func testNewCallsAfterACancelledDialler() throws {
    let phone = CallsTogether()
    phone.listsDialler = false
    phone.opensDiallerForEmergency()
    phone.emergency = false
    let a = phone.invited("201")
    try phone.calls.answer(try id(phone, a))
    phone.settle()
    isLive(phone, a)
    for on in [true, false] {
      try iOSHolds(phone, a, on)
      phone.settle()
    }
    isLive(phone, a)
    _ = try phone.place("202", waits: false)
    phone.performRequests()
    let b = try XCTUnwrap(phone.legs.last)
    for _ in 0..<3 { phone.answers(b) }
    phone.settle()
    isLive(phone, b)
    isOnHold(phone, a)
    try phone.calls.merge(try id(phone, a), try id(phone, b))
    phone.settle()
    XCTAssertTrue(a.hearsUs && b.hearsUs && phone.isAudioActive)
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
    // The price: one tap for the last one.
    phone.over(b)
    phone.settle()
    isOnHold(phone, a)
    try phone.calls.resume(try id(phone, a))
    phone.settle()
    isLive(phone, a)
  }
}
