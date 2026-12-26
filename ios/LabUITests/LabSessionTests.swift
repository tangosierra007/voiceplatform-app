import XCTest

/// Drives the VoicePlatform app through a lab session on a real iPhone, or in a
/// simulator, as a person would: sign in, two calls, close and open, sign out.
/// tool/ios/open_debug.sh opens the app. Run it with xcodebuild, scheme LabSession,
/// and always with `-collect-test-diagnostics never`: a failed test otherwise
/// collects diagnostics from the whole phone.
///
/// The app isn't launched from here: a debug build only opens with a debugger, so
/// open_debug.sh starts it and this attaches to it. That is also why there are two
/// parts, with the app opened again in between.
///
/// It dials `allowed` and nothing else, and reads the number back from the
/// keypad before it presses Call.
final class LabSessionTests: XCTestCase {
  private static let allowed: Set<String> = ["*43", "202"]

  private let app = XCUIApplication(bundleIdentifier: "au.com.voiceplatform.app")
  private let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
  private let env = ProcessInfo.processInfo.environment

  override func setUp() {
    continueAfterFailure = false
    app.activate()
    XCTAssert(app.wait(for: .runningForeground, timeout: 20), "the app isn't open")
  }

  override func tearDown() {
    guard let run = testRun, run.failureCount > 0 else { return }
    // The app's own window only, never the rest of the phone.
    if app.state == .runningForeground {
      note("SCREEN " + labels().joined(separator: " | "))
      let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
      shot.lifetime = .keepAlways
      add(shot)
      if anything("Hang up").exists { anything("Hang up").tap() }
    }
  }

  /// The build's own guard (VP_DIAL_ONLY) refuses a number that isn't on its list.
  /// For the bench only: 701 is one of its test numbers.
  func testPart0TheGuardRefuses701() {
    if !signedIn(within: 5) { signIn() }
    step("signed in, status Available")
    enter("701")
    anything("Call").tap()
    XCTAssert(wait(for: first(NSPredicate(format: "label CONTAINS %@", "This test build can't call that number")), 5),
      "it didn't refuse 701")
    XCTAssertFalse(anything("Hang up").exists, "a call screen opened for 701")
    step("701 refused")
  }

  /// Steps 1 to 5: sign in, *43, 202, home screen and back, close.
  func testPart1SignInAndCalls() {
    if !signedIn(within: 5) { signIn() }
    step("signed in, status Available")

    call("*43")
    pause(30)
    toggle("Speaker", on: true)
    pause(4)
    toggle("Speaker", on: false)
    pause(4)
    toggle("Mute", on: true)
    pause(3)
    toggle("Mute", on: false)
    pause(3)
    toggle("Hold", on: true)
    pause(4)
    toggle("Hold", on: false)
    pause(4)
    hangUp()
    step("*43 done")

    call("202")
    pause(8)
    hangUp()
    step("202 done")

    XCUIDevice.shared.press(.home)
    pause(8)
    app.activate()
    XCTAssert(signedIn(within: 15), "not signed in after the home screen")
    step("back from the home screen, signed in")

    pause(4)
    app.terminate()
    step("closed")
  }

  /// Steps 6 and 7, with the app opened again: still signed in, sign out, sign in.
  func testPart2OpenedAgain() {
    XCTAssert(signedIn(within: 20), "not signed in after closing and opening")
    step("opened again, still signed in")
    pause(4)
    signOut()
    step("signed out")
    pause(6)
    signIn()
    step("signed in a second time")
    pause(6)
    signOut()
    step("signed out at the end")
  }

  /// Each switch makes liblinphone's audio threads log at the same moment, which
  /// once crashed the app. *43 again and again, the speaker every 2 to 3 s.
  /// For the bench only: not one of the lab session's steps.
  func testSpeakerSwitching() {
    if !signedIn(within: 5) { signIn() }
    for round in 1...5 {
      call("*43")
      for _ in 1...8 {
        pause(1.5)
        toggle("Speaker", on: true)
        pause(1.5)
        toggle("Speaker", on: false)
      }
      hangUp()
      step("call \(round) done, 16 switches")
      pause(2)
    }
  }

  // The lab session, one step in each test.
  // None of them signs in by itself: a second code would be asked for by mistake.
  // The address comes in LAB_EMAIL and the code in LAB_CODE, never from this file.

