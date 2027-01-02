import Foundation
import XCTest

@testable import VpCore

/// The whole of a phone for the review of calls: the real engine rules and the
/// real coordinator, wired as `LinphoneEngine` and `VpCallSystem` do it, between
/// a liblinphone and a CallKit that behave as theirs do.
///
/// liblinphone 5.5.49 as its source has it:
/// - one call has the sound. Answering, calling or resuming holds that one first,
///   and is refused while it can't be held: ringing out, only just answered, or
///   with an offer on its way (linphone_core_preempt_sound_resources,
///   canSoundResourcesBeFreed, Core::areSoundResourcesLocked);
/// - when one of two merged calls ends, the other leaves the conference. If we
///   were out of it that one is held, unless its far end holds us: then nothing
///   is done (ServerConference::removeParticipant, pauseFromConference).
///
/// CallKit as Apple describes it: requests are performed later and in order, and
/// a call that becomes active puts the others on hold first.
@MainActor final class CallsTogether {
  final class Conference { var isIn = true }

  final class Leg: EngineCallLeg {
    unowned let phone: CallsTogether
    let isIncoming: Bool
    let number: String
    var state: LpCallState
    var headers: [String: String] = [:]
    var sipCallId: String?
    var conference: Conference?
    var microphoneOff = false
    var refers = 0
    /// Its REFER has no answer yet.
    var referring = false
    /// The far end has us on hold.
    var heldByThem = false
    /// A hold that was refused: liblinphone says the call is running, and has not
    /// started its sound again (MediaSessionPrivate::pause, CallSessionPrivate::
    /// failure).
    var soundStopped = false
    var refusesAnswer = false
    /// What the media was negotiated as.
    var encryption = MediaSecurity.Encryption.srtp
    private(set) var did: [String] = []

    init(_ phone: CallsTogether, incoming: Bool, number: String) {
      self.phone = phone
      self.number = number
      isIncoming = incoming
      state = incoming ? .incomingReceived : .outgoingInit
    }

    var remoteUser: String? { phone.oneNumber ?? number }
    var remoteName: String? { phone.oneNumber == nil ? nil : CallsTogether.caller + number }
    var remoteUri: String? { "sip:\(phone.oneNumber ?? number)@democo.sip.example.com" }
    /// Apart from `number`, which also finds the call on iOS's screen. With one
    /// number for all, every third call has a Contact of its own: such a one can be
    /// merged, and two others can't.
    lazy var party = EngineMergeParty(
      user: phone.oneNumber ?? number, host: "democo.sip.example.com",
      contact: phone.oneNumber != nil && (Int(number) ?? 1) % 3 == 0
        ? "call-\(number)@192.0.2.10:5061" : "mod_sofia@192.0.2.10:5061")
    var srtpSuite: String? { EngineSrtp.suites }
    var audioCodec: String? { "opus" }
    var ending = EngineCallEnding()
    func remoteHeader(_ name: String) -> String? { headers[name] }
    func refuseRedirects(_ on: Bool) {}
    var followedRedirect: Bool { false }
    func disarm() {}
    func muteMicrophone(_ on: Bool) { microphoneOff = on }
    var merged: EngineMergeState { conference.map { $0.isIn ? .joined : .left } ?? .none }

    var isOver: Bool { [.end, .error, .released].contains(state) }
    var isRinging: Bool { state == .incomingReceived }
    /// The far end hears this phone's microphone.
    var hearsUs: Bool {
      [.streamsRunning, .updating, .updatedByRemote].contains(state) && !microphoneOff && !phone.isMuted
        && conference?.isIn != false && !soundStopped
    }
    /// liblinphone's canSoundResourcesBeFreed.
    var canBeHeld: Bool { state == .streamsRunning || state == .pausedByRemote }

    /// The params' tone indications.
    var hasTone = true
    func hush() {
      hasTone = false
      phone.isBeeping = false
    }

    func go(_ next: LpCallState) {
      phone.toneManager(self, next)
      state = next
      phone.calls.legChanged(self, next)
    }
    private func act(_ what: String) { did.append(what) }

