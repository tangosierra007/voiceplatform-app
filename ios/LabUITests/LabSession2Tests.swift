import XCTest

/// A longer lab session, one step in each test. The app on a real iPhone, signed
/// in already, calls and is called inside the lab.
///
/// - **Nobody signs in here.** That is LabSessionTests' steps 1a and 1b.
/// - **No number is in this file.** They come in LAB_ECHO, LAB_ANSWERS, LAB_SECOND
///   and LAB_GROUP, and `LabNumber` checks each against the build's list.
/// - **A call is answered or declined in our own app,** which only the lab can ring,
///   and only for a caller in LAB_CALLERS. Apple's screen is touched in step 9 alone.
/// - "RING NOW" in the output is the moment for the far end to call.
///
/// The app isn't launched from here: tool/ios/open_debug.sh does that. Always run it
/// with `-collect-test-diagnostics never`.
final class LabSession2Tests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "au.com.voiceplatform.app")
  private let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
  private let callScreen = XCUIApplication(bundleIdentifier: "com.apple.InCallService")
  private let env = ProcessInfo.processInfo.environment

  /// Somebody we don't know is calling: nothing is pressed any more.
  private var handsOff = false

  override func setUp() {
    continueAfterFailure = false
    // Without this XCTest closes whatever lies over a button by itself, also a
    // private call or message.
    addUIInterruptionMonitor(withDescription: "nothing is closed by itself") { _ in true }
    XCTAssert(app.state != .notRunning, "the app isn't open: tool/ios/open_debug.sh")
    app.activate()
    XCTAssert(app.wait(for: .runningForeground, timeout: 20), "the app isn't in front")
    if !name.contains("testWhatTheKeypadSays") { mustBeSignedIn() }
    XCTAssertFalse(anything("Hang up").exists, "a call is still up")
  }

  override func tearDown() {
    guard let run = testRun, run.failureCount > 0, !handsOff, app.state == .runningForeground else { return }
    note("SCREEN " + labels().joined(separator: " | "))
    // Our app's window, and only when no call or question lies over it.
    if !system.alerts.firstMatch.exists, appleButton(Self.anyAccept) == nil {
      let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
      shot.lifetime = .keepAlways
      add(shot)
    }
    // Out of the transfer page or an incoming call first: neither has Hang up.
    for name in ["Cancel", "Decline"] where anything(name).exists && !anything("Hang up").exists { anything(name).tap() }
    for _ in 1...4 where anything("Hang up").waitForExistence(timeout: 2) {
      anything("Hang up").tap()
      pause(1)
    }
  }

  // MARK: - calls out

  func testStep02CallsOut() throws {
    for name in ["LAB_ECHO", "LAB_ANSWERS", "LAB_SECOND", "LAB_GROUP"] {
      if name == "LAB_GROUP", (env[name] ?? "").isEmpty { continue }
      try call(LabNumber(name, in: env))
      pause(8)
      hangUp()
      step("2 \(name) done")
      pause(2)
    }
  }

  // MARK: - calls in

  func testStep03IncomingAnswered() {
    ring("one call, and stay on the line")
    anything("Answer").tap()
    connected()
    pause(10)
    hangUp()
    step("3 answered in the app, 10 s, ended here")
  }

  func testStep04IncomingDeclined() {
    ring("one call, and let it ring")
    anything("Decline").tap()
    ringingStops(within: 5)
    XCTAssertFalse(anything("Hang up").exists, "a call is up after Decline")
    mustBeSignedIn()
    step("4 declined")
  }

  func testStep05IncomingCancelled() {
    ring("one call, and hang up after 8 s. Nobody answers")
    ringingStops(within: 40)
    XCTAssertFalse(anything("Hang up").exists, "a call is up after the caller gave up")
    XCTAssertNil(appleButton(Self.anyAccept), "Apple's screen still rings")
    mustBeSignedIn()
    step("5 the caller gave up, and the ringing stopped")
  }

  // MARK: - one call

  func testStep06HoldAndResume() throws {
    try call(LabNumber("LAB_ANSWERS", in: env))
    pause(5)
    note("HOLD 1: the far end hears the platform's hold music for 15 s")
    toggle("Hold", on: true)
    pause(15)
    toggle("Hold", on: false)
    note("RESUMED: the far end hears the iPhone again")
    pause(8)
    toggle("Hold", on: true)
    pause(4)
    toggle("Hold", on: false)
    pause(4)
    hangUp()
    step("6 held and resumed twice")
  }

  // MARK: - a second call comes in

  func testStep07SecondCallHoldAndAccept() throws {
    try call(LabNumber("LAB_ANSWERS", in: env))
    ring("a second call, and stay on the line")
    anything("Answer").tap()
    connected()
    XCTAssert(wait(for: heldBar, 8), "the first call isn't shown on hold")
    step("7 second call up, the first on hold")
    pause(6)
    endOneOfTwo()
    resumeIfHeld()
    pause(4)
    hangUp()
    step("7 back on the first call, and ended")
  }

  func testStep08SecondCallDeclined() throws {
    try call(LabNumber("LAB_ANSWERS", in: env))
    ring("a second call, and let it ring")
    anything("Decline").tap()
    ringingStops(within: 5)
    connected()
    XCTAssertFalse(heldBar.exists, "a call is on hold")
    XCTAssertEqual(anything("Hold").value as? String, "0", "the first call was put on hold")
    pause(5)
    hangUp()
    step("8 second call declined, the first went on")
  }

  /// "End & Accept" is Apple's button: our own screen has none. A test may not find
  /// it, and then a person presses it.
  func testStep09SecondCallEndAndAccept() throws {
    try call(LabNumber("LAB_ANSWERS", in: env))
    ring("a second call, and stay on the line")
    if let button = endAndAccept() {
      note("press \(button.label) on Apple's screen")
      button.tap()
    } else if env["LAB_PERSON"] == "1" {
      note("PERSON: press End & Accept on the iPhone, within 25 s")
    } else {
      anything("Decline").tap()
      connected()
      hangUp()
      throw XCTSkip("Apple's End & Accept can't be found: a person has to press it (LAB_PERSON=1)")
    }
    ringingStops(within: 25)
    app.activate()
    connected()
    XCTAssertFalse(heldBar.exists, "the first call is on hold, not ended")
    pause(6)
    hangUp()
    step("9 the first call ended, the second answered")
  }

  // MARK: - two calls, both made here

  func testStep10Swap() throws {
    try twoCalls()
    for turn in 1...2 {
      let before = heldBar.label
      heldBar.tap()
      let limit = Date(timeIntervalSinceNow: 10)
      while !heldBar.exists || heldBar.label == before, Date() < limit { usleep(200_000) }
      XCTAssert(heldBar.exists && heldBar.label != before, "swap \(turn) didn't change the call on hold")
      // The bar changes first, the button when the resumed call has answered.
      let changed = Date()
      while anything("Hold").value as? String != "0", Date().timeIntervalSince(changed) < 5 { usleep(200_000) }
      XCTAssertEqual(anything("Hold").value as? String, "0", "the call on the screen is on hold")
      note("the Hold button followed after \(String(format: "%.1f", Date().timeIntervalSince(changed))) s")
      step("10 swap \(turn)")
      pause(5)
    }
    endOneOfTwo()
    resumeIfHeld()
    hangUp()
    step("10 both ended")
  }

  func testStep11BlindTransfer() throws {
    try call(LabNumber("LAB_ANSWERS", in: env))
    pause(5)
    try pickTransferTarget(LabNumber("LAB_SECOND", in: env))
    let aimed = still(anything("Send now"), "after the pick")
    anything("Send now").tap()
    sent(aimed)
    noCallLeft("the transfer didn't end our call")
    mustBeSignedIn()
    note("CHECK NOW: the two far ends are talking to each other. The platform ends that call")
    step("11 sent on, our call is over")
  }

  func testStep12AttendedTransfer() throws {
    try call(LabNumber("LAB_ANSWERS", in: env))
    pause(5)
    let target = try LabNumber("LAB_SECOND", in: env)
    pickTransferTarget(target)
    note("DIAL LAB_SECOND, from Talk first")
    first(NSPredicate(format: "label BEGINSWITH 'Talk to ' AND label ENDSWITH ' first'")).tap()
    let complete = anything("Complete transfer")
    XCTAssert(wait(for: complete, 30), "no second call to transfer to")
    connected()
    XCTAssert(heldBar.label.contains("to transfer"), "the first call isn't waiting for the transfer")
    pause(6)
    XCTAssert(complete.isEnabled, "Complete transfer can't be pressed")
    complete.tap()
    noCallLeft("the transfer didn't end our calls")
    mustBeSignedIn()
    note("CHECK NOW: the two far ends are talking to each other. The platform ends that call")
    step("12 talked first, then joined them")
  }

  func testStep13MergeThreeWays() throws {
    try twoCalls()
    XCTAssert(wait(for: anything("Merge"), 5) && anything("Merge").isEnabled, "Merge can't be pressed")
    anything("Merge").tap()
    note("MERGED: for 15 s each far end hears the other one and the iPhone")
    pause(15)
    let refused = first(NSPredicate(format: "label CONTAINS %@", "Couldn't merge"))
    XCTAssertFalse(refused.exists, "the merge was refused")
    XCTAssert(anything("Hang up").exists, "the calls are gone")
    endEveryCall()
    step("13 merged for 15 s, both ended")
  }

  func testStep14TwoCallsFromTheSameNumber() {
    ring("one call, and stay on the line")
    anything("Answer").tap()
    connected()
    pause(3)
    ring("a second call from the SAME extension, and stay on the line with both")
    anything("Answer").tap()
    connected()
    XCTAssert(wait(for: heldBar, 8), "the first call isn't shown on hold")
    pause(5)
    endOneOfTwo()
    resumeIfHeld()
    pause(3)
    hangUp()
    step("14 two calls from one number, both answered, each ended by itself")
  }

  /// Two callers ring before either is answered. Seen on 23 Dec: one was answered,
  /// and the other rang on for 16 s with no way to answer it on the screen.
  /// LAB_OTHER says what happens to the other one: `answer` in the app, `apple`
  /// with iOS's own button, or `decline`.
  func testTwoCallsInTheSameInstant() {
    let other = env["LAB_OTHER"] ?? "answer"
    ring("TWO calls at the same moment, both stay on the line")
    picture("1 both ring")
    anything("Answer").tap()
    let answered = Date()
    let seen = wait(for: anything("Answer"), 8)
    note("the other caller's Answer button: \(seen ? String(format: "after %.1f s", Date().timeIntervalSince(answered)) : "NEVER, in 8 s")")
    picture("2 one answered")
    XCTAssert(seen, "the other caller still rings, and there is no Answer button")
    pause(1)
    switch other {
    case "decline": anything("Decline").tap()
    case "apple":
      let button = appleButton(["Hold & Accept", "Hold and Accept", "Hold & Answer"])
      XCTAssertNotNil(button, "iOS's own Hold & Accept can't be found")
      button?.tap()
    default: anything("Answer").tap()
    }
    ringingStops(within: 5)
    connected()
    if other == "decline" {
      XCTAssertFalse(heldBar.exists, "a call is on hold after Decline")
      XCTAssertEqual(anything("Hold").value as? String, "0", "the answered call is on hold")
    } else {
      XCTAssert(wait(for: heldBar, 8), "the first call isn't shown on hold")
    }
    picture("3 the other one: \(other)")
    pause(5)
    endEveryCall()
    step("two calls in the same instant, the other one: \(other)")
  }

  /// Four keys as fast as a test can tap, the first one twice. The call's log says
  /// if one wasn't sent. Never keys that spell an emergency number: if the call ended
  /// under the taps, they would land on the app's own keypad.
  func testKeysTappedQuickly() throws {
    try call(LabNumber("LAB_ECHO", in: env))
    pause(3)
    anything("Keypad").tap()
    XCTAssert(wait(for: anything("Hide keypad"), 5), "no keypad in the call")
    let keys: [String.Element] = ["4", "4", "7", "#"]
    let places = keys.map { key($0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }
    let start = Date()
    for place in places { place.tap() }
    note("KEYS 4 4 7 # tapped in \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
    pause(4)
    picture("quick-keys")
    anything("Hide keypad").tap()
    XCTAssert(wait(for: anything("Hang up"), 5), "the call is gone after the tones")
    hangUp()
    step("keys tapped quickly")
  }

  // MARK: - a refused password, on the bench only

  /// What the Keypad says of the connection: LAB_SAYS, "Not connected" or "Available".
  func testWhatTheKeypadSays() {
    let says = env["LAB_SAYS"] ?? "Not connected"
    app.activate()
    XCTAssert(app.wait(for: .runningForeground, timeout: 20), "the app isn't in front")
    tab("Keypad").tap()
    let there = first(NSPredicate(format: "label BEGINSWITH %@", says))
    let ok = wait(for: there, 20)
    picture("keypad-\(says)")
    XCTAssert(ok, "the Keypad doesn't say \(says)")
    step("the Keypad says \(says)")
  }

  /// The password is refused and the connection cut while a call is up.
  func testRefusedDuringACall() throws {
    try call(LabNumber("LAB_ECHO", in: env))
    pause(5)
    note("REFUSE NOW, then cut the connection: the call stays up 80 s")
    for _ in 1...16 {
      pause(5)
      XCTAssert(anything("Hang up").exists, "the call ended")
    }
    picture("refused-in-a-call")
    hangUp()
    step("the call went on through a refused password")
  }

  private func picture(_ name: String) {
    let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    picture.name = name
    picture.lifetime = .keepAlways
    add(picture)
  }

  // MARK: - the ring group

  func testStep15aGroupAnsweredHere() {
    ring("the ring group, with another phone in it ringing too")
    anything("Answer").tap()
    connected()
    note("CHECK NOW: the group's other phones have stopped ringing")
    pause(8)
    hangUp()
    step("15a the group's call answered here")
  }

  func testStep15bGroupAnsweredElsewhere() {
    ring("the ring group, and another phone in it answers after 6 s")
    ringingStops(within: 40)
    XCTAssertFalse(anything("Hang up").exists, "a call is up here")
    XCTAssertNil(appleButton(Self.anyAccept), "Apple's screen still rings")
    mustBeSignedIn()
    step("15b answered on another phone, stopped here")
  }

  // MARK: - with a person at the iPhone

  /// A test can't lock or unlock the phone, and touches nothing while it is locked.
  func testStep16CallWaitingWhenLocked() throws {
    try needsAPerson()
    try call(LabNumber("LAB_ANSWERS", in: env))
    note("PERSON: press the side button ONCE. RING NOW in 15 s: a second call, and stay on the line")
    note("PERSON: answer it on the lock screen with Hold & Accept, talk, then unlock. You have 75 s")
    pause(75)
    app.activate()
    XCTAssert(app.wait(for: .runningForeground, timeout: 20), "the app isn't in front: is the phone locked?")
    connected()
    XCTAssert(wait(for: heldBar, 8), "the first call isn't on hold")
    endEveryCall()
    step("16 a second call answered on the lock screen")
  }

  func testStep17BackgroundForAMinute() throws {
    try call(LabNumber("LAB_ANSWERS", in: env))
    pause(5)
    XCUIDevice.shared.press(.home)
    note("BACKGROUND for 60 s: the far end goes on hearing the iPhone")
    for _ in 1...30 {
      pause(2)
      XCTAssert(app.state != .notRunning, "iOS ended the app")
    }
    app.activate()
    XCTAssert(wait(for: anything("Hang up"), 5), "the call didn't last through the home screen")
    connected()
    pause(3)
    hangUp()
    step("17 60 s on the home screen, the call went on")
  }

  /// First with no call, then in one. What a call does is written down and not
  /// judged: a short drop may end it.
  func testStep18WifiDrop() throws {
    try needsAPerson()
    note("PERSON: Wi-Fi off in Control Centre and close it. After 15 s, on again and close it")
    XCTAssert(wait(for: first(NSPredicate(format: "label BEGINSWITH 'Offline'")), 40), "the app never said it was offline")
    XCTAssert(signedIn(within: 60), "not Available again after the Wi-Fi came back")
    step("18 Available again, no tap needed")
    try call(LabNumber("LAB_ANSWERS", in: env))
    note("PERSON: the same again, but on after 5 s")
    pause(40)
    step("18 after a drop in a call: \(anything("Hang up").exists ? "THE CALL IS STILL UP" : "THE CALL ENDED")")
    endEveryCall()
    mustBeSignedIn(within: 60)
    step("18 Available at the end")
  }

  // MARK: - afterwards

  /// Looks only: a tap on a row would call back. Voicemail's own list isn't opened,
  /// as a shared box belongs to other people too. Its count is on the button.
  func testStep19RecentsAfterwards() {
    note("RECENTS tab: \(tab("Recents").label)")
    tab("Recents").tap()
    pause(5)
    for name in ["Missed", "Voicemail"] {
      let count = first(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + " "))
      XCTAssert(wait(for: count, 5), "no \(name) in Recents")
      note("RECENTS count: \(count.label)")
    }
    let trouble = first(NSPredicate(format: "label CONTAINS[c] \"didn't load\""))
    XCTAssertFalse(trouble.exists, "Recents didn't load")
    var rows: [String] = []
    let calls = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Call back '"))
    // The list keeps its place, so an earlier try may have left it scrolled
    // down, past the newest calls. The pull at the top also fetches it again.
    for _ in 1...8 { app.swipeDown(velocity: .fast) }
    pause(5)
    let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    picture.name = "19 top of Recents"
    picture.lifetime = .keepAlways
    add(picture)
    for _ in 1...4 {
      for label in calls.allElementsBoundByIndex.map(\.label) where !rows.contains(label) { rows.append(label) }
      app.swipeUp()
      pause(2) // a list that still moves loses rows while they are read
    }
    rows.forEach { note("RECENTS \($0)") }
    XCTAssertFalse(rows.isEmpty, "no calls in Recents")
    tab("Keypad").tap()
    step("19 \(rows.count) different rows: compare them with the platform's")
  }

  func testStep20SignOut() {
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
    step("20 signed out")
  }

  // MARK: - what a person does

  private func needsAPerson() throws {
    try XCTSkipUnless(env["LAB_PERSON"] == "1", "needs a person at the iPhone: LAB_PERSON=1")
  }

  private func mustBeSignedIn(within seconds: TimeInterval = 15) {
    // The status is on the Keypad page only.
    if !anything("Status: Available").exists, !anything("Hang up").exists { tab("Keypad").tap() }
    XCTAssert(signedIn(within: seconds), "not signed in and Available. This test never signs in by itself")
  }

  private func call(_ number: LabNumber) {
    enter(number)
    anything("Call").tap()
    // Both calls of two have a Call time; the new one's page has its own Hang up.
    XCTAssert(wait(for: first(NSPredicate(format: "label BEGINSWITH 'Call time'")), 30), "\(number.digits) didn't connect")
    connected()
    step("\(number.digits) connected")
  }

  /// Types it on the empty keypad and reads it back. A failure ends the test here,
  /// before Call.
  private func enter(_ number: LabNumber) {
    tab("Keypad").tap()
    for _ in 1...32 where anything("Delete").exists { anything("Delete").tap() }
    XCTAssert(wait(for: anything("No number entered"), 5), "the keypad isn't empty")
    for digit in number.digits { key(digit).tap() }
    let shown = first(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", number.digits, number.digits + ", "))
    XCTAssert(wait(for: shown, 5), "the keypad doesn't show \(number.digits)")
    note("DIAL \(number.digits), the keypad shows it")
  }

  /// To LAB_ANSWERS, then to LAB_SECOND with Add call.
  private func twoCalls() throws {
    try call(LabNumber("LAB_ANSWERS", in: env))
    pause(3)
    let second = try LabNumber("LAB_SECOND", in: env)
    anything("Add call").tap()
    call(second)
    XCTAssert(wait(for: heldBar, 8), "the first call isn't shown on hold")
    step("two calls, the first on hold")
    pause(4)
  }

  /// Opens Transfer, which holds the call, and picks the number: as itself, or as the
  /// colleague who has it. It is read back from the row that is picked.
  private func pickTransferTarget(_ number: LabNumber) {
    anything("Transfer").tap()
    let field = app.textFields.firstMatch
    XCTAssert(wait(for: field, 8), "no transfer page")
    field.tap()
    // A person types on keys they can see. `typeText` doesn't wait for them, and
    // a keyboard still on its way up moves Send now after the test has read it.
    XCTAssert(wait(for: app.keyboards.firstMatch, 5), "no keyboard")
    let open = still(anything("Send now"), "with the keyboard open")
    field.typeText(number.digits)
    let row = first(NSPredicate(format: "label == %@ OR label CONTAINS %@",
      "Transfer to " + number.digits, ", " + number.digits + " · "))
    XCTAssert(wait(for: row, 5), "\(number.digits) can't be picked")
    row.tap()
    XCTAssert(row.isSelected, "\(number.digits) isn't picked")
    XCTAssert(anything("Send now").isEnabled, "Send now can't be pressed")
    note("TRANSFER to \(number.digits), the page shows it picked")
    // If this ever fails, a person's finger can miss Send now too.
    XCTAssertEqual(still(anything("Send now"), "with the row picked").minY, open.minY, accuracy: 2,
      "Send now moved when the row was picked")
  }

  /// Where a button is once it has stood still for half a second, with each place it
  /// had on the way.
  private func still(_ button: XCUIElement, _ when: String) -> CGRect {
    var places = [button.frame], same = 0
    let limit = Date(timeIntervalSinceNow: 5)
    while same < 5, Date() < limit {
      usleep(100_000)
      let now = button.frame
      if now == places.last { same += 1 } else { same = 0; places.append(now) }
    }
    note("PLACE \(when): " + places.map { "\(Int($0.minY))" }.joined(separator: " -> "))
    XCTAssertGreaterThanOrEqual(same, 5, "\(button.label) doesn't stand still \(when)")
    return places.last!
  }

  /// The transfer page goes when the call does. Seen on 23 Dec: it stayed, with no
  /// REFER, and the picture came 15 s later, when any message had gone. This page
  /// has no Hang up, so `noCallLeft` can't tell. So here: did the tap land ("Sending"
  /// on the button), and what does the page say?
  /// `aimed`: where the button was just before the tap. If it is elsewhere now, the
  /// tap may have gone to its old place.
  private func sent(_ aimed: CGRect) {
    let send = anything("Send now"), sending = anything("Sending")
    var landed = false, said: String?
    let problem = first(NSPredicate(format: "label CONTAINS 'transfer' AND label CONTAINS 'still on hold'"))
    let limit = Date(timeIntervalSinceNow: 14)
    while send.exists || sending.exists, Date() < limit {
      landed = landed || sending.exists
      if problem.exists { said = problem.label; break }
      usleep(200_000)
    }
    if !send.exists && !sending.exists { return }
    note("SEND NOW was at \(aimed), is at \(send.exists ? "\(send.frame)" : "no place")")
    picture("the transfer page is still here")
    note("SCREEN " + labels().joined(separator: " | "))
    XCTFail("Send now: the tap \(landed || said != nil ? "landed" : "did NOT land"), and the page says \(said ?? "nothing")")
  }

  /// Waits for a call in our own app, and stops the test without touching it when
  /// the caller isn't one of the lab's.
  private func ring(_ what: String) {
    let callers = (env["LAB_CALLERS"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    XCTAssertFalse(callers.isEmpty, "no LAB_CALLERS: the names or extensions that will call")
    let seconds = TimeInterval(env["LAB_RING_WAIT"] ?? "") ?? 120
    note("RING NOW, within \(Int(seconds)) s: \(what)")
    XCTAssert(wait(for: anything("Answer"), seconds), "nobody rang")
    let known = callers.contains { caller in
      app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", caller)).firstMatch.exists
    }
    if !known { handsOff = true }
    XCTAssert(known, "a caller who isn't in LAB_CALLERS: left alone")
    pause(3)
    step("it rings")
  }

  private func ringingStops(within seconds: TimeInterval) {
    let start = Date()
    while anything("Answer").exists, Date().timeIntervalSince(start) < seconds { usleep(200_000) }
    XCTAssertFalse(anything("Answer").exists, "it still rings after \(Int(seconds)) s")
    note("the ringing stopped after \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
  }

  /// The call on the screen is answered, and encrypted.
  private func connected() {
    XCTAssert(wait(for: first(NSPredicate(format: "label BEGINSWITH 'Call time'")), 15), "not connected")
    XCTAssert(wait(for: first(NSPredicate(format: "label CONTAINS 'ENCRYPTED'")), 5), "the call doesn't say ENCRYPTED")
  }

  /// The other call, above the one on the screen.
  private var heldBar: XCUIElement { first(NSPredicate(format: "label ENDSWITH 'Swap to this call'")) }

  private func hangUp() {
    anything("Hang up").tap()
    noCallLeft("the call screen is still there")
  }

  private func noCallLeft(_ problem: String) {
    let limit = Date(timeIntervalSinceNow: 15)
    while anything("Hang up").exists, Date() < limit { usleep(200_000) }
    XCTAssertFalse(anything("Hang up").exists, problem)
  }

  /// Ends the one on the screen. The other stays.
  private func endOneOfTwo() {
    anything("Hang up").tap()
    let limit = Date(timeIntervalSinceNow: 10)
    while heldBar.exists, Date() < limit { usleep(200_000) }
    pause(2)
    XCTAssert(!heldBar.exists && anything("Hang up").exists, "one call should be left")
  }

  private func resumeIfHeld() {
    if anything("Hold").value as? String == "1" { toggle("Hold", on: false) }
  }

  private func endEveryCall() {
    for _ in 1...3 where anything("Hang up").exists {
      anything("Hang up").tap()
      pause(3)
    }
    noCallLeft("a call is still up")
  }

  private func toggle(_ name: String, on: Bool) {
    let control = anything(name)
    XCTAssert(wait(for: control, 5) && control.isEnabled, "\(name) can't be pressed")
    control.tap()
    let wanted = on ? "1" : "0"
    let limit = Date(timeIntervalSinceNow: 6)
    while control.value as? String != wanted, Date() < limit { usleep(100_000) }
    XCTAssertEqual(control.value as? String, wanted, "\(name) didn't change")
    step("\(name) \(on ? "on" : "off")")
  }

  // MARK: - Apple's call screen, for step 9 and to see that it has gone

  private static let anyAccept = ["Accept", "Answer", "Hold & Accept", "End & Accept"]

  /// Only on a screen of iOS's that is running: asking another is a failure by itself.
  private func appleButton(_ names: [String]) -> XCUIElement? {
    for host in [callScreen, system] where host.state == .runningForeground || host.state == .runningBackground {
      let found = host.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
      if found.exists, found.isHittable { return found }
    }
    return nil
  }

  /// Our app rings with a lab caller and has the only other call, so the call that
  /// ends is ours. The banner opens to the full screen with a tap on the caller.
  private func endAndAccept() -> XCUIElement? {
    let names = ["End & Accept", "End and Accept", "End & Answer", "End and Answer"]
    if let button = appleButton(names) { return button }
    for caller in (env["LAB_CALLERS"] ?? "").split(separator: ",") {
      let banner = system.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", String(caller))).firstMatch
      guard banner.exists, banner.isHittable else { continue }
      banner.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
      pause(3)
      return appleButton(names)
    }
    return nil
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
    let limit = Date(timeIntervalSinceNow: seconds)
    repeat {
      answerPrompts()
      if element.exists { return true }
      usleep(300_000)
    } while Date() < limit
    return element.exists
  }

  /// Yes to the local network and the microphone. No to notifications: a lab session
  /// has no push. Anything else stops the test, unanswered, and its words aren't
  /// written down: it is somebody's own phone.
  private func answerPrompts() {
    if anything("Turn on notifications?").exists { anything("Not now").tap() }
    let alert = system.alerts.firstMatch
    guard alert.exists else { return }
    let text = alert.label
    let ours = text.localizedCaseInsensitiveContains("VoicePlatform")
    let known = ["local network", "devices on your", "microphone"].contains { text.localizedCaseInsensitiveContains($0) }
    if !(ours && known) { handsOff = true }
    XCTAssert(ours && known, "iOS asks something this test doesn't answer")
    alert.buttons["Allow"].firstMatch.tap()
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