  func testStep01aAskForTheCode() throws {
    let email = try XCTUnwrap(env["LAB_EMAIL"], "no LAB_EMAIL")
    XCTAssert(wait(for: anything("Email me a sign-in link"), 15), "no sign-in screen")
    // Once only: requests are limited, and only the newest code counts.
    askForCode(email, tries: 1)
    step("1 code asked for")
  }

  func testStep01bEnterTheCode() throws {
    let code = try XCTUnwrap(env["LAB_CODE"], "no LAB_CODE")
    XCTAssert(code.count == 6 && code.allSatisfy(\.isNumber), "the code isn't six digits")
    XCTAssert(anything("Check your email").waitForExistence(timeout: 5), "the code screen is gone, so is the code")
    enterCode(code)
    step("1 signed in, status Available")
  }

  func testStep02OpenedAgain() {
    XCTAssert(signedIn(within: 20), "not signed in after closing and opening")
    pause(6)
    stillSignedIn()
    step("2 opened again, still signed in")
  }

  func testStep04Echo() {
    mustBeSignedIn()
    call("*43")
    encrypted()
    pause(14)
    toggle("Speaker", on: true)
    pause(19)
    toggle("Speaker", on: false)
    // The platform ends it at 60 seconds.
    let limit = Date(timeIntervalSinceNow: 45)
    while anything("Hang up").exists, Date() < limit { usleep(300_000) }
    let ended = !anything("Hang up").exists
    if !ended { hangUp() }
    XCTAssert(ended, "*43 didn't end by itself")
    step("4 *43 ended by itself")
  }

  func testStep05MuteHoldTones() {
    mustBeSignedIn()
    call("*43")
    encrypted()
    pause(4)
    toggle("Mute", on: true)
    pause(5)
    toggle("Mute", on: false)
    pause(3)
    toggle("Hold", on: true)
    pause(10)
    toggle("Hold", on: false)
    pause(5)
    anything("Keypad").tap()
    XCTAssert(wait(for: anything("Hide keypad"), 5), "no keypad in the call")
    for digit in "123" { key(digit).tap(); pause(0.5) }
    anything("Hide keypad").tap()
    XCTAssert(wait(for: anything("Hang up"), 5), "the call is gone after the tones")
    hangUp()
    step("5 mute, hold and tones done")
  }

  func testStep06Extension202() {
    mustBeSignedIn()
    call("202")
    encrypted()
    pause(10)
    hangUp()
    step("6 202 done")
  }

  func testStep07HomeDuringACall() {
    mustBeSignedIn()
    call("*43")
    pause(5)
    XCUIDevice.shared.press(.home)
    pause(20)
    app.activate()
    XCTAssert(wait(for: anything("Hang up"), 5), "the call didn't last through the home screen")
    pause(3)
    hangUp()
    step("7 20 s on the home screen, the call went on")
  }

  /// Looks only. Nothing on these pages is opened, played or changed. Voicemail,
  /// inside Recents, is left out: a shared box belongs to other people too.
  func testStep09Lists() {
    mustBeSignedIn()
    for name in ["Recents", "Contacts", "Me"] {
      tab(name).tap()
      pause(5)
      let trouble = first(NSPredicate(format: "label CONTAINS[c] \"didn't load\" OR label CONTAINS[c] \"couldn't\" OR label CONTAINS[c] \"try again\""))
      step("9 \(name): \(trouble.exists ? "AN ERROR IS SHOWN" : "no error shown")")
    }
    tab("Keypad").tap()
  }

  func testStep10CallLogs() {
    mustBeSignedIn()
    tab("Me").tap()
    let send = first(NSPredicate(format: "label BEGINSWITH 'Send call logs to support'"))
    for _ in 1...8 where !(send.exists && send.isHittable) { app.swipeUp() }
    XCTAssert(send.exists && send.isHittable, "no Send call logs to support")
    send.tap()
    let answer = first(NSPredicate(format: "label BEGINSWITH 'Sent. Quote'"))
    XCTAssert(wait(for: answer, 20), "no reference")
    step("10 \(answer.label)")
    tab("Keypad").tap()
  }

  func testStep11SignOut() {
    mustBeSignedIn()
    signOut()
    step("11 signed out")
  }