    func accept() throws {
      act("accept")
      phone.story.append("accepted, session \(phone.liblinphoneHasSession ? "open" : "closed")")
      phone.sends("an answer")
      guard isRinging, !refusesAnswer else { throw EngineRefused() }
      try phone.takeSound(for: self)
      go(.connected)
      go(.streamsRunning)
    }
    func declineBusy() throws {
      act("486")
      guard isRinging else { throw EngineRefused() }
      phone.onDecline?(self)
      phone.over(self)
    }
    func declineUnavailable() throws {
      act("480")
      guard isRinging else { throw EngineRefused() }
      phone.over(self)
    }
    func redirect(to uri: String) throws {
      act("302")
      phone.over(self)
    }
    private var refusesEnd: Bool {
      phone.refusesEnds && encryption != .srtp && MediaSecurity.CheckedState(state) != nil
    }
    func terminate() throws {
      act("terminate")
      if isIncoming, isRinging { XCTFail("603: the user's other phones stop as well") }
      if isOver || refusesEnd { throw EngineRefused() }
      phone.over(self)
    }
    func pause() throws {
      act("pause")
      if state == .paused || state == .pausing { return }
      guard canBeHeld, conference == nil else { throw EngineRefused() }
      go(.pausing)
    }
    func resume() throws {
      act("resume")
      phone.sends("a resume")
      guard state == .paused else { throw EngineRefused() }
      // MediaSession::resume: in a conference it has the sound already.
      if conference != nil { return go(.resuming) }
      if phone.legs.contains(where: { $0 !== self && $0.locksSound }) { throw EngineRefused() }
      try phone.takeSound(for: self)
      go(.resuming)
    }
    /// areSoundResourcesLocked.
    var locksSound: Bool {
      conference == nil
        && [.outgoingInit, .outgoingProgress, .outgoingRinging, .outgoingEarlyMedia, .connected, .updating].contains(state)
    }
    func restoreSound() throws {
      act("restoreSound")
      guard canBeHeld else { throw EngineRefused() }
      go(.updating)
    }
    func sendDtmf(_ digit: Character) throws {}
    var packetsSent: UInt64? { nil }
    private func refer() throws {
      phone.sends("a transfer")
      if EngineHoldPlan.isBusy(state) { throw EngineRefused() }
      act("refer")
      referring = true
    }
    func transfer(to uri: String) throws { try refer() }
    func transfer(to other: any EngineCallLeg) throws { try refer() }
  }

  /// A call as iOS shows it.
  final class Screen {
    let id: UUID
    let outgoing: Bool
    var number: String
    var active: Bool
    var held = false
    /// The dialler was opened for an emergency number while this call was up, or one
    /// it was merged with later.
    var keepsQuiet = false
    /// Resumed or merged by the user since then, and iOS hasn't been asked for it yet.
    var isTapped = false
    /// The app may have left it on hold on this screen, though it has its sound with the
    /// one it is merged with: see `waitsForTap`.
    var wasLeft = false
    /// Since iOS merged it.
    var isResumed = false
    var muted = false
    var group: Int?
    /// When iOS was told of it.
    var since = Date.distantPast
    init(_ id: UUID, outgoing: Bool, number: String) {
      self.id = id
      self.outgoing = outgoing
      self.number = number
      active = outgoing
    }
  }

  let clock = EngineTestClock()
  private(set) var calls: EngineCalls!
  private(set) var coordinator: CallCoordinator!
  private(set) var legs: [Leg] = []
  private(set) var faults: [String] = []
  func fault(_ what: String) { if !faults.contains(what) { faults.append(what) } }

