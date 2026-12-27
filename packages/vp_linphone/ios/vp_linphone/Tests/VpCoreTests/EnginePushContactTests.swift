import XCTest

@testable import VpCore

/// A phone and an edge, put together as LinphoneEngine puts them: every REGISTER
/// is answered at once, and one with push by 555 while `pushWorks` is false.
@MainActor private final class Phone: EngineLinkHost, EnginePushContactHost {
  let clock = EngineTestClock()
  private(set) lazy var contact = EnginePushContact(host: self, scheduler: clock, clock: { [clock] in clock.now })
  private(set) lazy var link = EngineLink(host: self, scheduler: clock, inFront: true, clock: { [clock] in clock.now })
  var pushWorks = false
  /// Any other answer, for every REGISTER.
  var answer: Int?

  private var wantsPush = false
  private var sendsPush = false
  private var isOnline = true
  /// REGISTERs sent, true with `pn-` parameters.
  private(set) var sent: [Bool] = []
  private(set) var events: [EngineRegistrationEvent] = []
  private(set) var logged: [String] = []
  /// Every answer that wasn't 200, a 555 too. A refused password is sent twice.
  private(set) var failures: [Date] = []
  private(set) var refusals: [Date] = []

  var hasAccount = false
  private(set) var registrationState = LpRegistrationState.none
  var isUnregistering = false
  var hasLiveCall = false

  func register(withPush: Bool) {
    link.accountGiven()
    contact.accountGone()
    (wantsPush, hasAccount) = (withPush, true)
    sendsPush = contact.registering(wantsPush: withPush)
    if !started {
      started = true
      link.engineStarted()
    }
    if isOnline { send() } else { link.use() }
  }
  private var started = false

  /// liblinphone's own refresh sends what the contact is.
  func refreshRegistration() { if !contact.refreshing() { send() } }
  func setContact(withPush: Bool) {
    sendsPush = withPush && wantsPush
    send()
  }

  private func send() {
    guard isOnline, hasAccount else { return }
    sent.append(sendsPush)
    changed(.progress, 0)
    let code = sendsPush && !pushWorks ? 555 : answer ?? 200
    if code != 200 { failures.append(clock.now) }
    if code == 401 {
      failures.append(clock.now)
      refusals.append(clock.now)
    }
    changed(code == 200 ? .ok : .failed, code)
  }

  private func changed(_ state: LpRegistrationState, _ code: Int) {
    registrationState = state
    let event = EngineRegistration.event(state, code: code, reason: .none, phrase: nil, linkOpen: link.isOpen)
    let canRetry = EngineRegistration.canRetry(event?.failure)
    if contact.changed(state, code: code, canRetry: canRetry) { return }
    if let event, !contact.hides(event, last: events.last) { events.append(event) }
    link.registrationChanged(state, canRetry: canRetry)
  }

  func pauseRegistration() {}
  func stopRegistering() {}
  func resumeRegistering() {}
  var keptRefusal: Date?
  func keepRefusal(_ at: Date?) { keptRefusal = at }
  func pushCannotConnect() {}

  /// The most failed answers there were in any 10 minutes.
  var worstTenMinutes: Int {
    failures.map { first in failures.filter { $0 >= first && $0.timeIntervalSince(first) < 600 }.count }.max() ?? 0
  }

  func bringUp() -> Bool { false }
  func openLink() {
    contact.connecting()
    guard !isOnline else { return }
    isOnline = true
    send()
  }
  func closeLink() {
    isOnline = false
    registrationState = .none
  }
  func keepAwake(_ on: Bool) {}
  func log(_ message: String) { logged.append(message) }
}

@MainActor final class EnginePushContactTests: XCTestCase {
  private let phone = Phone()
  private let minutes: TimeInterval = 60

  func testA555RegistersAgainWithoutPushAtOnce() {
    phone.register(withPush: true)
    phone.clock.advance(0)
    XCTAssertEqual(phone.sent, [true, false])
    XCTAssertEqual(phone.registrationState, .ok, "the user can make calls")
    XCTAssertEqual(phone.contact.state, .refused)
    XCTAssertEqual(phone.events.map(\.state), [.progress, .progress, .ok])
    XCTAssertTrue(phone.events.allSatisfy { $0.failure == nil }, "the app hears of no failure")
  }