  private func mustBeSignedIn() {
    // The status is on the Keypad page only. A step that failed may have left
    // another page open.
    if !anything("Status: Available").exists { tab("Keypad").tap() }
    XCTAssert(signedIn(within: 15), "not signed in")
  }

  private func encrypted() {
    XCTAssert(wait(for: first(NSPredicate(format: "label CONTAINS 'ENCRYPTED'")), 5), "the call doesn't say ENCRYPTED")
    step("ENCRYPTED")
  }

  // The device signature, against the mock server with `--access-seconds 60`.
  // The mock prints whether each signature was right: read its log as well.

  /// The access token runs out, so opening Recents needs a signed refresh.
  func testSignature1Refresh() {
    if !signedIn(within: 5) { signIn() }
    step("signed in, status Available")
    pause(70)
    tab("Recents").tap()
    pause(6)
    stillSignedIn()
    step("70 s later, Recents opened, still signed in")
    app.terminate()
    step("closed")
  }

  /// Opened again: a refresh at the start. Leaves the app open and signed in.
  func testSignature2OpenedAgain() {
    XCTAssert(signedIn(within: 20), "not signed in after closing and opening")
    pause(6)
    stillSignedIn()
    step("opened again, still signed in")
  }

  /// Run while the server doesn't answer. The app is closed before the server
  /// goes on, so the sign-out can only reach it from the next start.
  func testSignature3SignOutWithNoAnswer() {
    XCTAssert(signedIn(within: 10), "not signed in")
    signOut()
    step("signed out with no answer from the server")
    pause(3)
    app.terminate()
    step("closed")
  }

  /// The server answers again and the app was opened: it sends the kept sign-out.
  func testSignature4SignInAfterwards() {
    XCTAssert(wait(for: anything("Email me a sign-in link"), 20), "no sign-in screen")
    pause(6)
    step("opened again, signed out")
    signIn()
    step("signed in again")
  }

  private func stillSignedIn() {
    tab("Keypad").tap()
    XCTAssert(signedIn(within: 10), "signed out")
  }

  // MARK: - what a person does

  private func signIn() {
    XCTAssert(wait(for: anything("Email me a sign-in link"), 15), "no sign-in screen")
    // The first try may fail: iOS asks about the local network during it.
    askForCode(env["LAB_EMAIL"] ?? "ava@democo.example", tries: 3)
    enterCode(env["LAB_CODE"] ?? "123456")
  }

  private func askForCode(_ email: String, tries: Int) {
    let field = app.textFields.firstMatch
    field.tap()
    type(email, into: field)
    for _ in 1...tries where !anything("Check your email").exists {
      let send = anything("Email me a sign-in link")
      if send.exists { send.tap() }
      _ = wait(for: anything("Check your email"), 8)
    }
    XCTAssert(anything("Check your email").exists, "no code screen")
  }

  private func enterCode(_ digits: String) {
    let code = app.textFields.firstMatch
    if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { code.tap() }
    code.typeText(digits)
    XCTAssert(signedIn(within: 20), "not signed in after the code")
  }

  private func signOut() {
    tab("Me").tap()
    let button = anything("Sign out")
    // A page that still moves, or a button outside it, can't say if it can be hit.
    func ready() -> Bool {
      button.exists && !button.frame.isEmpty && app.frame.contains(button.frame) && button.isHittable
    }
    for _ in 1...8 where !ready() {
      app.swipeUp()
      usleep(700_000)
    }
    button.tap()
    XCTAssert(wait(for: anything("Cancel"), 5), "it didn't ask before signing out")
    let all = app.buttons.matching(NSPredicate(format: "label == 'Sign out'"))
    all.element(boundBy: all.count - 1).tap()
    XCTAssert(wait(for: anything("Email me a sign-in link"), 15), "still signed in")
  }

  private func call(_ number: String) {
    guard Self.allowed.contains(number) else { return XCTFail("not a number this test may call") }
    enter(number)
    anything("Call").tap()
    XCTAssert(wait(for: first(NSPredicate(format: "label BEGINSWITH 'Call time'")), 30), "\(number) didn't connect")
    step("\(number) connected")
  }