  // EngineCallHost
  var isRunning = true
  var isRegistered = true
  var isMuted = false
  var isOnSpeaker = false
  /// Headsets and cars.
  var devices: Set<String> = []
  /// iOS has given the sound to something else.
  var isInterrupted = false
  var sound: EngineSound? { isInterrupted ? nil : EngineSound(onSpeaker: isOnSpeaker, devices: devices) }
  /// Something happens while liblinphone merges.
  var insideMerge: (() -> Void)?
  private(set) var speakerAgains = 0
  /// The call-waiting tone, in the call that is up. ToneManager goes by liblinphone's
  /// calls, whatever the app has been told of them.
  fileprivate(set) var isBeeping = false
  private var ringingLeg: Leg?
  /// updateRingingSessions, and IncomingReceived in notifyState.
  fileprivate func toneManager(_ leg: Leg, _ next: LpCallState) {
    if ringingLeg === leg, next != .incomingReceived {
      (ringingLeg, isBeeping) = (nil, false)
      _ = clock.after(0) { [unowned self] in
        if let other = legs.first(where: \.isRinging) { rings(other) }
      }
    }
    if next == .incomingReceived { rings(leg) }
  }
  /// notifyIncomingCall. With no call up CallKit rings, and it remembers nothing.
  private func rings(_ leg: Leg) {
    if let ringingLeg, ringingLeg !== leg { return }
    let inCall: Set<LpCallState> = [.connected, .streamsRunning, .pausedByRemote, .resuming, .updating, .updatedByRemote]
    guard legs.contains(where: { $0 !== leg && inCall.contains($0.state) }) else { return }
    ringingLeg = leg
    if leg.hasTone { isBeeping = true }
  }
  var registrationMayCome = true

  // What the app has been told, by call id.
  private(set) var shown: [String: EngineCallSnapshot] = [:]
  private(set) var ends: [String: Int] = [:]
  private(set) var failures: [String] = []
  var onFailure: ((String, EngineCommand) -> Void)?
  /// iOS may be asked once for each tap (`isTapped`): for a model that says when.
  var countsTaps = false
  /// Each state the app hears of.
  var onEmit: ((VpCallState) -> Void)?
  var onDecline: ((Leg) -> Void)?

  // CallKit
  private(set) var screens: [Screen] = []
  private(set) var requests: [CallKitRequest] = []
  private var starting: [UUID: String] = [:]
  private var groups = 0
  /// iOS refuses the next start.
  var refusesStart = false
  var refusesHolds = false
  /// And only to take a call off hold.
  var refusesResumes = false
  /// How often iOS was asked to resume a call.
  private(set) var resumesAsked = 0
  /// liblinphone won't end a call with plain media just now.
  var refusesEnds = false
  var isSignedIn = true

  /// The phone's dialler is open for an emergency call, and the user has done
  /// nothing here since: nothing of ours may go out.
  var emergency = false
  /// An ordinary mobile call is up, on hold or not.
  var mobileCall = false { didSet { marksLeft() } }
  /// The rules must not depend on it: see `CallCoordinator.diallerLasts`.
  var listsDialler = true
  private var diallerOpened: Date?
  /// iOS is asked to take it off hold only as somebody resumes it.
  func waitsForTap(_ s: Screen) -> Bool {
    s.keepsQuiet || mobileCall || diallerOpened.map { s.since < $0 + CallCoordinator.diallerLasts } ?? false
  }
  private func marksLeft() { for s in screens where s.group != nil && waitsForTap(s) { s.wasLeft = true } }

  /// The number every call has, in and out: one company's line. The rules must
  /// not notice. A call's own `number` stays the test's name for it, and travels
  /// in the caller's name.
  var oneNumber: String?
  static let caller = "Caller "
  /// Ours for the newest call placed: until its INVITE is out it has no name.
  private var dialled = ""
  private var names: [String: String] = [:]

  func place(_ number: String, waits: Bool) throws -> String {
    let before = dialled
    dialled = number
    do {
      return try calls.place(number: oneNumber ?? number, callerId: nil, waits: waits)
    } catch {
      // The one that waits already keeps its name.
      dialled = before
      throw error
    }
  }
  private static func named(_ name: String?) -> String? {
    name.flatMap { $0.hasPrefix(caller) ? String($0.dropFirst(caller.count)) : nil }
  }

