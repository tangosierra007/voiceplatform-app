import XCTest

/// Something on the phone nobody planned for: the whole run ends.
/// tool/ios/handset_ui.sh looks for the word STOP.
struct Stop: Error, CustomStringConvertible {
  let why: String
  init(_ why: String) { self.why = why }
  var description: String { "STOP: \(why)" }
}

/// This test failed; the next one may still run. The report keeps the two apart.
struct Problem: Error, CustomStringConvertible {
  enum Kind: String {
    /// The app or the call did something wrong.
    case call = "CALL"
    /// The test couldn't press or see something. It says nothing about the call.
    case test = "TEST"
  }

  let kind: Kind
  let why: String
  init(_ kind: Kind, _ why: String) {
    self.kind = kind
    self.why = why
  }
  var description: String { "\(kind.rawValue): \(why)" }
}

/// The phone in one test: our test app, iOS's questions and Apple's call screen.
/// `Safety` decides what may be dialled and touched, and this is the only file
/// that touches anything. No wait is without a limit.
@MainActor final class Phone {
  private let app = Phone.place(.app)
  private let springboard = Phone.place(.springboard)
  private let callScreen = Phone.place(.callScreen)

  private var lines: [String] = []
  private(set) var problems: [Problem] = []
  /// Which of the test's calls is awaited or rings.
  private var expected = 1
  private var picture: XCUIScreenshot?
  private let clock: ISO8601DateFormatter = {
    let clock = ISO8601DateFormatter()
    clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return clock
  }()

  private static func place(_ place: Safety.Place) -> XCUIApplication {
    XCUIApplication(bundleIdentifier: place.rawValue)
  }

  // ---- What happened, for the report

  /// Kept with the test's result and printed. Never a number, an account, or
  /// words from a screen that isn't ours.
  func note(_ line: String) {
    lines.append("\(clock.string(from: Date())) \(line)")
    print("VPT \(lines.last ?? "")")
  }

  /// Wrong, but the rest of the test is still worth doing.
  func problem(_ what: Problem) {
    note("PROBLEM \(what)")
    problems.append(what)
  }

  var timeline: String { lines.joined(separator: "\n") + "\n" }
  var screenshot: XCUIScreenshot? { picture }

  /// Our app only: not while a question, a call or anybody's notification may
  /// lie on top of it.
  func takePicture() {
    guard app.state == .runningForeground, !springboard.alerts.firstMatch.exists, !callIsShown(on: springboard),
      !onCallScreen(.answer), !onCallScreen(.holdAndAnswer),
      !springboard.descendants(matching: .any)["NotificationShortLookView"].firstMatch.exists
    else { return note("no picture: our app isn't alone on the screen") }
    picture = app.screenshot()
  }

  // ---- Waiting

