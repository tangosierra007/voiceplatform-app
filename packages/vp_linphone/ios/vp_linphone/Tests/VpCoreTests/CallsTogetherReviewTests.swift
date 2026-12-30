import XCTest

@testable import VpCore

/// Faults between the parts of the call engine, found in review and now fixed.
@MainActor final class CallsTogetherReviewTests: XCTestCase {
  private var phone: CallsTogether!
  private var calls: EngineCalls { phone.calls }

  override func setUp() async throws { phone = CallsTogether() }

  private func id(_ leg: CallsTogether.Leg) throws -> String { try XCTUnwrap(phone.id(leg)) }

  /// The first on hold being asked for, and the second live.
  private func two() throws -> (CallsTogether.Leg, CallsTogether.Leg) {
    let a = phone.up("201")
    let b = phone.invited("202")
    phone.perform(.answer(phone.screen(b)!.id))
    XCTAssertEqual(a.state, .pausing)
    XCTAssertEqual(b.state, .streamsRunning)
    return (a, b)
  }

  private func merged() throws -> (CallsTogether.Leg, CallsTogether.Leg) {
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
    return (a, b)
  }

  /// The phone of the tests itself.
  func testTheUsualStories() throws {
    let (a, b) = try two()
    XCTAssertFalse(a.hearsUs)
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .connected])
    XCTAssertEqual(phone.screens.map(\.held), [true, false])
    // Swapped in the app, and CallKit follows.
    try calls.hold(try id(b))
    try calls.resume(try id(a))
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .heldByMe])
    XCTAssertEqual(phone.screens.map(\.held), [false, true])
    try calls.merge(try id(a), try id(b))
    phone.settle()
    XCTAssertTrue(a.hearsUs && b.hearsUs)
    XCTAssertEqual(phone.screens.map(\.held), [false, false])
    phone.over(a)
    phone.turn()
    phone.settle()
    XCTAssertEqual(phone.state(b), .connected)
    XCTAssertEqual(phone.faults, [])
  }

  // MARK: Heard on hold

  /// Hold is the last tap, and a merge that waited then takes the call live.
  func testAHoldAfterAMergeIsTheLastWord() throws {
    let (a, b) = try two()
    try calls.merge(try id(a), try id(b))
    // Or iOS, for a mobile call the user answers.
    phone.perform(.hold(phone.screen(b)!.id, true))
    phone.settle()
    XCTAssertFalse(a.hearsUs || b.hearsUs)
    XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .heldByMe])
  }

  /// Merged on iOS's screen, then Hold there on the call that was on hold already:
  /// the coordinator keeps that to itself.
  func testAHoldAfterAMergeOnTheSystemsScreenReachesTheEngine() throws {
    let (a, b) = try two()
    phone.perform(.group(phone.screen(a)!.id, with: phone.screen(b)!.id))
    phone.perform(.hold(phone.screen(a)!.id, true))
    phone.settle()
    XCTAssertFalse(a.hearsUs)
  }

  /// liblinphone doesn't hold the last call of a merge whose far end holds us
  /// (MediaSession::pauseFromConference), so nothing is left of our own hold.
  func testAMergeOnHoldStaysOnHoldWhenOneLeaves() throws {
    let (a, b) = try merged()
    phone.theyHold(b, true)
    try calls.hold(try id(a))
    phone.over(a)
    phone.settle()
    XCTAssertEqual(phone.state(b), .heldByMe)
    phone.theyHold(b, false)
    XCTAssertFalse(b.hearsUs, "the user tapped Hold, and nothing since")
    phone.settle()
    XCTAssertEqual(phone.state(b), .heldByMe)
  }

  /// The same when the far end refuses the hold liblinphone asks for then: it
  /// shows as connected, and liblinphone has stopped its sound.
  func testAMergeOnHoldStaysOnHoldWhenTheHoldIsRefused() throws {
    let (a, b) = try merged()
    try calls.hold(try id(a))
    phone.over(a)
    phone.turn()
    XCTAssertEqual(b.state, .pausing)
    phone.answers(b, false)
    XCTAssertEqual(phone.state(b), .heldByMe)
  }

  /// A merged call shows as on hold until its far end has answered. A Hold in
  /// that moment is taken for one that is there already.
  func testAHoldWhileTheMergeIsOnItsWay() throws {
    for inCallKit in [false, true] {
      phone = CallsTogether()
      let (a, b) = try two()
      phone.settle()
      try calls.merge(try id(a), try id(b))
      XCTAssertEqual(a.state, .resuming)
      phone.performRequests()
      if inCallKit { phone.perform(.hold(phone.screen(a)!.id, true)) } else { try calls.hold(try id(a)) }
      phone.settle()
      XCTAssertFalse(a.hearsUs, "in CallKit: \(inCallKit)")
    }
  }

  // MARK: The emergency number

  private func nothingGoesOut(_ what: String, _ wait: (CallsTogether.Leg, CallsTogether.Leg) throws -> Void) throws {
    phone = CallsTogether()
    let (a, b) = try two()
    try wait(a, b)
    phone.opensDiallerForEmergency()
    phone.settle()
    XCTAssertEqual(phone.faults, [], what)
  }

  /// What the user tapped before still waits for a hold to be answered.
  func testNothingThatWaitsGoesOutDuringAnEmergencyCall() throws {
    try nothingGoesOut("transfer") { a, _ in try calls.transferBlind(try id(a), to: "203") }
    try nothingGoesOut("attended") { a, b in try calls.transferAttended(try id(a), consultCallId: try id(b)) }
    try nothingGoesOut("merge") { a, b in try calls.merge(try id(a), try id(b)) }
    try nothingGoesOut("resume") { a, _ in try calls.resume(try id(a)) }
  }

  /// A merge under way when the dialler opens: iOS isn't asked to resume the call
  /// it left on hold, whatever comes after, as before that resume was added.
  private func dialler(
    _ what: String, groupedFirst: Bool = true, asked: [CallKitRequest] = [],
    _ after: (CallsTogether.Leg, CallsTogether.Leg) throws -> Void
  ) throws {
    phone = CallsTogether()
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    if groupedFirst { phone.performRequests() }
    XCTAssertEqual(a.state, .resuming, what)
    phone.opensDiallerForEmergency()
    try after(a, b)
    XCTAssertEqual(phone.requests, asked, what)
    phone.settle()
    XCTAssertEqual(phone.requests, [], what)
    XCTAssertEqual(phone.faults, [], what)
  }

  func testNoResumeAfterAMergeDuringAnEmergencyCall() throws {
    try dialler("back") { a, _ in phone.answers(a) }
    try dialler("back, and the other leaves") { a, b in
      phone.answers(a)
      phone.over(b)
      phone.turn()
    }
    try dialler("the other leaves, then back") { a, b in
      phone.over(b)
      phone.turn()
      phone.answers(a)
    }
    try dialler("before iOS has merged them", groupedFirst: false) { a, _ in
      phone.performRequests()
      phone.answers(a)
    }
    try dialler("back before iOS has merged them", groupedFirst: false) { a, _ in
      phone.answers(a)
      phone.performRequests()
    }
  }

  /// The other has left before the dialler opens, and the merge with it.
  func testNoResumeWhenTheMergeWasOverBeforeTheEmergencyCall() throws {
    for backFirst in [false, true] {
      phone = CallsTogether()
      let (a, b) = try two()
      phone.settle()
      try calls.merge(try id(a), try id(b))
      phone.performRequests()
      phone.over(b)
      phone.turn()
      phone.opensDiallerForEmergency()
      if backFirst { phone.answers(a) }
      try calls.setMuted(true)
      phone.turn()
      if !backFirst { phone.answers(a) }
      XCTAssertFalse(phone.requests.contains(.hold(phone.screen(a)!.id, false)), "back first: \(backFirst)")
      phone.settle()
      XCTAssertEqual(phone.faults, [])
    }
  }

  /// Every order of up to three events before the dialler opens and two after it,
  /// once iOS has merged the calls. A resume that iOS already has can't be taken back,
  /// and no other one follows it.
  func testNoOrderAroundTheDiallerAsksForAResume() throws {
    enum Event: String, CaseIterable { case back, leaves, firstLeaves, holdOther, mute, perform, refused }
    func orders(_ longest: Int) -> [[Event]] {
      var (all, last): ([[Event]], [[Event]]) = ([[]], [[]])
      for _ in 0..<longest {
        last = last.flatMap { order in Event.allCases.map { order + [$0] } }
        all += last
      }
      return all
    }
    var (asked, runs, lifted): ([String], Int, Int) = ([], 0, 0)
    for before in orders(3) {
      for after in orders(2) where !after.contains(.refused) {
        phone = CallsTogether()
        let (a, b) = try two()
        phone.settle()
        try calls.merge(try id(a), try id(b))
        phone.performRequests()
        let resume = CallKitRequest.hold(phone.screen(a)!.id, false)
        func happens(_ event: Event) {
          switch event {
          case .back: if a.state == .resuming { phone.answers(a) }
          case .leaves: if !b.isOver { phone.over(b) }
          case .firstLeaves: if !a.isOver { phone.over(a) }
          case .holdOther: if let s = phone.screen(b) { phone.perform(.hold(s.id, true)) }
          case .mute: try? calls.setMuted(!phone.isMuted)
          case .perform: phone.performRequests()
          case .refused: phone.refusesHolds = true
          }
          phone.turn()
        }
        before.forEach(happens)
        phone.refusesHolds = false
        phone.opensDiallerForEmergency()
        lifted += phone.requests.contains(resume) ? 1 : 0
        let count = phone.resumesAsked
        after.forEach(happens)
        if phone.resumesAsked > count {
          asked.append((before.map(\.rawValue) + ["dialler"] + after.map(\.rawValue)).joined(separator: " "))
        }
        runs += 1
      }
    }
    XCTAssertEqual(asked, [])
    XCTAssertGreaterThan(lifted, 100, "the resume was asked for before")
    XCTAssertGreaterThan(runs, 10_000)
  }

  /// What that costs, and is accepted: the first call is on hold once it's the only one,
  /// in the app too, until the user's own Resume.
  func testTheLastOfAMergeIsOnHoldWithACallThatSawTheDialler() throws {
    try dialler("back, and the other leaves") { a, b in
      phone.answers(a)
      phone.over(b)
      phone.turn()
    }
    let a = phone.legs[0]
    XCTAssertEqual(phone.state(a), .heldByMe)
    XCTAssertEqual(phone.screen(a)?.held, true, "as iOS left it")
    XCTAssertFalse(phone.isAudioActive, "silent both ways")
    phone.emergency = false
    phone.settle()
    XCTAssertEqual(phone.state(a), .heldByMe)
    try calls.resume(try id(a))
    phone.settle()
    XCTAssertEqual(phone.state(a), .connected)
    XCTAssertEqual(phone.screen(a)?.held, false)
    XCTAssertTrue(phone.isAudioActive)
    XCTAssertEqual(phone.faults, [])
  }

  /// It's for calls that begin within half an hour: later ones are as always.
  func testAMergeOfNewCallsAfterAnEmergencyCallIsAsAlways() throws {
    try dialler("both leave") { a, b in
      phone.answers(a)
      phone.over(b)
      phone.turn()
      phone.over(a)
      phone.turn()
    }
    phone.emergency = false
    phone.clock.advance(CallCoordinator.diallerLasts)
    // Not the numbers of before: the tests find a call by its number.
    let c = phone.up("203")
    let d = phone.invited("204")
    phone.perform(.answer(phone.screen(d)!.id))
    phone.settle()
    try calls.merge(try id(c), try id(d))
    phone.settle()
    try heldTheSame(c, d, false)
    XCTAssertEqual(phone.faults, [])
  }

  /// A call that rang as the dialler opened, or came after it, and is then merged
  /// with one that was up: the same goes for it, and for one merged with it later.
  func testACallMergedWithOneThatSawTheDiallerIsAskedNothingEither() throws {
    for ringsBefore in [false, true] {
      phone = CallsTogether()
      let a = phone.up("201")
      let early = ringsBefore ? phone.invited("202") : nil
      phone.opensDiallerForEmergency()
      let b = early ?? phone.invited("202")
      // Then with b, once a has gone.
      var (old, new) = (a, b)
      for number in ["203", nil] {
        phone.perform(.answer(phone.screen(new)!.id))
        phone.settle()
        // The new one is on hold, so it's the one iOS leaves so.
        try calls.resume(try id(old))
        phone.settle()
        XCTAssertEqual(phone.state(new), .heldByMe)
        let count = phone.resumesAsked
        try calls.merge(try id(old), try id(new))
        phone.settle()
        XCTAssertEqual([phone.state(old), phone.state(new)], [.connected, .connected])
        phone.over(old)
        phone.settle()
        XCTAssertEqual(phone.resumesAsked, count, "\(new.number), rang before: \(ringsBefore)")
        XCTAssertEqual(phone.screen(new)?.held, true, "as iOS left it")
        guard let number else { break }
        (old, new) = (new, phone.invited(number))
      }
    }
  }

  // MARK: A Hold while the merged call comes back

  /// The other has left, and Hold on iOS's screen, or iOS's own for a mobile call,
  /// comes while the first is on its way back.
  func testAHoldOnTheOneWhoStaysWhileItComesBack() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    phone.performRequests()
    XCTAssertEqual(a.state, .resuming)
    phone.over(b)
    phone.turn()
    phone.perform(.hold(phone.screen(a)!.id, true))
    phone.answers(a)
    XCTAssertFalse(a.hearsUs)
    phone.settle()
    XCTAssertFalse(a.hearsUs)
    XCTAssertEqual(phone.state(a), .heldByMe)
    XCTAssertEqual(phone.screen(a)?.held, true)
  }

  /// The resume is asked for, and the Hold comes before iOS performs it.
  func testAHoldThatOvertakesTheResumeAfterAMerge() throws {
    for otherLeaves in [false, true] {
      phone = CallsTogether()
      let (a, b) = try two()
      phone.settle()
      try calls.merge(try id(a), try id(b))
      phone.performRequests()
      if otherLeaves {
        phone.over(b)
        phone.turn()
      }
      phone.answers(a)
      XCTAssertEqual(phone.requests, [.hold(phone.screen(a)!.id, false)])
      phone.perform(.hold(phone.screen(a)!.id, true))
      XCTAssertFalse(a.hearsUs, "at once")
      phone.settle()
      XCTAssertFalse(a.hearsUs)
      XCTAssertEqual(phone.state(a), .heldByMe)
      XCTAssertEqual(phone.screen(a)?.held, true)
    }
  }

  // MARK: Answering

  /// liblinphone can't take the sound from a call that rings out, so the answer
  /// is refused, and on iOS's screen the call is then declined.
  func testAnsweringWhileOurOwnCallRingsOut() throws {
    _ = try calls.place(number: "201", callerId: nil)
    phone.performRequests()
    let b = phone.invited("202")
    phone.perform(.answer(try XCTUnwrap(phone.screen(b)).id))
    phone.settle()
    XCTAssertFalse(b.isOver, "\(b.did)")
    XCTAssertEqual(phone.state(b), .connected)
  }

  /// The same for the moment a resume has no answer yet.
  func testAnsweringWhileAResumeIsOnItsWay() throws {
    let a = phone.up("201")
    try calls.hold(try id(a))
    phone.settle()
    try calls.resume(try id(a))
    phone.performRequests()
    XCTAssertEqual(a.state, .resuming)
    let b = phone.invited("202")
    phone.perform(.answer(try XCTUnwrap(phone.screen(b)).id))
    phone.settle()
    XCTAssertFalse(b.isOver, "\(b.did)")
    XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .connected])
  }

  // MARK: Mute

  /// CallKit's side unmutes when its last call has gone. It doesn't know of a
  /// call that waits for the registration.
  func testAMuteStaysWithACallThatWaitsForTheRegistration() throws {
    phone.isRegistered = false
    let id = try calls.place(number: "201", callerId: nil, waits: true)
    try calls.setMuted(true)
    let b = phone.invited("202")
    phone.over(b)
    phone.turn()
    XCTAssertEqual(calls.state(of: id), .dialling)
    XCTAssertTrue(phone.isMuted)
  }

  /// And the engine unmutes when its last call has gone. It doesn't know of a
  /// call answered on iOS's screen before its INVITE.
  func testAMuteStaysWithACallAnsweredBeforeItsInvite() throws {
    let a = phone.up("201")
    // Or the push would be taken for this call's own.
    phone.clock.advance(CallCoordinator.inviteTimeout)
    phone.coordinator.pushArrived(.incomingCall(pushId: "p2", sentAt: nil)) {}
    XCTAssertEqual(phone.screens.count, 2)
    let waiting = try XCTUnwrap(phone.screens.last)
    phone.perform(.answer(waiting.id))
    phone.perform(.mute(waiting.id, true))
    XCTAssertTrue(phone.isMuted)
    phone.over(a)
    XCTAssertTrue(phone.isMuted, "at the end of the other")
    phone.turn()
    phone.performRequests()
    XCTAssertTrue(phone.isMuted, "the user is still on a call they muted")
    let b = phone.invited("202", push: "p2")
    phone.settle()
    XCTAssertFalse(b.hearsUs)
  }

  // MARK: What CallKit shows

  /// Merged on iOS's screen: the action is fulfilled, and the merge fails later.
  func testAMergeThatFailsLaterIsNotLeftOnTheSystemsScreen() throws {
    let (a, b) = try two()
    phone.perform(.group(phone.screen(b)!.id, with: phone.screen(a)!.id))
    phone.theyHold(b, true)
    phone.settle()
    XCTAssertEqual(phone.failures.count, 1, "the app hears of it")
    XCTAssertEqual(phone.screens.map(\.group), [nil, nil])
    XCTAssertEqual(phone.screen(a)?.held, true)
  }

  /// Two calls from one main number, or both hidden: liblinphone would end the
  /// first. Merge on iOS's own screen fails there, and the app says why.
  func testAMergeThatWouldEndACallIsRefusedOnTheSystemsScreenToo() throws {
    for (user, why) in [("+61355501234", "merge_same_number"), ("anonymous", "merge_hidden_number")] {
      for early in [false, true] {
        phone = CallsTogether()
        let (a, b) = try two()
        a.party.user = user
        b.party.user = user
        // Early: the first is still on its way to being on hold.
        if !early { phone.settle() }
        for (one, other) in [(a, b), (b, a)] {
          XCTAssertFalse(phone.perform(.group(phone.screen(one)!.id, with: phone.screen(other)!.id)))
        }
        phone.settle()
        XCTAssertEqual(phone.failures, ["\(try id(a)) \(why)", "\(try id(b)) \(why)"])
        XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .connected])
        XCTAssertEqual(phone.screens.map(\.held), [true, false])
        XCTAssertEqual(phone.screens.map(\.group), [nil, nil])
        XCTAssertTrue(b.hearsUs)
        XCTAssertFalse(a.hearsUs)
        // In the app: the answer to the tap, and nothing more.
        XCTAssertThrowsError(try calls.merge(try id(a), try id(b))) {
          XCTAssertEqual($0 as? VpEngineError, .invalidState(why))
        }
        phone.settle()
        XCTAssertEqual(phone.failures.count, 2)
        XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .connected])
        XCTAssertEqual(phone.faults, [])
        // They can still be swapped.
        try calls.hold(try id(b))
        try calls.resume(try id(a))
        phone.settle()
        XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .heldByMe])
      }
    }
  }

  /// Each call with its own Contact, as the platform may send it one day: merged,
  /// held, back, and one hung up, with no new app.
  func testOneNumberTwiceIsMergedOnceEachHasItsOwnContact() throws {
    for user in ["+61355501234", "anonymous"] {
      phone = CallsTogether()
      let (a, b) = try two()
      (a.party.user, b.party.user) = (user, user)
      b.party.contact = "call-b@192.0.2.10:5061"
      phone.settle()
      XCTAssertTrue(phone.perform(.group(phone.screen(a)!.id, with: phone.screen(b)!.id)))
      phone.settle()
      XCTAssertTrue(a.hearsUs && b.hearsUs)
      try calls.hold(try id(a))
      phone.settle()
      XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .heldByMe])
      try calls.resume(try id(b))
      phone.settle()
      XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
      phone.over(a)
      phone.settle()
      XCTAssertTrue(b.hearsUs)
      XCTAssertEqual(phone.failures, [])
      XCTAssertEqual(phone.faults, [])
    }
  }

  /// One hidden number, whichever call it is: it goes in first, and both stay.
  func testAHiddenNumberIsMergedWithAnother() throws {
    for hiddenIsFirst in [true, false] {
      phone = CallsTogether()
      let (a, b) = try two()
      (hiddenIsFirst ? a : b).party.user = "anonymous"
      phone.settle()
      try calls.merge(try id(a), try id(b))
      phone.settle()
      XCTAssertTrue(a.hearsUs && b.hearsUs)
      XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
      XCTAssertEqual(phone.faults, [])
    }
  }

  /// The app keeps its Merge button after a merge, so a second tap is likely.
  func testMergeAgainOnceMergedChangesNothing() throws {
    let (a, b) = try merged()
    let groups = phone.screens.map(\.group)
    XCTAssertNotNil(groups.compactMap { $0 }.first, "one call on iOS's screen")
    XCTAssertNoThrow(try calls.merge(try id(a), try id(b)))
    XCTAssertNoThrow(try calls.merge(try id(b), try id(a)))
    phone.settle()
    XCTAssertEqual(phone.failures, [])
    XCTAssertEqual(phone.screens.map(\.group), groups)
    try heldTheSame(a, b, false)
  }

  /// The second tap comes before the held call is back.
  func testMergeAgainWhileTheHeldCallComesBackIsNotAFailureLater() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    XCTAssertEqual(a.state, .resuming)
    XCTAssertNoThrow(try calls.merge(try id(a), try id(b)))
    phone.settle()
    XCTAssertEqual(phone.failures, [], "the app says Couldn't merge the calls")
    XCTAssertNotNil(phone.screens.compactMap(\.group).first, "one call on iOS's screen")
    try heldTheSame(a, b, false)
    // And they go on hold and come back as merged calls do.
    try calls.hold(try id(a))
    phone.settle()
    try heldTheSame(a, b, true)
    try calls.resume(try id(b))
    phone.settle()
    try heldTheSame(a, b, false)
    XCTAssertEqual(phone.faults, [])
  }

  /// The sound of both, and what the app and iOS's screen say about them.
  private func heldTheSame(
    _ a: CallsTogether.Leg, _ b: CallsTogether.Leg, _ held: Bool, line: UInt = #line
  ) throws {
    let shown: VpCallState = held ? .heldByMe : .connected
    for leg in [a, b] {
      XCTAssertEqual(leg.hearsUs, !held, "\(leg.number) hears us", line: line)
      XCTAssertEqual(phone.state(leg), shown, "\(leg.number) in the app", line: line)
      XCTAssertEqual(phone.screen(leg)?.held, held, "\(leg.number) on iOS's screen", line: line)
    }
  }

  func testMergeAgainAsksForACallThatDidNotComeBack() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    phone.answers(a, false)
    XCTAssertEqual(phone.state(a), .heldByMe)
    try calls.merge(try id(a), try id(b))
    phone.settle()
    try heldTheSame(a, b, false)
  }

  func testMergeFromBothCallsScreensIsOneMerge() throws {
    let (a, b) = try two()
    try calls.merge(try id(b), try id(a))
    try calls.merge(try id(a), try id(b))
    phone.answers(a)
    try calls.hold(try id(a))
    phone.settle()
    XCTAssertEqual(phone.failures, [])
    XCTAssertNotNil(phone.screens.compactMap(\.group).first, "one call on iOS's screen")
    try heldTheSame(a, b, true)
  }

  func testAResumeLeftToAMergeOutlivesTheOtherCall() throws {
    let (a, b) = try two()
    try calls.merge(try id(b), try id(a))
    try calls.resume(try id(a))
    try calls.hangUp(try id(b))
    phone.settle()
    XCTAssertEqual(phone.state(a), .connected)
    XCTAssertTrue(a.hearsUs)
    XCTAssertEqual(phone.screen(a)?.held, false)
  }

  /// The first call's hold is refused with a merge waiting for it.
  func testAHoldRefusedBeforeTheMergeHoldsNeither() throws {
    let (a, b) = try two()
    try calls.merge(try id(a), try id(b))
    phone.answers(a, false)
    phone.settle()
    XCTAssertNotNil(phone.screens.compactMap(\.group).first, "one call on iOS's screen")
    try heldTheSame(a, b, false)
  }

  /// Swapped and merged at once, and both far ends refuse the swap.
  func testASwapRefusedBeforeTheMergeHoldsNeither() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.hold(try id(b))
    try calls.resume(try id(a))
    phone.performRequests()
    try calls.merge(try id(b), try id(a))
    phone.answers(a, false)
    phone.answers(b, false)
    phone.settle()
    try heldTheSame(a, b, false)
  }

  /// The first call's hold is refused, and the second is being transferred.
  func testOneCallHearsUsAfterATransferThatCameToNothing() throws {
    let (a, b) = try two()
    phone.answers(a, false)
    try calls.transferAttended(try id(b), consultCallId: try id(a))
    phone.performRequests()
    phone.clock.advance(EngineCalls.answerWait + 1)
    phone.settle()
    XCTAssertEqual([a, b].filter(\.hearsUs).count, 1)
    XCTAssertEqual([a, b].filter { phone.screen($0)?.held == false }.count, 1)
  }

  /// iOS leaves the first call on hold when it merges two. With only that one left
  /// it would close the audio session: up here, and silent both ways.
  func testTheCallHeldBeforeAMergeIsHeardWhenTheOtherLeaves() throws {
    for onTheSystemsScreen in [false, true] {
      phone = CallsTogether()
      let (a, b) = try two()
      phone.settle()
      if onTheSystemsScreen {
        phone.perform(.group(phone.screen(b)!.id, with: phone.screen(a)!.id))
      } else {
        try calls.merge(try id(a), try id(b))
      }
      phone.settle()
      try heldTheSame(a, b, false)
      phone.over(b)
      phone.settle()
      XCTAssertEqual(phone.state(a), .connected)
      XCTAssertEqual(phone.screen(a)?.held, false, "on iOS's screen: \(onTheSystemsScreen)")
      XCTAssertTrue(phone.isAudioActive, "on iOS's screen: \(onTheSystemsScreen)")
      XCTAssertEqual(phone.faults, [])
    }
  }

  /// The same with a merge on iOS's screen, which shows both live.
  func testOneCallHearsUsAfterAMergeThatCameToNothing() throws {
    let (a, b) = try two()
    phone.perform(.group(phone.screen(a)!.id, with: phone.screen(b)!.id))
    phone.answers(a, false)
    phone.clock.advance(EngineCalls.answerWait + 1)
    phone.settle()
    XCTAssertEqual([a, b].filter(\.hearsUs).count, 1)
    XCTAssertEqual([a, b].filter { phone.screen($0)?.held == false }.count, 1)
  }

  /// Answered while the first call is busy, and back to that one before the answer
  /// is through.
  func testBackToTheFirstCallWhileAnAnswerWaits() throws {
    let a = phone.up("201")
    let b = phone.invited("202")
    try calls.hold(try id(a))
    phone.answers(a, false)
    XCTAssertEqual(a.state, .updating)
    phone.performRequests()
    phone.perform(.answer(phone.screen(b)!.id))
    XCTAssertEqual(b.state, .incomingReceived, "it waits")
    try calls.resume(try id(a))
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .heldByMe])
    XCTAssertEqual(phone.screens.map(\.held), [false, true])
    XCTAssertTrue(a.hearsUs && !b.hearsUs)
  }

  /// The held call's far end refuses to come back for the merge. It is in the
  /// conference and on hold, and Resume says yes and does nothing.
  func testAMergedCallThatDidNotComeBackCanBeResumed() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    phone.answers(a, false)
    phone.settle()
    XCTAssertEqual(phone.state(a), .heldByMe)
    let asked = a.did.count
    XCTAssertTrue((try? calls.resume(try id(a))) == nil || a.did.count > asked, "an error, or another try")
  }

  /// Merged, and put on hold and back before the far end has answered.
  func testAMergeHeldAndResumedAtOnceIsLiveOnBothScreens() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    phone.performRequests()
    let (first, second) = (phone.screen(a)!.id, phone.screen(b)!.id)
    phone.perform(.hold(second, true))
    phone.perform(.hold(first, true))
    phone.answers(a)
    phone.perform(.hold(second, false))
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
    XCTAssertEqual(phone.screens.map(\.held), [false, false])
  }

  /// liblinphone holds the first call itself when the second is answered. If the
  /// far end refuses that, nobody asks for the sound back (IOS-43 does it for a
  /// hold of ours).
  func testAHoldOfLiblinphonesOwnThatIsRefused() throws {
    let a = phone.up("201")
    let b = phone.invited("202")
    try calls.answer(try id(b))
    phone.answers(a, false)
    phone.settle()
    XCTAssertFalse(phone.state(a) == .connected && a.soundStopped)
  }

  /// "Resume" on iOS's screen while a transfer is on its way: taken, and nothing
  /// done. If the transfer then fails, iOS shows a live call and we one on hold.
  func testAResumeDuringATransferIsNotJustSwallowed() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.transferAttended(try id(a), consultCallId: try id(b))
    phone.perform(.hold(phone.screen(a)!.id, false))
    phone.answers(a, false)
    phone.settle()
    XCTAssertEqual(phone.state(a) == .heldByMe, phone.screen(a)?.held)
  }

  /// A blind transfer that fails leaves the call marked as hung up here.
  func testHowACallEndsAfterAFailedTransfer() throws {
    let a = phone.up("201")
    try calls.transferBlind(try id(a), to: "203")
    phone.answers(a, false)
    let id = try id(a)
    phone.over(a)
    XCTAssertEqual(phone.shown[id]?.endReason, .remote)
  }

  // MARK: Found while fixing those

  /// iOS holds our call for a mobile one while it still rings out. liblinphone
  /// can't yet, so it goes on hold the moment it is answered, unheard.
  func testAHoldWhileOurCallRingsOutIsKept() throws {
    let id = try calls.place(number: "201", callerId: nil)
    phone.performRequests()
    let a = try XCTUnwrap(phone.legs.first)
    phone.answers(a)
    XCTAssertEqual(a.state, .outgoingRinging)
    XCTAssertTrue(phone.perform(.hold(phone.screens[0].id, true)), "or iOS can't answer the mobile call")
    XCTAssertTrue(a.microphoneOff, "early media too")
    a.go(.connected)
    XCTAssertEqual(calls.state(of: id), .heldByMe)
    a.go(.streamsRunning)
    XCTAssertFalse(a.hearsUs)
    phone.turn()
    phone.settle()
    XCTAssertEqual(a.state, .paused)
    XCTAssertEqual(phone.screens.map(\.held), [true])
    phone.perform(.hold(phone.screens[0].id, false))
    phone.settle()
    XCTAssertTrue(a.hearsUs)
  }

  func testAHoldTakenBackWhileOurCallRingsOut() throws {
    _ = try calls.place(number: "201", callerId: nil)
    phone.performRequests()
    let a = try XCTUnwrap(phone.legs.first)
    phone.perform(.hold(phone.screens[0].id, true))
    phone.perform(.hold(phone.screens[0].id, false))
    for _ in 0..<3 { phone.answers(a) }
    XCTAssertEqual(phone.state(a), .connected)
    XCTAssertTrue(a.hearsUs)
  }

  /// Answering ends a call of ours that isn't up, also one with no INVITE yet.
  func testAnsweringEndsACallOfOursThatWaits() throws {
    phone.isRegistered = false
    let id = try calls.place(number: "201", callerId: nil, waits: true)
    let b = phone.invited("202")
    try calls.answer(try self.id(b))
    phone.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
    phone.settle()
    XCTAssertEqual(phone.shown[id]?.endReason, .local)
    XCTAssertEqual(phone.legs.count, 1)
    XCTAssertEqual(phone.state(b), .connected)
  }

  /// An answer that waits can still be taken back.
  func testDecliningWhileTheAnswerWaits() throws {
    let a = phone.up("201")
    try calls.hold(try id(a))
    phone.settle()
    try calls.resume(try id(a))
    let b = phone.invited("202")
    let answered = try id(b)
    try calls.answer(answered)
    XCTAssertEqual(calls.state(of: answered), .incoming)
    XCTAssertEqual(b.did, [])
    try calls.decline(answered)
    phone.settle()
    XCTAssertEqual(b.did, ["486"])
    XCTAssertEqual(phone.shown[answered]?.endReason, .declined)
  }

  /// The call before it never settles. The answer isn't lost in silence.
  func testAnAnswerDoesNotWaitForEver() throws {
    let a = phone.up("201")
    try calls.hold(try id(a))
    phone.settle()
    try calls.resume(try id(a))
    let b = phone.invited("202")
    try calls.answer(try id(b))
    phone.clock.advance(EngineCalls.answerWait - 0.1)
    XCTAssertEqual(b.did, [])
    phone.clock.advance(0.1)
    phone.turn()
    XCTAssertEqual(b.did.first, "accept")
    XCTAssertEqual(phone.ends.count, 1, "refused still, so it ends")
  }

  /// liblinphone can't hold a call that rings out for a second one of ours.
  func testNoSecondCallWhileOneRingsOut() throws {
    let first = try calls.place(number: "201", callerId: nil)
    phone.performRequests()
    XCTAssertThrowsError(try calls.place(number: "202", callerId: nil))
    phone.performRequests()
    XCTAssertEqual(phone.screens.map(\.held), [false], "iOS doesn't hold the first for nothing")
    XCTAssertEqual(calls.state(of: first), .dialling)
  }

  /// Merged on iOS's screen, one not back yet, and Hold there on the other.
  func testAHoldOnOneMergedCallHoldsTheOtherOnBothScreens() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    phone.performRequests()
    XCTAssertEqual(a.state, .resuming)
    phone.perform(.hold(phone.screen(b)!.id, true))
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.heldByMe, .heldByMe])
    XCTAssertEqual(phone.screens.map(\.held), [true, true])
  }

  /// The far end of the held call refuses the merge: it isn't shown live.
  func testAMergedCallThatStaysOnHoldShowsSo() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    phone.performRequests()
    phone.answers(a, false)
    phone.settle()
    XCTAssertEqual(phone.failures, ["\(try id(a)) resume"])
    XCTAssertEqual(phone.screens.map(\.held), [true, false])
    try calls.resume(try id(a))
    phone.settle()
    XCTAssertEqual([phone.state(a), phone.state(b)], [.connected, .connected])
    XCTAssertTrue(a.hearsUs && b.hearsUs)
    XCTAssertEqual(phone.screens.map(\.held), [false, false])
  }

  /// Hold, resume, hold in the app, and iOS holds it as well before it has done
  /// those. The late echo of the resume must not take the call live.
  func testTheEchoOfAnOldResumeIsNotATap() throws {
    let a = phone.up("201")
    try calls.hold(try id(a))
    try calls.resume(try id(a))
    try calls.hold(try id(a))
    phone.perform(.hold(phone.screen(a)!.id, true))
    phone.answers(a)
    phone.settle()
    XCTAssertEqual(a.did.filter { $0 == "resume" }, [])
    XCTAssertEqual(phone.state(a), .heldByMe)
    XCTAssertEqual(phone.screen(a)?.held, true)
  }

  /// A merge of ours whose other call has gone before iOS performed it never comes
  /// back. The user's own merge later isn't taken for that one.
  func testAMergeThatIosNeverPerformedIsForgotten() throws {
    let (a, b) = try two()
    phone.settle()
    try calls.merge(try id(a), try id(b))
    phone.over(a)
    phone.settle()
    let c = phone.invited("203")
    phone.perform(.answer(phone.screen(c)!.id))
    phone.settle()
    phone.perform(.group(phone.screen(b)!.id, with: phone.screen(c)!.id))
    phone.settle()
    XCTAssertTrue(b.hearsUs && c.hearsUs)
    XCTAssertEqual([phone.state(b), phone.state(c)], [.connected, .connected])
  }
}