  // The audio session (`EngineEarlyClose`).
  /// CallKit has given it to the app.
  private(set) var isAudioActive = false
  /// What liblinphone has been told.
  private(set) var liblinphoneHasSession = false
  /// iOS never closes the session between two calls.
  var keepsSession = false
  /// iOS opens the session only when it is let (`opensLate`).
  var opensLater = false
  var isAudioInterrupted = false
  /// The order of things in an answer.
  fileprivate(set) var story: [String] = []
  var packetsAreSent = true
  private lazy var earlyClose = EngineEarlyClose(host: self, scheduler: clock, clock: { [clock] in clock.now })

  init() {
    var n = 0
    calls = EngineCalls(
      host: self, scheduler: clock, clock: { [clock] in clock.now },
      newId: {
        n += 1
        return "c\(n)"
      })
    let start = clock.now
    var signedIn: @MainActor () -> Bool = { true }
    coordinator = CallCoordinator(
      kit: self, scheduler: clock, emergencyNumber: { EmergencyNumbers.emergencyNumber(in: $0) }, isSignedIn: { signedIn() },
      clock: PushCallClock(
        now: { [clock] in MainActor.assumeIsolated { clock.now } },
        uptime: { [clock] in MainActor.assumeIsolated { clock.now.timeIntervalSince(start) } }))
    signedIn = { [unowned self] in isSignedIn }
    coordinator.control = self
    coordinator.hasOtherCall = { [unowned self] in (emergency && listsDialler) || mobileCall }
    calls.reporting = coordinator
  }

  func sends(_ what: String) {
    if emergency { fault("\(what) went out while the phone's dialler had an emergency number") }
  }

  // ---- liblinphone

  fileprivate func takeSound(for leg: Leg) throws {
    if let joined = legs.compactMap(\.conference).first(where: \.isIn) {
      joined.isIn = false
      return
    }
    let idle: Set<LpCallState> = [.paused, .pausing, .incomingReceived, .end, .error, .released]
    for other in legs where other !== leg && other.conference == nil && !idle.contains(other.state) { try other.pause() }
  }

  /// The call ends, here or there; `released` comes on the next turn.
  func over(_ leg: Leg, _ state: LpCallState = .end) {
    let merged = leg.conference
    leg.conference = nil
    leg.go(state)
    guard let merged, let last = legs.first(where: { $0.conference === merged }) else { return }
    last.conference = nil
    if last.state == .pausedByRemote || last.isOver { return }
    if merged.isIn {
      if last.state == .streamsRunning { last.go(.updating) }
    } else if last.state == .streamsRunning {
      last.go(.pausing)
    }
  }

  /// Everything posted, and what has ended is released.
  func turn() {
    clock.advance(0)
    for leg in legs where [.end, .error].contains(leg.state) { leg.go(.released) }
    legs.removeAll { $0.state == .released }
    clock.advance(0)
    // The last call it showed live has gone: iOS closes the session.
    if !screens.contains(where: { $0.active && !$0.held }) { coordinator.audioDeactivated() }
  }

  @discardableResult
  func invited(_ number: String, push: String? = nil) -> Leg {
    let leg = Leg(self, incoming: true, number: number)
    if let push { leg.headers["X-VP-Push-Id"] = push }
    legs.append(leg)
    leg.go(.incomingReceived)
    turn()
    return leg
  }

  /// The far end answers what is on its way to it.
  func answers(_ leg: Leg, _ yes: Bool = true) {
    if leg.referring {
      leg.referring = false
      // Taken over: they hang up. Refused: the call goes on.
      if yes { over(leg) } else { calls.transferChanged(leg, .error) }
      return turn()
    }
    let running: LpCallState = leg.heldByThem ? .pausedByRemote : .streamsRunning
    switch leg.state {
    case .pausing:
      leg.soundStopped = !yes
      leg.go(yes ? .paused : running)
    case .resuming: leg.go(yes ? running : .paused)
    case .updating, .updatedByRemote:
      leg.soundStopped = false
      leg.go(running)
    case .outgoingInit: leg.go(.outgoingProgress)
    case .outgoingProgress: leg.go(.outgoingRinging)
    case .outgoingRinging:
      leg.go(.connected)
      leg.go(.streamsRunning)
    default: break
    }
    turn()
  }

