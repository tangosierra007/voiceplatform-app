import XCTest

/// Real calls on a real iPhone against the test bench, with nobody touching it.
/// tool/ios/handset_ui.sh runs them, one at a time, and makes the bench ring at
/// the right moments; tool/ios/handset_ui.py has the bench's half of each test.
/// Each can run alone. How to: docs/ios/HANDSET_UI_TESTS.md.
///
/// XCTest's own faults (a button that went away) don't stop a test here, so that
/// the end of it, which hangs up, always runs.
@MainActor final class HandsetCallTests: XCTestCase {
  /// Opens the app, does the test, ends every call, keeps the times and, after a
  /// failure, a picture of our app.
  private func test(_ body: (Phone) throws -> Void) {
    continueAfterFailure = true
    // Without this XCTest closes by itself whatever lies over a button it wants to
    // tap, also a message or a call for the phone's owner.
    addUIInterruptionMonitor(withDescription: "nothing is closed by itself") { _ in true }
    let phone = Phone()
    var failure: Error?
    do {
      try phone.openApp()
      try body(phone)
    } catch {
      failure = error
      phone.note("FAILED \(error)")
      phone.takePicture()
    }
    if failure is Stop { phone.closeApp() } else { phone.endEveryCall() }
    phone.note("done")

    let times = XCTAttachment(string: phone.timeline)
    times.name = "timeline"
    times.lifetime = .keepAlways
    add(times)
    if let screenshot = phone.screenshot {
      let picture = XCTAttachment(screenshot: screenshot)
      picture.name = "our-app"
      picture.lifetime = .keepAlways
      add(picture)
    }
    if let failure { XCTFail("\(failure)") }
    for problem in phone.problems { XCTFail("\(problem)") }
  }

  /// 1. On a fresh install iOS asks its questions first. Then the echo for 40 s,
  /// with the speaker on at 10 s and off again at 25 s.
  func testEcho() {
    test { phone in
      try phone.dial("720")
      try phone.waitFor("the call connected", 20) { $0.call(1)?.talking == true }
      let answered = Date()
      try phone.stay(until: answered + 10)
      try phone.tap(.toSpeaker)
      try phone.waitFor("the speaker", 5) { $0.route == "speaker" }
      try phone.stay(until: answered + 25)
      try phone.tap(.toEarpiece)
      try phone.waitFor("the earpiece", 5) { $0.route == "earpiece" }
      try phone.stay(until: answered + 40)
      try phone.tap(.hangUp)
      try phone.waitFor("no call") { $0.calls.isEmpty }
    }
  }

  /// 2. Rung with the app open and answered on Apple's screen. iOS then opens our
  /// app. After 10 s iOS ends the call, as its End button would.
  func testAnswer() {
    test { phone in
      try phone.waitForRing()
      try self.answer(phone)
      try phone.showApp()
      try phone.waitFor("the call connected") { $0.call(1)?.talking == true }
      try phone.stay(until: Date() + 10)
      try phone.tap(.iOSEnd)
      try phone.waitFor("no call") { $0.calls.isEmpty }
    }
  }

  /// 3. Declined on Apple's screen.
  func testDecline() {
    test { phone in
      try phone.waitForRing()
      if !phone.has(.decline) { phone.openRingingScreen() }
      try phone.press(.decline)
      try phone.waitForNoRing(10)
      try phone.showApp()
      try phone.waitFor("no call") { $0.calls.isEmpty }
    }
  }

  /// 4. The caller gives up after 8 seconds. Nothing is pressed.
  func testCancelled() {
    test { phone in
      try phone.waitForRing()
      try phone.waitForNoRing(20)
      try phone.showApp()
      try phone.waitFor("no call") { $0.calls.isEmpty }
    }
  }

  /// 5. Mute and hold, asked of iOS and of our app in turn, so that each has to
  /// follow what the other did.
  func testMuteAndHold() {
    test { phone in
      try phone.waitForRing()
      try self.answer(phone)
      try phone.showApp()
      try phone.waitFor("the call connected") { $0.call(1)?.talking == true }

      let steps: [(button: Safety.AppButton, muted: Bool, held: Bool)] = [
        (.iOSMute, true, false), (.unmute, false, false), (.mute, true, false), (.iOSUnmute, false, false),
        (.iOSHold, false, true), (.resume, false, false), (.hold, false, true), (.iOSResume, false, false),
      ]
      for step in steps {
        try phone.tap(step.button)
        try phone.waitFor("the call \(step.muted ? "muted" : "not muted"), \(step.held ? "on hold" : "not on hold")") {
          $0.call(1).map { $0.muted == step.muted && $0.held == step.held && $0.talking != step.held } ?? false
        }
        try self.iOSAgrees(phone)
        // Long enough for a late change of mind to show.
        phone.pause(2)
        guard let call = phone.facts()?.call(1), call.muted == step.muted, call.held == step.held else {
          throw Problem(.call, "it didn't stay as \(step.button.rawValue) made it")
        }
      }
      try phone.tap(.hangUp)
      try phone.waitFor("no call") { $0.calls.isEmpty }
    }
  }