  func pause(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date() + seconds)
  }

  /// Looks again and again. Questions from iOS are answered meanwhile.
  func wait(
    _ what: String, _ seconds: TimeInterval, orElse kind: Problem.Kind = .call, until done: () throws -> Bool
  ) throws {
    let limit = Date() + seconds
    while true {
      if try done() { return }
      guard Date() < limit else { throw Problem(kind, "waited \(Int(seconds)) s for \(what)") }
      try allowPrompts()
      if app.state == .notRunning { throw Stop("the test app closed by itself") }
      pause(0.2)
    }
  }

  /// Lets time pass in a call, and fails as soon as the call is gone.
  func stay(until end: Date, call number: Int = 1) throws {
    while Date() < end {
      pause(min(1, max(0.05, end.timeIntervalSinceNow)))
      try allowPrompts()
      guard let facts = facts(), facts.call(number)?.talking == true else { throw Problem(.call, "the call didn't last") }
    }
  }

  // ---- Our app

  func openApp() throws {
    if let wrong = Safety.selfCheck() { throw Stop(wrong) }
    try allowPrompts()
    note("opening the test app")
    app.launch()
    guard app.wait(for: .runningForeground, timeout: 20) else {
      throw Stop("the test app didn't open. Is the phone locked?")
    }
    try wait("the app to register with the bench", 60) {
      for dead in ["No bench user on this phone", "The microphone is off: turn it on in Settings"]
      where app.staticTexts[dead].exists { throw Stop(dead) }
      return facts()?.ready == true
    }
    note("registered")
    // A question can come a moment later than what caused it.
    for _ in 0..<4 { try allowPrompts(); pause(0.5) }
  }

  /// What the app says it is doing. Nil when it isn't in front.
  func facts() -> Facts? {
    guard app.state == .runningForeground else { return nil }
    let line = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "facts ")).firstMatch
    return line.exists ? Facts(line.label) : nil
  }

  func waitFor(_ what: String, _ seconds: TimeInterval = 10, _ true_: (Facts) -> Bool) throws {
    try wait("the app to show \(what)", seconds) { facts().map(true_) ?? false }
    note("app: \(what)")
  }

  func dial(_ number: String) throws {
    try allowPrompts()
    guard Safety.mayDial(number) else { throw Stop("a number that isn't on the allow list was to be dialled") }
    let button = app.buttons["Call \(number)"].firstMatch
    guard button.waitForExistence(timeout: 5), button.isEnabled, button.label == "Call \(number)" else {
      throw Problem(.test, "the app has no button to call \(number)")
    }
    note("dial \(number)")
    button.tap()
  }

  func tap(_ button: Safety.AppButton) throws {
    try allowPrompts()
    let found = app.buttons[button.rawValue].firstMatch
    guard found.waitForExistence(timeout: 5), found.isEnabled, found.isHittable else {
      throw Problem(.test, "\"\(button.rawValue)\" can't be tapped in the app")
    }
    note("tap \(button.rawValue)")
    found.tap()
  }

  /// Our app in front, whatever covers it.
  func showApp() throws {
    app.activate()
    let sound = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sound: ")).firstMatch
    try wait("the app to come back to the front", 10, orElse: .test) {
      app.state == .runningForeground && sound.exists && sound.isHittable
    }
  }

  /// To the Home Screen, where nothing is touched.
  func leaveApp() throws {
    note("home")
    XCUIDevice.shared.press(.home)
    try wait("the app to go to the background", 10, orElse: .test) { app.state != .runningForeground }
  }

  /// True while the app is alive behind other things. A suspended app has no sound.
  var aliveInBackground: Bool { app.state == .runningBackground }

  // ---- Questions from iOS

  private var asked = 0

  /// Allows the microphone, notifications and the local network, for our app
  /// only, and writes the words down. Anything else ends the run untouched.
  func allowPrompts() throws {
    let alert = springboard.alerts.firstMatch
    guard alert.exists else { return }
    // Read in one go: asked one by one, the texts change while iOS draws the
    // question, and a text that is gone fails the test.
    guard let seen = try? alert.snapshot() else { return }
    var words = [seen.label]
    func read(_ element: any XCUIElementSnapshot) {
      if element.elementType == .staticText, !words.contains(element.label) { words.append(element.label) }
      element.children.forEach(read)
    }
    read(seen)
    let all = words.filter { !$0.isEmpty }.joined(separator: " / ")
    guard let prompt = Safety.prompt(all) else {
      // It may have closed while it was read.
      guard alert.exists else { return }
      throw Stop("a message that isn't one of our app's questions is on the screen")
    }
    asked += 1
    guard asked <= 6 else { throw Stop("iOS keeps asking") }
    note("PROMPT \(prompt.rawValue): \(all)")
    let allow = alert.buttons.matching(Self.labelled(Safety.allowLabels)).firstMatch
    guard allow.exists else { throw Stop("the \(prompt.rawValue) question has no Allow button") }
    note("allow, with \"\(allow.label)\"")
    allow.tap()
    let limit = Date() + 5
    while alert.exists, Date() < limit { pause(0.2) }
  }

  // ---- Apple's call screen: the banner is SpringBoard's, the full screen its own

  /// Only what is running: asking anything else is a test failure by itself.
  private var hosts: [XCUIApplication] {
    [callScreen, springboard].filter { $0.state == .runningForeground || $0.state == .runningBackground }
  }

  private static func labelled(_ labels: [String]) -> NSPredicate {
    NSCompoundPredicate(orPredicateWithSubpredicates: labels.map { NSPredicate(format: "label ==[c] %@", $0) })
  }

  private func named(_ name: String, on host: XCUIApplication) -> XCUIElement {
    host.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", name)).firstMatch
  }

  /// To answer or decline, the very caller that is expected; for a call that is
  /// up, any of the bench's.
  private func callIsShown(on host: XCUIApplication, for button: Safety.CallButton? = nil) -> Bool {
    switch button {
    case .answer, .decline, .holdAndAnswer: named(Safety.caller(expected), on: host).exists
    default: named(Safety.callerPrefix, on: host).exists
    }
  }

  /// One of Apple's buttons, on a screen that shows the bench's call. The full
  /// screen can have its buttons without being in front, so one that can be
  /// tapped goes first.
  private func find(_ button: Safety.CallButton) -> XCUIElement? {
    var hidden: XCUIElement?
    for host in hosts where callIsShown(on: host, for: button) {
      let found = host.buttons.matching(Self.labelled(button.labels)).firstMatch
      guard found.exists else { continue }
      if found.isHittable { return found }
      hidden = hidden ?? found
    }
    return hidden
  }

  private func onCallScreen(_ button: Safety.CallButton) -> Bool {
    guard hosts.contains(where: { $0 === callScreen }), callIsShown(on: callScreen, for: button) else { return false }
    let found = callScreen.buttons.matching(Self.labelled(button.labels)).firstMatch
    return found.exists && found.isHittable
  }

  /// A call for the phone's owner. Nobody touches it.
  private func strangerIsCalling() -> Bool {
    hosts.contains { answerIsOffered(on: $0) && !callIsShown(on: $0, for: .answer) }
  }

  private func answerIsOffered(on host: XCUIApplication) -> Bool {
    let labels = Safety.CallButton.answer.labels + Safety.CallButton.holdAndAnswer.labels
    return host.buttons.matching(Self.labelled(labels)).firstMatch.exists
  }

  /// `number`: the test's first call or its second.
  func waitForRing(_ number: Int = 1) throws {
    // The call answered just before leaves its button on Apple's screen for a
    // moment, under the other name. One that stays is a stranger's all the same.
    if number > 1 { _ = comesUp(10) { !hosts.contains(where: answerIsOffered) } }
    expected = number
    var strange = 0
    // The app knows of the call by itself, so a banner nobody finds is told from
    // a call that never came.
    var inApp = false
    let rings: () throws -> Bool = {
      // Twice: the buttons can be there a moment before the name.
      strange = self.strangerIsCalling() ? strange + 1 : 0
      if strange > 2 { throw Stop("a call that isn't the bench's is coming in") }
      inApp = inApp || self.facts()?.calls.contains(where: \.ringing) == true
      return self.has(.answer) || self.has(.holdAndAnswer) || self.callIsShown(on: self.springboard, for: .answer)
    }
    do {
      try wait("\(Safety.caller(number)) to ring", 75, until: rings)
    } catch let missing as Problem where inApp {
      throw Problem(.test, "the app rang, but Apple's banner wasn't found: \(missing.why)")
    }
    note("\(Safety.caller(number)) rings on \(onCallScreen(.answer) || onCallScreen(.holdAndAnswer) ? "the full screen" : "the banner")")
  }

  func waitForNoRing(_ seconds: TimeInterval) throws {
    try wait("Apple's call screen to close", seconds) { find(.answer) == nil && !callIsShown(on: springboard) }
    note("Apple's call screen is gone")
  }

  /// From the banner to the full screen, by its caller's name. A few phones have
  /// the banner's buttons where a test can't find them.
  @discardableResult
  func openRingingScreen() -> Bool {
    if onCallScreen(.answer) || onCallScreen(.holdAndAnswer) { return true }
    let caller = named(Safety.caller(expected), on: springboard)
    guard caller.exists else { return false }
    note("tap the banner")
    caller.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
    return comesUp(5) { onCallScreen(.answer) || onCallScreen(.holdAndAnswer) }
  }

  func press(_ button: Safety.CallButton) throws {
    guard let found = find(button) else {
      listCallScreen()
      throw Problem(.test, "Apple's call screen has no \(button) button that a test can find")
    }
    let label = found.label
    guard Safety.mayPress(label, for: button) else { throw Stop("Apple's call screen changed under the test") }
    note("press \(label) on Apple's screen")
    found.tap()
  }

  func has(_ button: Safety.CallButton) -> Bool { find(button) != nil }

  private func comesUp(_ seconds: TimeInterval, _ there: () -> Bool) -> Bool {
    let limit = Date() + seconds
    while !there() {
      guard Date() < limit else { return false }
      pause(0.2)
    }
    return true
  }

  /// The words on the call screen's buttons, so a new iOS can be added to
  /// `Safety`. Only while it shows the bench's call.
  private func listCallScreen() {
    guard hosts.contains(where: { $0 === callScreen }), callIsShown(on: callScreen) else { return }
    let labels = callScreen.buttons.allElementsBoundByIndex.prefix(20).map {
      "\($0.label)\($0.isHittable ? "" : " (can't be tapped, at \(Int($0.frame.midX)),\(Int($0.frame.midY)))")"
    }
    note("buttons on Apple's screen: \(labels.joined(separator: ", "))")
  }

  // ---- The end

  /// After a Stop: nothing is tapped any more. Closing our app ends its calls.
  func closeApp() {
    guard app.state != .notRunning else { return }
    app.terminate()
    note("the app was closed")
  }

  /// Every call of our app ends, however the test went. If this fails too, the
  /// script has the bench end them.
  func endEveryCall() {
    var stillUp = false
    for _ in 0..<4 {
      guard app.state != .notRunning else { return }
      do {
        try showApp()
        pause(0.5)
        guard let facts = facts() else { continue }
        stillUp = !facts.calls.isEmpty
        if !stillUp { return }
        try tap(.hangUp)
        pause(2)
      } catch {
        note("ending the call: \(error)")
        if error is Stop { break }
      }
    }
    problem(
      stillUp
        ? Problem(.call, "a call didn't end when it was hung up")
        : Problem(.test, "the app couldn't be asked whether its calls ended"))
    closeApp()
  }
}