  /// The far end holds us, or takes us back.
  func theyHold(_ leg: Leg, _ on: Bool) {
    guard [.streamsRunning, .pausedByRemote, .paused].contains(leg.state) else { return }
    leg.heldByThem = on
    leg.soundStopped = false
    let ours = leg.state == .paused
    leg.go(.updatedByRemote)
    leg.go(ours ? .paused : on ? .pausedByRemote : .streamsRunning)
    turn()
  }

  func newCore(restarting: Bool) {
    // As `stopCore`: the unit goes with the Core.
    earlyClose.forget()
    (isAudioActive, liblinphoneHasSession) = (false, false)
    legs = []
    (ringingLeg, isBeeping) = (nil, false)
    isRunning = false
    calls.engineStopped(restarting: restarting)
    coordinator.engineStopped(restarting: restarting)
    isRunning = true
    isMuted = false
    coordinator.engineStarted()
    turn()
  }

  // ---- the app

  func id(_ leg: Leg) -> String? { shown.values.first { $0.number == leg.number }?.id }
  func state(_ leg: Leg) -> VpCallState? { shown.values.first { $0.number == leg.number }?.state }
  func leg(_ id: String) -> Leg? { shown[id].flatMap { s in legs.first { $0.number == s.number } } }

  /// As the app does it before the dialler opens (`willOpenDialler`).
  func opensDiallerForEmergency() {
    for s in screens where s.active || shown.values.contains(where: { $0.number == s.number && $0.connectedAt != nil }) {
      s.keepsQuiet = true
    }
    screens.forEach { $0.isTapped = false }
    diallerOpened = clock.now
    marksLeft()
    // Nothing goes out as it opens either.
    emergency = true
    coordinator.cancelWaitingCall()
    calls.cancelWaiting()
    turn()
  }

  // ---- CallKit

  func screen(_ leg: Leg) -> Screen? { screens.first { $0.number == leg.number } }

  /// The user's tap on iOS's screen, or iOS itself. True when the app took it.
  @discardableResult
  func perform(_ request: CallKitRequest) -> Bool {
    var took: [Bool] = []
    let handsOver = isAudioActive
    switch request {
    case .start(let id, let handle):
      guard let number = starting.removeValue(forKey: id) else { return false }
      holdOthers(than: id)
      coordinator.performStart(id, handle.value) { ok in
        took.append(ok)
        if ok {
          self.screens.append(Screen(id, outgoing: true, number: number))
          self.screens.last?.since = self.clock.now
        }
      }
    case .answer(let id):
      guard let s = screens.first(where: { $0.id == id }) else { return false }
      holdOthers(than: id)
      coordinator.performAnswer(id) { ok in
        took.append(ok)
        if ok { s.active = true }
      }
    case .hold(let id, let on):
      guard let s = screens.first(where: { $0.id == id }) else { return false }
      if !on { holdOthers(than: id) }
      coordinator.performHold(id, on) { ok in
        took.append(ok)
        if ok { (s.held, s.wasLeft) = (on, s.wasLeft && on) }
      }
    case .mute(let id, let on):
      guard let s = screens.first(where: { $0.id == id }) else { return false }
      coordinator.performMute(id, on) { ok in
        took.append(ok)
        if ok { s.muted = on }
      }
    case .group(let id, nil):
      guard let s = screens.first(where: { $0.id == id }) else { return false }
      coordinator.performGroup(id, with: nil) { ok in
        took.append(ok)
        guard ok, let group = s.group else { return }
        // One call is no group.
        for other in self.screens where other.group == group { other.group = nil }
      }
    case .group(let id, let other):
      guard let a = screens.first(where: { $0.id == id }), let b = screens.first(where: { $0.id == other }) else {
        return false
      }
      coordinator.performGroup(id, with: other) { ok in
        took.append(ok)
        guard ok else { return }
        self.groups += 1
        // Whoever was on hold still is (an iPhone on iOS 26.5, 27 Dec 2026).
        let quiet = a.keepsQuiet || b.keepsQuiet
        for s in [a, b] { (s.group, s.keepsQuiet, s.isResumed) = (self.groups, quiet, false) }
        self.marksLeft()
      }
    }
    if took.count > 1 { fault("an action completed twice") }
    if case .answer = request, took == [true] { story.append("fulfilled") }
    if case .answer = request, handsOver, took == [true], !keepsSession { coordinator.audioDeactivated() }
    session()
    turn()
    return took == [true]
  }