  func testA555IsNeverARefusedPassword() {
    for reason in [LpReason.none, .unauthorized, .forbidden, .unknown] {
      let failure = Mapping.registrationFailure(
        code: 555, reason: reason, phrase: "Push Notification Service Not Supported")
      XCTAssertEqual(failure, .unknown)
      XCTAssertTrue(EngineRegistration.canRetry(failure))
      XCTAssertTrue(
        EngineRegistration.mayCome(signedIn: true, last: EngineRegistrationEvent(.failed, failure: failure)),
        "a call may wait for the registration")
    }
  }

  func testWhilePushWorksNothingChanges() {
    phone.pushWorks = true
    phone.register(withPush: true)
    phone.clock.advance(24 * 60 * minutes)
    XCTAssertEqual(phone.sent, [true])
    XCTAssertEqual(phone.contact.state, .push)
  }

  /// The one with 30 days: liblinphone's own refresh of it is weeks away.
  func testAnOpenAppAsksAgainEvery15Minutes() {
    phone.register(withPush: true)
    phone.clock.advance(14 * minutes)
    XCTAssertEqual(phone.sent, [true, false])
    phone.clock.advance(1 * minutes)
    XCTAssertEqual(phone.sent, [true, false, true, false])
    phone.pushWorks = true
    phone.clock.advance(15 * minutes)
    XCTAssertEqual(phone.sent.suffix(1), [true])
    XCTAssertEqual(phone.contact.state, .push)
    let sent = phone.sent.count
    phone.clock.advance(60 * minutes)
    XCTAssertEqual(phone.sent.count, sent, "and then it stops asking")
  }

  func testTheAppIsNotShownConnectingForEachTry() {
    phone.register(withPush: true)
    phone.clock.advance(0)
    let told = phone.events.count
    phone.clock.advance(60 * minutes)
    XCTAssertEqual(phone.sent.count, 10)
    XCTAssertEqual(phone.events.dropFirst(told).filter { $0 != .ok }, [])
  }

  func testLiblinphonesOwnRefreshStaysWithoutPush() {
    phone.register(withPush: true)
    phone.clock.advance(0)
    phone.refreshRegistration()
    XCTAssertEqual(phone.sent, [true, false, false], "no 555 in between")
  }

  /// Even weeks into a contact with push.
  func testA555ToARefreshFallsBackToo() {
    phone.pushWorks = true
    phone.register(withPush: true)
    phone.pushWorks = false
    phone.refreshRegistration()
    phone.clock.advance(0)
    XCTAssertEqual(phone.sent, [true, true, false])
    XCTAssertEqual(phone.registrationState, .ok)
    XCTAssertNil(phone.events.first { $0.state == .failed })
  }

  func testComingBackToTheFrontAsksForPush() {
    phone.register(withPush: true)
    phone.link.enteredBackground()
    phone.clock.advance(5)
    XCTAssertFalse(phone.link.isOpen)
    phone.pushWorks = true
    phone.clock.advance(10 * minutes)
    phone.link.enteredForeground()
    XCTAssertEqual(phone.sent, [true, false, true], "one REGISTER, and that one with push")
    XCTAssertEqual(phone.contact.state, .push)
  }

  /// A closed app can't ring until push works, so the background task asks too,
  /// and is over whichever answer comes.
  func testABackgroundRenewalAsksForPush() {
    for works in [true, false] {
      let phone = Phone()
      phone.register(withPush: true)
      phone.link.enteredBackground()
      phone.clock.advance(5)
      phone.pushWorks = works
      phone.clock.advance(14 * minutes)
      var done: [Bool] = []
      phone.link.renew { done.append($0) }
      phone.clock.advance(1)
      XCTAssertEqual(phone.sent, works ? [true, false, true] : [true, false, true, false])
      XCTAssertEqual(done, [true])
      XCTAssertFalse(phone.link.isOpen)
    }
  }

  func testNeverInTheMiddleOfACall() {
    phone.register(withPush: true)
    phone.hasLiveCall = true
    phone.clock.advance(50 * minutes)
    XCTAssertEqual(phone.sent, [true, false])
    phone.hasLiveCall = false
    phone.clock.advance(15 * minutes)
    XCTAssertEqual(phone.sent, [true, false, true, false])
  }