  private func iOSAgrees(_ phone: Phone) throws {
    try phone.waitFor("iOS with the same calls on hold", 5) { $0.calls.allSatisfy(\.iOSAgrees) }
  }

  /// 6. A second call while one is up: hold and answer on Apple's banner, swapped
  /// by iOS and back by our app, one ended by iOS and the other by our app.
  func testTwoCalls() {
    test { phone in
      try phone.waitForRing()
      try self.answer(phone)
      try phone.showApp()
      try phone.waitFor("the first call connected") { $0.call(1)?.talking == true }

      try phone.waitForRing(2)
      try self.answer(phone)
      try phone.showApp()
      try self.onlyHeard(phone, 2, held: 1)
      try phone.tap(.iOSSwap)
      try self.onlyHeard(phone, 1, held: 2)
      try phone.tap(.swap)
      try self.onlyHeard(phone, 2, held: 1)

      try phone.tap(.iOSEnd)
      try phone.waitFor("only the first call") { $0.calls.count == 1 && $0.call(1) != nil }
      try phone.tap(.hangUp)
      try phone.waitFor("no call") { $0.calls.isEmpty }
    }
  }

  private func onlyHeard(_ phone: Phone, _ up: Int, held: Int) throws {
    try phone.waitFor("call \(up) connected and call \(held) on hold", 15) {
      $0.call(up)?.talking == true && $0.call(held)?.held == true
    }
    try iOSAgrees(phone)
    phone.pause(3)
  }

  /// "Hold & Accept" where there is one; the banner's Accept does the same. Never
  /// "End & Accept", which isn't in `Safety`.
  private func answer(_ phone: Phone) throws {
    if !phone.has(.answer), !phone.has(.holdAndAnswer) { phone.openRingingScreen() }
    try phone.press(phone.has(.holdAndAnswer) ? .holdAndAnswer : .answer)
  }

  /// 7. A minute on the Home Screen with a call up. The bench has the sound.
  func testBackground() {
    test { phone in
      try phone.dial("720")
      try phone.waitFor("the call connected", 20) { $0.call(1)?.talking == true }
      try phone.stay(until: Date() + 5)
      try phone.leaveApp()
      let back = Date() + 60
      while Date() < back {
        phone.pause(2)
        guard phone.aliveInBackground else { throw Problem(.call, "iOS stopped the app in the background") }
      }
      phone.note("60 s in the background")
      try phone.showApp()
      try phone.waitFor("the call still connected", 5) { $0.call(1)?.talking == true }
      try phone.stay(until: Date() + 5)
      try phone.tap(.hangUp)
      try phone.waitFor("no call") { $0.calls.isEmpty }
    }
  }

  /// Not in the usual run: how long the first sound of a second call takes (IOS-70,
  /// docs/ios/HANDSET_UI_TESTS.md).
  func testTiming() { test(timing) }

  /// handset_ui.py rings as many times, and one more.
  private static let timedAnswers = 10

  /// One call stays up. A second one is answered with "Hold & Accept" and ended,
  /// ten times, and each time the first comes back. The ninth is swapped as well,
  /// and the tenth comes while the first is on the speaker. The caller of one more
  /// hangs up 0.2 s after the answer, in the middle of the change.
  private func timing(_ phone: Phone) throws {
    try phone.waitForRing()
    try self.answer(phone)
    try phone.showApp()
    try phone.waitFor("the first call connected") { $0.call(1)?.talking == true }

    for round in 1...Self.timedAnswers {
      let second = round + 1
      if round == Self.timedAnswers {
        try phone.tap(.toSpeaker)
        try phone.waitFor("the speaker", 5) { $0.route == "speaker" }
      }
      try phone.waitForRing(2)
      try self.answer(phone)
      try phone.showApp()
      try self.onlyHeard(phone, second, held: 1)
      if let route = phone.facts()?.route { phone.note("answer \(round) is on the \(route)") }
      if round == Self.timedAnswers - 1 {
        try phone.tap(.swap)
        try self.onlyHeard(phone, 1, held: second)
        try phone.tap(.swap)
        try self.onlyHeard(phone, second, held: 1)
      }
      try phone.tap(.hangUp)
      try self.firstComesBack(phone)
    }

    try phone.waitForRing(2)
    try self.answer(phone)
    try phone.showApp()
    try self.firstComesBack(phone)
    try phone.tap(.hangUp)
    try phone.waitFor("no call") { $0.calls.isEmpty }
  }

  private func firstComesBack(_ phone: Phone) throws {
    try phone.waitFor("only the first call, on hold") { $0.calls.count == 1 && $0.call(1)?.held == true }
    try phone.tap(.resume)
    try phone.waitFor("the first call back") { $0.call(1)?.talking == true }
    phone.pause(3)
  }
}