  /// iOS opens the session for a call that is live on its screen, and closes it
  /// when there is none.
  private func session() {
    if screens.contains(where: { $0.active && !$0.held }) {
      if !opensLater { coordinator.audioActivated() }
    } else {
      coordinator.audioDeactivated()
    }
  }

  func opensLate() {
    opensLater = false
    session()
  }

  private func holdOthers(than id: UUID) {
    let group = screens.first { $0.id == id }?.group
    for s in screens where s.id != id && s.active && !s.held && (group == nil || s.group != group) {
      // Not `perform`: iOS does all of it in one go.
      coordinator.performHold(s.id, true) { if $0 { s.held = true } }
    }
  }

  /// One call is no group.
  private func gone(_ id: UUID) {
    screens.removeAll { $0.id == id }
    for s in screens where !screens.contains(where: { $0 !== s && $0.group == s.group }) { s.group = nil }
  }

  /// iOS takes a hold or a resume that changes nothing on its screen, and never
  /// performs it. Nobody has seen it do so; the app must not depend on it.
  var dropsWhatChangesNothing = false

  func performRequests() {
    while !requests.isEmpty { performOne() }
  }
  func performOne() {
    if requests.isEmpty { return }
    let request = requests.removeFirst()
    if dropsWhatChangesNothing, case .hold(let id, let on) = request, screens.first(where: { $0.id == id })?.held == on {
      return
    }
    perform(request)
  }

  /// CallKit has started over: its calls, its requests and the session are gone.
  func resets() {
    (screens, requests, starting) = ([], [], [:])
    coordinator.providerReset()
    turn()
  }

  /// As the app's sign-out: what waits is dropped, the un-REGISTER is out for a
  /// while (`meanwhile`), and then the engine stops.
  func signsOut(_ meanwhile: () -> Void = {}) {
    isSignedIn = false
    calls.cancelWaiting()
    turn()
    meanwhile()
    newCore(restarting: false)
  }

  /// Nobody answers it, and after a minute iOS ends it.
  func minuteIsUp(_ s: Screen) {
    clock.advance(max(0, 60.06 - clock.now.timeIntervalSince(s.since)))
    turn()
    if !s.active, screens.contains(where: { $0 === s }) { endsInCallKit(s) }
  }

  func endsInCallKit(_ s: Screen) {
    gone(s.id)
    coordinator.performEnd(s.id) { _ in }
    session()
    turn()
  }

  // ---- shortcuts for the tests that tell one story

  /// A call that came in, was answered on iOS's screen, and is up.
  func up(_ number: String) -> Leg {
    let leg = invited(number)
    perform(.answer(screen(leg)!.id))
    performRequests()
    return leg
  }

  func settle() {
    for _ in 0..<50 {
      for leg in legs where !leg.isRinging { if leg.referring || EngineHoldPlan.isBusy(leg.state) { answers(leg) } }
      performRequests()
      turn()
    }
  }
}