  /// A 555 is about the platform, so another account soon after it doesn't ask.
  func testANewSignInOrTokenAsksForPushOnceA555HasRested() {
    phone.register(withPush: true)
    phone.clock.advance(5 * minutes)
    phone.register(withPush: true)
    XCTAssertEqual(phone.sent, [true, false, false])
    XCTAssertEqual(phone.contact.state, .refused)
    phone.clock.advance(5 * minutes)
    phone.pushWorks = true
    phone.register(withPush: true)
    XCTAssertEqual(phone.sent, [true, false, false, true])
    phone.clock.advance(60 * minutes)
    XCTAssertEqual(phone.sent.count, 4, "the earlier account's timer is gone")
  }

  /// No `pushParam`, or a lab session.
  func testWithoutPushItNeverAsksForIt() {
    phone.register(withPush: false)
    phone.clock.advance(60 * minutes)
    phone.link.enteredBackground()
    phone.clock.advance(5)
    phone.link.enteredForeground()
    XCTAssertEqual(phone.sent, [false, false])
    XCTAssertEqual(phone.contact.state, .none)
  }

  /// Then it isn't about push: one that may pass, tried 3 times more (IOS-62).
  func testA555WithoutPushIsAFailure() {
    phone.answer = 555
    phone.register(withPush: false)
    phone.clock.advance(5 * minutes)
    XCTAssertEqual(phone.sent, [false, false, false, false])
    XCTAssertEqual(phone.events.last, EngineRegistrationEvent(.failed, failure: .unknown, sipCode: 555))
  }

  func testA555ToBothDoesNotLoop() {
    phone.answer = 555
    phone.register(withPush: true)
    phone.clock.advance(14 * minutes)
    XCTAssertEqual(phone.sent, [true, false, false, false, false])
    XCTAssertEqual(phone.events.last?.state, .failed)
  }

  /// Any other failure is the account's or the network's.
  func testOtherFailuresAreNotTouched() {
    for code in [401, 403, 408, 500, 503, 504] {
      let phone = Phone()
      phone.pushWorks = true
      phone.answer = code
      phone.register(withPush: true)
      phone.clock.advance(60 * minutes)
      XCTAssertEqual(phone.sent, Array(repeating: true, count: code < 405 ? 1 : 4), "\(code)")
      XCTAssertEqual(phone.events.last?.state, .failed)
      XCTAssertEqual(phone.contact.state, .push)
    }
  }

  func testAPushInTheSameInstantAsA555SendsTheOldContactNoMore() {
    phone.register(withPush: true)
    phone.link.push()
    phone.clock.advance(1)
    XCTAssertEqual(phone.sent, [true, false])
    XCTAssertEqual(phone.registrationState, .ok)
  }

  // MARK: Together with a refused account (IOS-62)

  func testARefusalAfterA555StopsTheTimer() {
    phone.answer = 401
    phone.register(withPush: true)
    phone.clock.advance(1)
    XCTAssertEqual(phone.sent, [true, false])
    XCTAssertEqual(phone.events.last, EngineRegistrationEvent(.failed, failure: .badCredentials, sipCode: 401))
    phone.clock.advance(120 * minutes)
    XCTAssertEqual(phone.sent, [true, false], "only new credentials, or a push after the rest")
  }

  func testA555IsNoRefusalToTheLink() {
    phone.register(withPush: true)
    phone.clock.advance(1)
    XCTAssertTrue(phone.link.isOpen)
    phone.link.enteredBackground()
    phone.clock.advance(5)
    phone.link.push()
    XCTAssertTrue(phone.link.isOpen, "a push right after it still registers")
    XCTAssertEqual(phone.registrationState, .ok)
    XCTAssertEqual(phone.sent, [true, false, false])
  }

  /// Two hours of the worst day: no push, every password refused, and the app
  /// bringing new credentials as its own limit lets it (sip_retry.dart).
  func testFailedAnswersStayFewOnTheWorstDay() {
    phone.answer = 401
    phone.register(withPush: true)
    for i in 0..<360 {
      phone.link.push()
      phone.clock.advance(4)
      phone.link.enteredForeground()
      let now = phone.clock.now
      if phone.refusals.filter({ now.timeIntervalSince($0) < 600 }).count < 2 { phone.register(withPush: true) }
      phone.clock.advance(4)
      phone.link.enteredBackground()
      if i % 7 == 0 { phone.link.renew { _ in } }
      phone.clock.advance(12)
    }
    XCTAssertGreaterThan(phone.failures.count, 10, "it does try again")
    XCTAssertLessThanOrEqual(phone.worstTenMinutes, 5)
  }