  /// Types it on the empty keypad and reads it back. Stops the test if it differs.
  private func enter(_ number: String) {
    tab("Keypad").tap()
    for _ in 1...30 where anything("Delete").exists { anything("Delete").tap() }
    XCTAssert(wait(for: anything("No number entered"), 5), "the keypad isn't empty")
    for digit in number { key(digit).tap() }
    let shown = first(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", number, number + ", "))
    // continueAfterFailure is off: a failure here ends the test, before Call.
    XCTAssert(wait(for: shown, 5), "the keypad doesn't show \(number)")
    note("DIAL \(number), the keypad shows it")
  }

  private func hangUp() {
    anything("Hang up").tap()
    let deadline = Date(timeIntervalSinceNow: 10)
    while anything("Hang up").exists, Date() < deadline { usleep(200_000) }
    XCTAssertFalse(anything("Hang up").exists, "the call screen is still there")
  }

  private func toggle(_ name: String, on: Bool) {
    let control = anything(name)
    XCTAssert(wait(for: control, 5) && control.isEnabled, "\(name) can't be pressed")
    control.tap()
    let wanted = on ? "1" : "0"
    let deadline = Date(timeIntervalSinceNow: 6)
    while control.value as? String != wanted, Date() < deadline { usleep(100_000) }
    XCTAssertEqual(control.value as? String, wanted, "\(name) didn't change")
    step("\(name) \(on ? "on" : "off")")
  }

  // MARK: - finding things

  private func first(_ predicate: NSPredicate) -> XCUIElement {
    app.descendants(matching: .any).matching(predicate).firstMatch
  }

  /// Flutter's widgets, by what VoiceOver says.
  private func anything(_ label: String) -> XCUIElement {
    first(NSPredicate(format: "label == %@", label))
  }

  private func tab(_ name: String) -> XCUIElement {
    let found = first(NSPredicate(format: "label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
      name, name + ",", name + "\n"))
    XCTAssert(wait(for: found, 10), "no \(name) tab")
    return found
  }

  /// A key of the keypad or of the one in a call. Only a button: the digits typed so
  /// far are a text above the keys, and after one 1 that text is "1" too. On 23 Dec
  /// the second of two taps on 1 went there (the log: `affecting "1" StaticText`).
  private func key(_ digit: Character) -> XCUIElement {
    let named = ["*": "Star", "#": "Hash", "0": "0, hold for plus"][digit] ?? "\(digit)"
    return app.buttons.matching(
      NSPredicate(format: "label == %@ OR label == %@ OR label BEGINSWITH %@", named, "\(digit)", "\(digit) ")
    ).firstMatch
  }

  private func signedIn(within seconds: TimeInterval) -> Bool {
    wait(for: anything("Status: Available"), seconds)
  }

  /// Waits for it, and answers what iOS or the app asks meanwhile.
  private func wait(for element: XCUIElement, _ seconds: TimeInterval) -> Bool {
    let deadline = Date(timeIntervalSinceNow: seconds)
    repeat {
      answerPrompts()
      if element.exists { return true }
      usleep(300_000)
    } while Date() < deadline
    return element.exists
  }

  /// Yes to the local network and the microphone. No to notifications: a lab
  /// session has no push. Anything else stops the test, unanswered.
  private func answerPrompts() {
    if anything("Turn on notifications?").exists { anything("Not now").tap() }
    let alert = system.alerts.firstMatch
    guard alert.exists else { return }
    let text = alert.label
    note("PROMPT \(text)")
    if text.localizedCaseInsensitiveContains("local network") || text.localizedCaseInsensitiveContains("devices on your")
      || text.localizedCaseInsensitiveContains("microphone") {
      alert.buttons["Allow"].firstMatch.tap()
    } else {
      XCTFail("iOS asks something this test doesn't answer: \(text)")
    }
  }

  private func type(_ text: String, into field: XCUIElement) {
    if let old = field.value as? String, !old.isEmpty {
      field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
    }
    field.typeText(text)
  }

  private func labels() -> [String] {
    app.descendants(matching: .any).allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }
  }

  private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

  private func step(_ text: String) { note("STEP \(text)") }

  private func note(_ text: String) {
    let time = DateFormatter()
    time.dateFormat = "HH:mm:ss.SSS"
    print("LAB \(time.string(from: Date())) \(text.replacingOccurrences(of: "\n", with: " / "))")
  }
}