extension CallsTogether: EngineCallHost {
  var domain: String? { "democo.sip.example.com" }
  var microphoneGranted: Bool { true }
  var isSrtpOnly: Bool { true }
  var signallingIsTls: Bool { true }
  func callWaiting() {}
  func invite(_ uri: String, callerId: EngineCallerId?) throws -> (any EngineCallLeg)? {
    sends("an INVITE")
    let leg = Leg(self, incoming: false, number: oneNumber == nil ? String(uri.dropFirst(4).prefix { $0 != "@" }) : dialled)
    do { try takeSound(for: leg) } catch { return nil }
    legs.append(leg)
    leg.go(.outgoingInit)
    leg.go(.outgoingProgress)
    return leg
  }
  func prepareAudio() { story.append("prepared") }
  func sayAudioClosed() {
    story.append("early")
    earlyClose.say()
  }
  func merge(_ a: any EngineCallLeg, _ b: any EngineCallLeg) throws {
    sends("a merge")
    let both = [a, b].compactMap { $0 as? Leg }
    // As liblinphone: a call can't be added to the conference it is in.
    if both.count == 2, both.allSatisfy({ $0.conference != nil }) { throw EngineRefused() }
    guard both.allSatisfy({ $0.canBeHeld || $0.state == .paused }) else { throw EngineRefused() }
    // The one added second is taken for the first one's phone calling again, and
    // the first is ended (ServerConference::addParticipant).
    let (first, second) = (both[0].party, both[1].party)
    if first.contact == second.contact, first.user == second.user || second.user == "anonymous" { return over(both[0]) }
    // A new sound card, and the route of the live call only if that goes in first.
    if both[0].state == .paused { isOnSpeaker = false }
    insideMerge?()
    let conference = Conference()
    both.forEach { $0.conference = conference }
    for leg in both where leg.state == .paused { leg.go(.resuming) }
    // One that runs is sent a new offer, which starts its sound again after a refused
    // hold (ServerConference::addParticipant, StreamsRunning).
    for leg in both where leg.soundStopped && leg.state == .streamsRunning { leg.go(.updating) }
  }
  func speakerAgain() {
    speakerAgains += 1
    isOnSpeaker = true
  }
  func leaveMerge(_ leg: any EngineCallLeg) throws { (leg as? Leg)?.conference?.isIn = false }
  func rejoinMerge(_ leg: any EngineCallLeg) throws {
    if legs.contains(where: \.locksSound) { throw EngineRefused() }
    for other in legs where other.conference == nil && other.canBeHeld { try other.pause() }
    (leg as? Leg)?.conference?.isIn = true
  }
  func terminateAll() throws {
    if refusesEnds { throw EngineRefused() }
    for leg in legs where !leg.isOver { over(leg) }
  }
  func commandFailed(callId: String, _ command: EngineCommand, reason: String?) {
    failures.append("\(callId) \(reason ?? command.rawValue)")
    onFailure?(callId, command)
  }
  func hasOtherLines(than line: EngineLineCalled) -> Bool { false }
  func contactName(for number: String) -> String? { nil }
  func callArrived() {}
  func callsChanged() {}
  func answerNeededMicrophone() {}
  func mutedChanged(_ muted: Bool) { coordinator.muteChanged(muted) }
  func merging(callIdA: String, callIdB: String) { coordinator.merged(callIdA: callIdA, callIdB: callIdB) }
  func emit(_ call: EngineCallSnapshot) {
    if ends[call.id] != nil { fault("the app hears of a call that has ended") }
    if call.state == .ended { ends[call.id, default: 0] += 1 }
    var call = call
    if oneNumber != nil {
      let name = Self.named(call.name) ?? names[call.id] ?? dialled
      names[call.id] = name
      call.number = name
    }
    shown[call.id] = call
    onEmit?(call.state)
    if !calls.hasLiveCall { earlyClose.callsEnded() }
  }
  func log(_ message: String, level: String) {}
}

extension CallsTogether: EngineEarlyCloseHost {
  func tellLiblinphone(audioActive: Bool) {
    story.append("liblinphone told \(audioActive ? "open" : "closed")")
    liblinphoneHasSession = audioActive
  }
  var packetsSent: (call: String, count: UInt64)? {
    guard let leg = legs.first(where: { $0.state == .streamsRunning }) else { return nil }
    // 50 a second, for as long as the clock has run.
    return (leg.number, packetsAreSent ? UInt64(clock.now.timeIntervalSince1970 * 50) : 7)
  }
}