  /// The same with good passwords: only the 555s are left.
  func testOpeningTheAppOverAndOverAsksForPushOnceInTenMinutes() {
    phone.register(withPush: true)
    for _ in 0..<360 {
      phone.link.enteredBackground()
      phone.clock.advance(10)
      phone.link.enteredForeground()
      phone.clock.advance(10)
    }
    XCTAssertEqual(phone.worstTenMinutes, 1)
    XCTAssertEqual(phone.registrationState, .ok)
  }

  /// Signed out between the 555 and its follow-up.
  func testNothingIsSentForAnAccountThatIsGone() {
    phone.register(withPush: true)
    phone.contact.accountGone()
    phone.clock.advance(60 * minutes)
    XCTAssertEqual(phone.sent, [true])
  }

  func testHowSoonTheBackgroundTaskIsAskedFor() {
    let month = 2_592_000
    XCTAssertEqual(phone.contact.renewIn(expires: 600), 86_400, "nothing to keep alive")
    phone.pushWorks = true
    phone.register(withPush: true)
    XCTAssertEqual(phone.contact.renewIn(expires: month), 86_400)
    phone.pushWorks = false
    phone.refreshRegistration()
    phone.clock.advance(0)
    XCTAssertEqual(phone.contact.renewIn(expires: 600), 900)
  }
}

/// LinphoneEngine can't be compiled here, so how it uses the rule is read.
final class EnginePushContactSourceTests: XCTestCase {
  private func body(_ function: String) throws -> String {
    let s = try String(
      contentsOf: Repo.file(
        "packages/vp_linphone/ios/vp_linphone/Sources/vp_linphone/LinphoneEngine.swift"), encoding: .utf8)
    if function.isEmpty { return s }
    let found = s.range(of: "func \(function)\\([\\s\\S]*?\\n  \\}", options: .regularExpression)
    return String(s[try XCTUnwrap(found, function)])
  }

  func testTheContactAndItsExpiryChangeTogether() throws {
    let s = try body("setContact")
    XCTAssertTrue(s.contains("setContactUriParameters(withPush ? contactPush : [])"))
    XCTAssertTrue(s.contains("params.expires = AccountPlan.expires(servedExpires, withPush: withPush)"))
    XCTAssertFalse(s.contains("refreshRegister()"), "that sends the old contact again")
    XCTAssertFalse(try body("applyPush").contains("refreshRegister()"))
  }

  func testA555IsTakenBeforeAnybodyIsTold() throws {
    let s = try body("registrationChanged")
    let taken = try XCTUnwrap(s.range(of: "pushContact.changed(lp, code: info?.protocolCode ?? 0, canRetry: canRetry) { return }"))
    for told in ["emit(event)", "link.registrationChanged(", "calls.registrationChanged("] {
      XCTAssertLessThan(taken.lowerBound, try XCTUnwrap(s.range(of: told), told).lowerBound)
    }
  }

  func testPushIsAskedForBeforeTheConnectionOpens() throws {
    let s = try body("openLink")
    let asked = try XCTUnwrap(s.range(of: "pushContact.connecting()"))
    XCTAssertLessThan(asked.lowerBound, try XCTUnwrap(s.range(of: "networkReachable = true")).lowerBound)
  }

  func testALabSessionHasNoPushOnEitherWayToTheContact() throws {
    XCTAssertTrue(try body("registerNow").contains("let r = dialOnly.isOn ? given.withoutPush() : given"))
    let apply = try body("applyPush")
    let stop = try XCTUnwrap(apply.range(of: "if dialOnly.isOn { return }"))
    XCTAssertLessThan(stop.lowerBound, try XCTUnwrap(apply.range(of: "setContact(")).lowerBound)
  }

  func testTheRefreshWindowIsSet() throws {
    XCTAssertTrue(
      try body("").contains("key: \"refresh_window\", value: \"\\(refreshAt)-\\(refreshAt)\""))
  }
}