extension CallsTogether: VpCallControlling, VpCallMerging {
  var hasLiveCall: Bool { calls.hasLiveCall }
  func placeCall(number: String, callerId: String?) throws -> String { try calls.place(number: number, callerId: callerId) }
  func startCall(callId: String) throws { try calls.startCall(callId) }
  func startRefused(callId: String) { calls.startRefused(callId) }
  func whenSent(callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void) { calls.whenSent(callId, done) }
  func answer(callId: String) throws { try calls.answer(callId, fromSystem: true) }
  func decline(callId: String) throws { try calls.decline(callId) }
  func hangUp(callId: String) throws { try calls.hangUp(callId) }
  func rangOut(callId: String) throws { try calls.ringOut(callId) }
  func setHeld(callId: String, held: Bool) throws { try calls.setHeld(callId, held) }
  func keepOnHold(callId: String) throws { try calls.keepOnHold(callId) }
  func setMuted(_ muted: Bool) { try? calls.setMuted(muted) }
  func sendDtmf(callId: String, digits: String) throws {}
  func audioSessionActivated() {
    story.append("iOS opens")
    (isAudioActive, liblinphoneHasSession) = (true, true)
    earlyClose.opened()
  }
  func audioSessionDeactivated() {
    story.append("iOS closes")
    (isAudioActive, liblinphoneHasSession) = (false, false)
    earlyClose.closed()
  }
  func wakeForPush(pushId: String?) { calls.pushArrived() }
  func merge(callIdA: String, callIdB: String) throws { try calls.merge(callIdA, callIdB) }
  func systemMergeRefused(callId: String, _ error: any Error) {
    failures.append("\(callId) \(EngineMergeRule.reason(error) ?? "merge")")
  }
}

extension CallsTogether: CallKitPresenting {
  func reportIncoming(_ call: UUID, _ display: CallKitDisplay, _ done: @escaping @MainActor (CallKitRefusal?) -> Void) {
    if screens.contains(where: { $0.id == call }) { return done(.alreadyExists) }
    if screens.count >= CallCoordinator.maximumCalls { return done(.unknown) }
    screens.append(Screen(call, outgoing: false, number: Self.named(display.name) ?? display.handle.value))
    screens.last?.since = clock.now
    done(nil)
  }
  func update(_ call: UUID, _ display: CallKitDisplay) {
    if oneNumber != nil, display.name == nil { return }
    screens.first { $0.id == call }?.number = Self.named(display.name) ?? display.handle.value
  }
  func reportEnded(_ call: UUID, _ reason: CallKitEndReason) {
    if !screens.contains(where: { $0.id == call }) { fault("CallKit is told of an end it knows, or never had") }
    gone(call)
  }
  func reportOutgoingConnecting(_ call: UUID) {}
  func reportOutgoingConnected(_ call: UUID) {}
  func keepAwake(_ on: Bool) {}
  func request(_ request: CallKitRequest, _ done: @escaping @MainActor (Bool) -> Void) {
    if case .start(let id, let handle) = request {
      if refusesStart || screens.count >= CallCoordinator.maximumCalls { return done(false) }
      starting[id] = oneNumber == nil ? handle.value : dialled
    }
    var isRefused = false
    if case .hold(_, let on) = request {
      if !on { resumesAsked += 1 }
      if refusesHolds { return done(false) }
      isRefused = !on && refusesResumes
    }
    var asked: UUID?
    switch request {
    case .hold(let id, false), .answer(let id): asked = id
    default: break
    }
    if countsTaps, let s = screens.first(where: { $0.id == asked }), waitsForTap(s) {
      if !s.isTapped { fault("iOS is asked, and nobody has tapped") }
      s.isTapped = false
    }
    // Whatever it comes from.
    switch request {
    case .group: sends("a group request to iOS")
    case .hold(_, false): sends("a resume to iOS")
    case .answer: sends("an answer to iOS")
    case .start: sends("a start to iOS")
    default: break
    }
    if isRefused {
      screens.first { $0.id == asked }?.wasLeft = true
      return done(false)
    }
    requests.append(request)
    done(true)
  }
}
