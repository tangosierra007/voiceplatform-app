import Foundation

/// One liblinphone call, as the engine's rules need it. The commands throw when
/// liblinphone refuses.
@MainActor public protocol EngineCallLeg: AnyObject {
  /// Read from liblinphone, not remembered.
  var state: LpCallState { get }
  var isIncoming: Bool { get }
  /// The remote address's user part and display name.
  var remoteUser: String? { get }
  var remoteName: String? { get }
  /// The whole address, to notice when it changes.
  var remoteUri: String? { get }
  /// The SIP Call-ID, the same in every branch of one call. Never logged.
  var sipCallId: String? { get }
  /// The current params'.
  var encryption: MediaSecurity.Encryption { get }
  /// The suite's name, once both directions have their keys.
  var srtpSuite: String? { get }
  var audioCodec: String? { get }
  var ending: EngineCallEnding { get }

  /// From the INVITE, or from the reply to ours; nil when it isn't there.
  func remoteHeader(_ name: String) -> String?

  /// 200 OK, SRTP only.
  func accept() throws
  /// 486 Busy Here: the user doesn't take it.
  func declineBusy() throws
  /// 480 Temporarily Unavailable: this phone is going away.
  func declineUnavailable() throws
  /// No beep for this ringing call in another one, from now on. liblinphone starts it
  /// again by itself when some other call stops ringing.
  func hush()
  /// 302 to `uri`.
  func redirect(to uri: String) throws
  /// BYE. liblinphone makes 603 of it for an incoming call without a 200, and
  /// that ends the call on the user's other phones too: only `EngineCalls.leave`
  /// calls it.
  func terminate() throws
  func pause() throws
  func resume() throws
  /// This call's own switch, beside the user's Mute. It counts for streams that
  /// start later too.
  func muteMicrophone(_ on: Bool)
  /// A re-INVITE for the sound that `pause` stopped.
  func restoreSound() throws
  /// The far end, for `EngineMergeRule`.
  var party: EngineMergeParty { get }
  /// Read from liblinphone. It refuses `pause` on a merged call: hold goes
  /// through `EngineCallHost.leaveMerge`.
  var merged: EngineMergeState { get }
  /// RFC 4733. Only for `EngineTones`: liblinphone loses one that comes too soon.
  func sendDtmf(_ digit: Character) throws
  /// RTP packets, by the audio stream that runs now; nil without one.
  var packetsSent: UInt64? { get }
  /// REFER to `uri`.
  func transfer(to uri: String) throws
  /// REFER with Replaces naming the other call's dialog.
  func transfer(to other: any EngineCallLeg) throws

  /// While on, liblinphone ends the call when a 301 or 302 answers our INVITE,
  /// where it would send the INVITE on to the new address by itself. On only
  /// until the call is answered.
  func refuseRedirects(_ on: Bool)
  /// It sent the INVITE on all the same.
  var followedRedirect: Bool { get }
  /// From inside `outgoingInit` only, before the INVITE is written: it then goes
  /// to an address that means nothing. liblinphone can't be stopped there.
  func disarm()
}

/// A call and the conference this phone mixes for a merge.
public enum EngineMergeState: Sendable {
  case none
  /// We are in it: the call is live.
  case joined
  /// We have left it: the others still hear each other, and nobody hears us.
  case left
}

/// How liblinphone says a call ended.
public struct EngineCallEnding: Equatable, Sendable {
  public var logStatus: LpCallStatus
  public var reason: LpReason
  public var proto: String?
  public var protocolCode: Int

  public init(
    logStatus: LpCallStatus = .unknown, reason: LpReason = .none, proto: String? = nil, protocolCode: Int = 0
  ) {
    self.logStatus = logStatus
    self.reason = reason
    self.proto = proto
    self.protocolCode = protocolCode
  }
}

/// A call as the app sees it. The header values are raw; Dart parses them.
public struct EngineCallSnapshot: Equatable, Sendable {
  public var id: String
  public var incoming: Bool
  public var state: VpCallState
  public var number: String
  public var name: String?
  public var startedAt: Date
  public var connectedAt: Date?
  public var muted: Bool
  public var encrypted: Bool
  public var hdAudio: Bool
  public var endReason: VpEndReason?
  public var called: String?
  public var alsoRinging: String?
  public var repeatCount: String?
  public var lastAnswered: String?
  public var callerApplied: String?
  /// In a merge, live or on hold.
  public var merged = false
}

/// The Core and the account, as the calls need them.
@MainActor public protocol EngineCallHost: AnyObject {
  var isRunning: Bool { get }
  /// The account's SIP domain; nil without an account.
  var domain: String? { get }
  /// Registered now, refreshing included.
  var isRegistered: Bool { get }
  var microphoneGranted: Bool { get }
  /// The Core is set to SRTP, mandatory (APP13).
  var isSrtpOnly: Bool { get }
  /// The account's signalling is TLS.
  var signallingIsTls: Bool { get }
  var isMuted: Bool { get set }

  /// Not registered now, but it may be in a moment: the app is opening.
  var registrationMayCome: Bool { get }
  /// A call waits for the registration: hurry it up.
  func callWaiting()

  /// Sends the INVITE, SRTP only; nil when liblinphone refuses.
  func invite(_ uri: String, callerId: EngineCallerId?) throws -> (any EngineCallLeg)?
  /// CallKit is about to activate the audio session for a call.
  func prepareAudio()
  /// CallKit has given us the session and not taken it back.
  var isAudioActive: Bool { get }
  /// iOS is about to close the session and open it again (`EngineEarlyClose`).
  func sayAudioClosed()
  /// Mixes the two on this phone. `a` goes in first.
  func merge(_ a: any EngineCallLeg, _ b: any EngineCallLeg) throws
  /// Nil while CallKit hasn't given us the session, or iOS has given it to something
  /// else, such as a mobile call.
  var sound: EngineSound? { get }
  func speakerAgain()
  /// Our own part of the merge `leg` is in. The calls in it stay up.
  func leaveMerge(_ leg: any EngineCallLeg) throws
  func rejoinMerge(_ leg: any EngineCallLeg) throws
  func terminateAll() throws
  /// Something the app was told had begun has failed. `reason` is one of
  /// `EngineMergeRule`'s, or nil.
  func commandFailed(callId: String, _ command: EngineCommand, reason: String?)

  /// A call came in on `line`: whether this user has others, so that it is worth
  /// saying which.
  func hasOtherLines(than line: EngineLineCalled) -> Bool
  /// From the phone's own contacts, when the app may read them.
  func contactName(for number: String) -> String?

  func callArrived()
  func callsChanged()
  /// A call answered on the system's screen is lost for want of the microphone.
  func answerNeededMicrophone()
  /// For CallKit's own mute button and its grouping of calls.
  func mutedChanged(_ muted: Bool)
  func merging(callIdA: String, callIdB: String)
  func emit(_ call: EngineCallSnapshot)
  func log(_ message: String, level: String)
}

/// Every call on the engine: which commands each state allows, what the app and
/// CallKit are told, and the SRTP rule. The same behaviour as LinphoneEngine.kt.
///
/// liblinphone can place calls by itself: for a REFER, or for a 302 to our own
/// INVITE. The user asked for neither, so neither is allowed: both are switched
/// off where they can be, and any outgoing leg that `place`
/// didn't ask for, or that changes its address before it is answered, is ended.
///
/// The commands may be called from inside `legChanged`, which runs in
/// liblinphone's own callback: CallKit can answer a pushed call before its
/// INVITE is here, and then answers from within `incomingInvite`. Such a command
/// is checked at once and carried out when the callback has returned.
@MainActor public final class EngineCalls {
  public weak var reporting: (any VpCallReporting)?

  private weak var host: (any EngineCallHost)?
  private let scheduler: any VpScheduling
  private let clock: () -> Date
  private let newId: () -> String
  private let dialOnly: EngineDialOnly
  private var calls: [Tracked] = []
  /// Over for everybody but liblinphone: they ring until the caller goes (`ringOut`).
  private var quiet: [Tracked] = []
  private var callbackDepth = 0
  private var steps: [Step] = []
  private var settling = false
  /// `host.merge` is running.
  private var merging = false
  /// The app must be updated: the calls that are up may finish, and no more.
  public private(set) var refusesNewCalls = false
  /// The SIP Call-IDs of calls the user has answered, declined or ended here. Longer
  /// than the edge holds a call (8 s).
  private var settled: [(id: String, at: Date)] = []
  private static let settledFor: TimeInterval = 30

  /// INVITEs refused here and VoIP pushes, to match them: iOS shows a call for
  /// each push, and that one has to end.
  private var refusedInvites: [(callId: String, caller: VpCallerDisplay, at: Date)] = []
  private var unmatchedPush: Date?

  /// A call the user asked for whose INVITE isn't out: the phone has to register
  /// first, or CallKit to accept it. There is never more than one.
  private final class Waiting {
    let id: String
    let number: String
    let callerId: EngineCallerId?
    let startedAt: Date
    /// When CallKit was asked; nil while it waits for the registration.
    var askedCallKit: Date?
    var cancelTimeout: (() -> Void)?
    var whenSent: [@MainActor (VpEngineError?) -> Void] = []
    init(id: String, number: String, callerId: EngineCallerId?, startedAt: Date) {
      self.id = id
      self.number = number
      self.callerId = callerId
      self.startedAt = startedAt
    }
  }
  private var waiting: Waiting?
  /// Its INVITE is going out now, so the new leg takes its id.
  private var inviting: Waiting?
  /// Why the last call that never went out didn't, for `whenSent`.
  private var unsent: (id: String, error: VpEngineError?)?
  /// `host.invite` is running: an outgoing leg that appears now is ours.
  private var placing = false

  /// As long as a call from Siri or a car waits (`CallCoordinator`).
  public static let registrationWait: TimeInterval = 10
  static let registrationRetry: TimeInterval = 1
  /// CallKit normally answers in a fraction of a second.
  public static let callKitWait: TimeInterval = 5
  /// Then the app is told as it stands: an offer that comes late, in the ACK.
  static let mediaWait: TimeInterval = 1
  /// "Hold & Accept" holds one call and answers the other in one go.
  static let sameTap: TimeInterval = 1
  /// How long the far end has to answer a hold or a resume, and a transfer or
  /// merge has to wait for it. SIP itself allows 32 seconds.
  public static let answerWait: TimeInterval = 10
  /// How long a call that rang out may go on unseen. The edge gives a phone 60 s from
  /// the INVITE, and that comes at most 13 s after the push CallKit counts from.
  static let hiddenFor: TimeInterval = 20
  /// As long as CallKit's side waits for a push's INVITE.
  static let pushMatch: TimeInterval = CallCoordinator.inviteTimeout

  public init(
    host: any EngineCallHost, scheduler: any VpScheduling, clock: @escaping () -> Date = { Date() },
    newId: @escaping () -> String = EngineCalls.randomId, dialOnly: EngineDialOnly = .off
  ) {
    self.host = host
    self.scheduler = scheduler
    self.clock = clock
    self.newId = newId
    self.dialOnly = dialOnly
  }

  /// `call-` and 16 hex characters, as on Android.
  public nonisolated static func randomId() -> String {
    let hex = String(UInt64.random(in: 0...UInt64.max), radix: 16)
    return "call-" + String(repeating: "0", count: 16 - hex.count) + hex
  }

  // MARK: State

  /// A call whose INVITE isn't out yet included.
  public var hasLiveCall: Bool { waiting != nil || hasDialledCall }

  /// liblinphone has it, so the Core can't be replaced.
  public var hasDialledCall: Bool { calls.contains { $0.state != .ended } }

  /// Every call here is an incoming one that nobody has answered.
  public var onlyRings: Bool {
    let live = calls.filter { $0.state != .ended }
    return waiting == nil && !live.isEmpty && live.allSatisfy(isUnanswered)
  }

  /// Whether each 480 of `refuseRinging` has reached the edge, as its ACK ends the
  /// transaction. Read from liblinphone: the engine may be past its delegate.
  public var refusalsAreOut: Bool { (calls + quiet).allSatisfy { !$0.leaves480 || $0.leg.state == .released } }

  /// liblinphone still has something to send or to wait for.
  public var hasLegs: Bool { !calls.isEmpty }

  /// Of every call not ended.
  public var liveStates: [VpCallState] {
    (waiting == nil ? [] : [.dialling]) + calls.filter { !$0.isHidden && $0.state != .ended }.map(\.state)
  }

  /// A call's state, or nil if it isn't tracked.
  public func state(of callId: String) -> VpCallState? {
    if waiting?.id == callId { return .dialling }
    return calls.first { $0.id == callId }?.state
  }

  public var connected: [(id: String, leg: any EngineCallLeg)] {
    calls.filter { $0.state == .connected && !$0.isHidden }.map { ($0.id, $0.leg) }
  }

  /// Every call not ended, again, for a Flutter engine that attaches late.
  public func sync() {
    if let waiting { host?.emit(snapshot(waiting)) }
    for t in calls where t.state != .ended && !t.isHidden && !t.awaitingMedia { host?.emit(snapshot(t)) }
  }

  // MARK: Commands

  /// Never a call, a transfer or anything else to an emergency number, whatever
  /// state the engine is in; before every other check. The shared rule decides,
  /// exactly as on Android.
  public func refuseEmergency(_ number: String) throws {
    if EmergencyNumbers.isEmergency(number) {
      log("emergency number refused: use the phone dialler")
      throw VpEngineError.emergencyUseDialler
    }
  }

  /// A test build's own limit, after the emergency check and never in its place.
  private func refuseOutsideTest(_ number: String) throws {
    if dialOnly.allows(number) { return }
    log("number refused: this test build may not call it")
    throw VpEngineError.invalidState("This test build may not call that number")
  }

  /// The app is below the minimum version and unregisters once the calls that are
  /// up have ended. Until then a new one is refused: from here with an error, from
  /// outside with 486, so the user's other phones go on ringing. Off again when
  /// the app registers.
  public func refuseNewCalls(_ on: Bool) {
    if on != refusesNewCalls { log(on ? "new calls are refused: the app must be updated" : "new calls are taken") }
    refusesNewCalls = on
    if !on { (refusedInvites, unmatchedPush) = ([], nil) }
  }

  /// CallKit accepts a call before its INVITE goes out. Otherwise the far end
  /// would ring for a call iOS then refuses. So this checks the call, asks
  /// CallKit, and gives the call's id: it shows as dialling, and `startCall`
  /// sends the INVITE. Without CallKit it goes out at once.
  ///
  /// `waits`: a call made as the app opens, before it has registered, waits for
  /// that first. An emergency number never gets that far.
  public func place(number: String, callerId: String?, waits: Bool = false) throws -> String {
    try refuseEmergency(number)
    try refuseOutsideTest(number)
    try refuseBelowMinimum()
    let callerId = try EngineCallerId.checked(callerId)
    // A second tap. liblinphone would send both.
    if let w = waiting, w.askedCallKit != nil || host.map(canDial) == true {
      log("call refused: \(w.id) is starting")
      throw VpEngineError.invalidState("Another call is starting")
    }
    if waits, let id = try wait(number, callerId) { return id }
    if reporting == nil { return try dial(number, callerId).id }
    try check(number)
    let w = Waiting(id: newId(), number: number, callerId: callerId, startedAt: clock())
    waiting = w
    host?.callsChanged()
    host?.emit(snapshot(w))
    askCallKit(w)
    return w.id
  }

  private func refuseBelowMinimum() throws {
    guard refusesNewCalls else { return }
    log("call refused: the app must be updated")
    throw VpEngineError.invalidState("The app must be updated to make calls")
  }

  /// The waiting call's id, or nil when there is nothing to wait for: `dial`
  /// places the call or says why not. With another call up it is refused at
  /// once, so the app can take that one off hold.
  private func wait(_ number: String, _ callerId: EngineCallerId?) throws -> String? {
    guard let host, !canDial(host), host.registrationMayCome, !hasLiveCall else { return nil }
    guard host.microphoneGranted else { throw VpEngineError.microphoneDenied }
    guard Rules.isDialable(Rules.dialString(number)) else { throw VpEngineError.invalidState("Not a dialable number") }
    let w = Waiting(id: newId(), number: number, callerId: callerId, startedAt: clock())
    waiting = w
    w.cancelTimeout = scheduler.after(Self.registrationWait) { [weak self, weak w] in
      guard let self, let w, self.waiting === w else { return }
      self.endWaiting(.networkLost, .notRegistered)
    }
    log("call \(w.id) waiting for the registration")
    host.callsChanged()
    host.emit(snapshot(w))
    host.callWaiting()
    return w.id
  }

  private func canDial(_ host: any EngineCallHost) -> Bool {
    host.isRunning && host.domain != nil && host.isRegistered
  }

  /// The account's state changed. It comes from inside liblinphone's callback,
  /// so what follows from it is posted.
  public func registrationChanged(_ state: LpRegistrationState, canRetry: Bool) {
    guard let w = waiting, w.askedCallKit == nil, state == .ok || (state == .failed && canRetry) else { return }
    _ = scheduler.after(state == .ok ? 0 : Self.registrationRetry) { [weak self, weak w] in
      // Registered twice in a row: CallKit is asked once.
      guard let self, let w, self.waiting === w, w.askedCallKit == nil else { return }
      if state == .ok { self.dialWaiting(w) } else { self.host?.callWaiting() }
    }
  }

  private func dialWaiting(_ w: Waiting) {
    // Gone again: another account may be on its way, so the wait goes on.
    guard let host, canDial(host) else { return }
    // The app was suspended meanwhile. Nobody expects this call any more.
    if clock().timeIntervalSince(w.startedAt) > Self.registrationWait { return endWaiting(.networkLost, .notRegistered) }
    w.cancelTimeout?()
    w.cancelTimeout = nil
    do {
      if reporting == nil { return try send(w) }
      try check(w.number)
    } catch {
      // `send` has ended it already.
      return endWaiting(.failed, Self.engineError(error))
    }
    askCallKit(w)
  }

  // MARK: CallKit first

  private func askCallKit(_ w: Waiting) {
    // All of it before the question: the answer may come at once.
    w.askedCallKit = clock()
    w.cancelTimeout = scheduler.after(Self.callKitWait) { [weak self, weak w] in
      if let self, let w, self.waiting === w { self.noAnswer(w) }
    }
    log("call \(w.id) asks CallKit")
    reporting?.outgoingStarted(callId: w.id, number: Rules.dialString(w.number))
  }

  private func noAnswer(_ w: Waiting) {
    log("call \(w.id): no answer from CallKit in \(Int(Self.callKitWait)) s", level: "ERROR")
    endWaiting(.failed, Self.notStarted)
  }

  /// CallKit has accepted the call: the INVITE goes out, once. Everything is
  /// checked again, as the phone may have lost its registration meanwhile. Throws
  /// when nothing was sent. The app has then heard that the call ended, and
  /// CallKit hears it from this.
  public func startCall(_ callId: String) throws {
    guard let w = waiting, w.id == callId, let asked = w.askedCallKit else { throw VpEngineError.noSuchCall(callId) }
    // The app was suspended meanwhile, and the timer with it.
    if clock().timeIntervalSince(asked) > Self.callKitWait {
      noAnswer(w)
      throw Self.notStarted
    }
    try send(w)
  }

  /// CallKit won't have it (a mobile call it can't hold, for example), or has
  /// forgotten it. Not a hang up: the user is told that the call didn't start.
  public func startRefused(_ callId: String) {
    guard let w = waiting, w.id == callId, w.askedCallKit != nil else { return }
    log("call \(w.id): refused by CallKit")
    endWaiting(.failed, Self.notStarted)
  }

  /// `done` comes once: nil when the call's INVITE is out, or the user has ended
  /// the call before that; otherwise why it never went out.
  public func whenSent(_ callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void) {
    if let w = waiting, w.id == callId { return w.whenSent.append(done) }
    done(unsent?.id == callId ? unsent?.error : nil)
  }

  private static let notStarted = VpEngineError.invalidState("The call was not started")
  private static func engineError(_ error: Error) -> VpEngineError { error as? VpEngineError ?? notStarted }

  private func send(_ w: Waiting) throws {
    w.cancelTimeout?()
    waiting = nil
    inviting = w
    defer { inviting = nil }
    do {
      _ = try dial(w.number, w.callerId)
      w.whenSent.forEach { $0(nil) }
    } catch {
      let error = Self.engineError(error)
      log("call \(w.id) not placed: \(error.code)")
      if !calls.contains(where: { $0.id == w.id }) { emitEnded(w, error == .notRegistered ? .networkLost : .failed) }
      tellUnsent(w, error)
      throw error
    }
  }

  /// It never became a SIP call. `networkLost` on a call that never connected
  /// means only this, so the app can say why. No `error` when the user ended it.
  private func endWaiting(_ reason: VpEndReason, _ error: VpEngineError? = nil) {
    guard let w = waiting else { return }
    w.cancelTimeout?()
    waiting = nil
    log("call \(w.id) not placed: \(reason)")
    if w.askedCallKit != nil { reporting?.ended(callId: w.id, reason: reason) }
    emitEnded(w, reason)
    tellUnsent(w, error)
  }

  private func emitEnded(_ w: Waiting, _ reason: VpEndReason) {
    host?.callsChanged()
    host?.emit(snapshot(w, ended: reason))
    unmuteWhenIdle()
  }

  private func tellUnsent(_ w: Waiting, _ error: VpEngineError?) {
    unsent = (w.id, error)
    w.whenSent.forEach { $0(error) }
  }

  /// Sign-out, or the user goes to the phone's dialler for an emergency number.
  /// Nothing the user tapped before may go out behind that: a transfer or merge
  /// that waits is dropped, a resume that isn't out yet is a hold again, and a call
  /// whose answer waits is refused, so nothing of ours competes with the phone's own
  /// call.
  public func cancelWaiting() {
    endWaiting(.local)
    for t in calls where t.answering { refuseAnswered(t) }
    drop { _ in true }
    for t in calls where t.hold.wanted == false {
      // One that is out counts as the user's: refused, it isn't asked for again.
      if t.leg.state == .resuming { t.hold.ask(false) } else { holdAgain(t) }
    }
  }

  /// Steps that no longer count. The user has done something else since, so
  /// nothing is said.
  private func drop(_ which: (Step) -> Bool) {
    let gone = steps.filter(which)
    steps.removeAll { step in gone.contains { $0 === step } }
    for step in gone {
      step.cancelTimeout?()
      step.undo()
    }
  }

  /// Everything that must be right before a call goes out, the emergency rule
  /// first. Gives the address to call.
  @discardableResult
  private func check(_ number: String) throws -> String {
    try refuseEmergency(number)
    try refuseOutsideTest(number)
    try refuseBelowMinimum()
    // Not started yet is not registered yet: a call from a contact's card can
    // start the app, and waits for both.
    guard let host, host.isRunning else { throw VpEngineError.notRegistered }
    if let refused = Rules.callGate(
      number: number, hasAccount: host.domain != nil, registered: host.isRegistered,
      microphone: host.microphoneGranted, emergencyNumber: EmergencyNumbers.emergencyNumber(in:))
    {
      throw refused
    }
    let uri = try target(number)
    try requireSrtpOnly(host)
    // liblinphone would refuse it at the INVITE, and by then iOS has put the first
    // one on hold for it.
    if calls.contains(where: { !$0.incoming && $0.state != .ended && Self.unanswered.contains($0.leg.state) }) {
      log("call refused: another one is still ringing out")
      throw VpEngineError.invalidState("Another call is ringing out")
    }
    return uri
  }

  private func dial(_ number: String, _ callerId: EngineCallerId?) throws -> Tracked {
    let uri = try check(number)
    guard let host else { throw VpEngineError.notRegistered }
    keepOthersHeld(nil)
    host.prepareAudio()
    placing = true
    defer { placing = false }
    guard let leg = try attempt("Call could not be placed", { try host.invite(uri, callerId: callerId) }) else {
      throw VpEngineError.invalidState("Call could not be placed")
    }
    // liblinphone has already called back with its first state, so the call may
    // be tracked, or even over.
    let t = track(leg)
    log("call \(t.id) outgoing")
    t.dialled = Rules.dialString(number)
    t.announced = true
    t.caller = caller(of: t)
    // The app has heard of the end already.
    if t.state == .ended { report(t, snapshot(t)) } else { publish(t) }
    return t
  }

  /// `fromSystem`: on CallKit's screen, which can't say why it failed. In our
  /// own, the app explains the microphone at once.
  public func answer(_ callId: String, fromSystem: Bool = false) throws {
    let host = try running()
    let t = try ringing(callId)
    guard host.microphoneGranted else {
      if fromSystem { host.answerNeededMicrophone() }
      throw VpEngineError.microphoneDenied
    }
    try requireSrtpOnly(host)
    if t.answering { return }
    keepOthersHeld(t)
    endUnanswered()
    let now = callbackDepth == 0 && soundIsFree(for: t)
    if now, fromSystem, takesHeldSound(t, host) { host.sayAudioClosed() }
    host.prepareAudio()
    if now { return try attempt("Answer failed") { try t.leg.accept() } }
    log("call \(t.id) answer waits")
    t.answering = true
    t.cancelAnswerTimeout = scheduler.after(Self.answerWait) { [weak self, weak t] in
      if let self, let t, t.answering { self.accept(t) }
    }
    settleSoon()
  }

  /// iOS is about to close the session of a call that this same tap put on hold,
  /// and open it again for `t`. In any other case nobody knows whether it will: a
  /// first call, an answer in our own app, a call held earlier, merged calls.
  private func takesHeldSound(_ t: Tracked, _ host: any EngineCallHost) -> Bool {
    guard host.isAudioActive else { return false }
    let others = calls.filter { $0 !== t && !$0.isHidden && $0.state != .ended }
    return !others.isEmpty
      && others.allSatisfy { other in
        guard let at = other.pausingAt, clock().timeIntervalSince(at) < Self.sameTap else { return false }
        return other.leg.merged == .none && (other.leg.state == .pausing || other.leg.state == .paused)
      }
  }

  /// A call of ours that nobody has answered can't be held, and keeps the sound
  /// from every other call. Answering another one ends it, as "End & Accept" on
  /// iOS's screen says.
  private func endUnanswered() {
    endWaiting(.local)
    for t in calls where !t.incoming && !t.isHidden && t.state != .ended && Self.unanswered.contains(t.leg.state) {
      log("call \(t.id) ends: another is answered")
      try? hangUp(t.id)
    }
  }

  /// liblinphone refuses an answer while another call can't be held.
  private func soundIsFree(for t: Tracked) -> Bool {
    !calls.contains {
      $0 !== t && $0.state != .ended && $0.leg.merged == .none
        && (Self.unanswered.contains($0.leg.state) || (EngineHoldPlan.isBusy($0.leg.state) && $0.leg.state != .pausing))
    }
  }

  /// An answer that waited. Refused now, nobody is waiting for the error.
  private func accept(_ t: Tracked) {
    answerIsSettled(t)
    guard t.state == .incoming else { return }
    // On hold before it is up: the user has gone back to another call since.
    // liblinphone holds that one for the answer all the same.
    let back = t.holdsWhenUp ? calls.first { $0 !== t && !$0.isHidden && $0.state == .connected && $0.leg.merged == .none } : nil
    do {
      try t.leg.accept()
      if let back, back.state == .heldByMe { try? takeOffHold(back) }
    } catch {
      log("call \(t.id): Answer failed, ending it", level: "ERROR")
      refuseAnswered(t)
    }
  }

  /// Answered here and not to be: 486, for this phone only, so that the user's
  /// others go on ringing. Hanging up would be 603, and stop them all.
  private func refuseAnswered(_ t: Tracked) {
    answerIsSettled(t)
    t.intent = .decline
    declineSoon(t)
  }

  private func answerIsSettled(_ t: Tracked) {
    t.answering = false
    t.cancelAnswerTimeout?()
    t.cancelAnswerTimeout = nil
  }

  /// This phone only; the platform keeps the other branches ringing.
  public func decline(_ callId: String) throws {
    let t = try ringing(callId)
    answerIsSettled(t)
    t.intent = .decline
    try perform("Decline failed", on: t) { try t.leg.declineBusy() }
  }

  /// Nobody has answered in the time iOS rings for. The app and CallKit's side hear
  /// what they hear of a caller who hangs up, once and now. liblinphone's call gets no
  /// answer: a 486 would be "busy" to the caller. It is out of `calls`, so nothing
  /// here counts it, answers it or ends it.
  public func ringOut(_ callId: String) throws {
    let t = try ringing(callId)
    guard isUnanswered(t), !t.answering else { throw VpEngineError.invalidState("Call is being answered") }
    log("call \(t.id) rang for iOS's minute: missed here, and no answer is sent")
    hide(t)
    t.state = .ended
    t.endReason = .remote
    ended(t)
    publish(t)
    unmuteWhenIdle()
  }

  /// It ends with the CANCEL. When that is lost with the connection, or never sent, a
  /// 480 ends it: one branch's answer, after the edge has stopped waiting for it.
  private func hide(_ t: Tracked) {
    calls.removeAll { $0 === t }
    quiet.append(t)
    t.leg.hush()
    _ = scheduler.after(Self.hiddenFor) { [weak self, weak t] in
      guard let self, let t, self.quiet.contains(where: { $0 === t }) else { return }
      self.refuseRinging([t])
    }
  }

  /// The caller has gone, or it got its 480.
  private func quietChanged(_ t: Tracked, _ state: LpCallState) {
    log("call \(t.id) \(state), after it rang out here")
    guard state == .released else { return }
    quiet.removeAll { $0 === t }
    remember(t.leg.sipCallId)
  }

  /// 302 to the extension's voicemail; the platform takes it as "voicemail now" (A5).
  public func toVoicemail(_ callId: String, voicemailUser: String) throws {
    let t = try ringing(callId)
    let uri = try target(voicemailUser)
    answerIsSettled(t)
    t.intent = .toVoicemail
    try perform("Redirect failed", on: t) { try t.leg.redirect(to: uri) }
  }

  public func hangUp(_ callId: String) throws {
    if waiting?.id == callId { return endWaiting(.local) }
    let t = try tracked(callId)
    // One that is refused is on its way out, with 486: a hang up would be 603,
    // and stop the user's other phones as well.
    if t.state == .ended || t.refused { return }
    answerIsSettled(t)
    t.intent = .hangUp
    t.referred = false
    // Tapped while the answer still waits for the sound.
    if isUnanswered(t) {
      if callbackDepth > 0 { return declineSoon(t) }
      if (try? leave(t)) == nil { declineSoon(t, after: 1) }
      return
    }
    // As on Android, a refusal is not an error: the call is ending already.
    try? perform("Hang up failed", on: t) { try self.leave(t) }
  }

  /// iOS is ending the app: every call ends here. A ringing one is refused for
  /// this phone only, so the others keep ringing.
  public func endAll() {
    endWaiting(.local)
    refuseRinging(calls)
    for t in calls where t.state != .ended && !isUnanswered(t) {
      t.intent = .hangUp
      try? leave(t)
    }
  }

  /// Before the engine stops, for whatever reason: 480 to each call that nobody has
  /// answered: the phone is going away, and 486 is the user's own no. The platform
  /// treats both as busy today, so nothing depends on which it is. True when one was
  /// sent. Also to those that ring out unseen, or they would get liblinphone's 603.
  @discardableResult public func refuseRinging() -> Bool {
    refuseRinging(calls.filter { $0.state != .ended } + quiet)
  }

  @discardableResult private func refuseRinging(_ ringing: [Tracked]) -> Bool {
    var sent = false
    for t in ringing where isUnanswered(t) && !t.leaves480 {
      answerIsSettled(t)
      t.intent = t.intent ?? .hangUp
      do {
        try t.leg.declineUnavailable()
        t.leaves480 = true
        sent = true
      } catch {
        // The edge's own timer ends the branch: better than a 603.
        log("call \(t.id) could not be refused", level: "ERROR")
      }
    }
    return sent
  }

  /// An incoming call without a 200, also one whose answer still waits. By
  /// liblinphone's own state, not what the app shows.
  private func isUnanswered(_ t: Tracked) -> Bool {
    t.incoming && Self.unansweredHere.contains(t.leg.state)
  }
  private static let unansweredHere: Set<LpCallState> = [
    .incomingReceived, .pushIncomingReceived, .incomingEarlyMedia, .earlyUpdatedByRemote, .earlyUpdating,
  ]

  /// Ends a call, whatever it is at. The one place with a `terminate`.
  private func leave(_ t: Tracked) throws {
    if isUnanswered(t) { try t.leg.declineBusy() } else { try t.leg.terminate() }
  }

  /// Tapping Hold, Resume, Transfer or Merge quickly one after the other works:
  /// each waits until liblinphone can take it (`EngineHoldPlan`). A call shows as
  /// on hold from the tap until its sound runs again, and in all that time the
  /// microphone is off.
  public func hold(_ callId: String) throws {
    let t = try tracked(callId)
    guard t.state == .connected || t.state == .heldByRemote || t.state == .heldByMe else {
      throw VpEngineError.invalidState("Call is not connected")
    }
    // The last tap counts: a merge would take both calls live.
    for step in steps where step.command == .merge && step.calls.contains(where: { $0 === t }) {
      steps.removeAll { $0 === step }
      step.cancelTimeout?()
      fail(step)
    }
    // Also while its far end hasn't come back for the merge yet.
    if t.leg.merged != .none {
      return try perform("Hold failed", on: t) { [weak self] in
        guard let self else { return }
        // Those that haven't come back for the merge yet.
        let held = self.calls.filter { $0.leg.merged != .none && $0.saidHeld }
        if t.leg.merged == .joined { try self.host?.leaveMerge(t.leg) }
        self.mergeChanged()
        held.forEach(self.stayedOnHold)
      }
    }
    // Not while a resume is on its way, a merge's own included.
    if t.leg.state == .paused || t.leg.state == .pausing, t.state == .heldByMe, t.hold.wanted != false { return }
    // First of all, whatever liblinphone is busy with.
    mute(t, true)
    t.hold.want(true)
    let held = t.saidHeld
    try change(t, "Hold failed")
    if held { stayedOnHold(t) }
  }

  /// Nothing changes for a call that was on its way back for a merge, but CallKit
  /// may show it live for that merge already.
  private func stayedOnHold(_ t: Tracked) {
    if t.state != .ended { reporting?.stayedOnHold(callId: t.id) }
  }

  public func resume(_ callId: String) throws {
    let t = try tracked(callId)
    guard t.state == .heldByMe else { throw VpEngineError.invalidState("Call is not on hold") }
    reporting?.resuming(callId: t.id)
    try takeOffHold(t)
  }

  /// Also for a tap from before that liblinphone has undone since. It counts once.
  private func takeOffHold(_ t: Tracked) throws {
    // The merge that waits brings it back. By itself it would put the other one on
    // hold first.
    if let merge = steps.first(where: { $0.command == .merge && $0.calls.contains { $0 === t } }) {
      merge.resumed = t
      return
    }
    if t.keptOnHold {
      if t.hold.isIdle, t.leg.merged == .none, t.leg.state != .paused { return try startSoundAgain(t) }
      t.keptOnHold = false
      if t.leg.merged == .joined, t.leg.state != .paused {
        // The last one of a merge that liblinphone hasn't ended yet. It has its sound.
        t.heldInMerge = false
        holdIsSettled(t)
        mute(t, false)
        return refresh(t)
      }
    }
    if t.leg.merged == .left {
      return try perform("Resume failed", on: t) { [weak self] in
        guard let self else { return }
        try self.host?.rejoinMerge(t.leg)
        // One that never came back for the merge: they are resumed together.
        for other in self.calls where other.leg.merged == .joined && other.leg.state == .paused {
          do { try other.leg.resume() } catch { self.failed(other, .resume) }
        }
        self.mergeChanged()
      }
    }
    // Merged, and its far end refused to come back: asked again. In a conference
    // liblinphone takes the sound from nobody for it (MediaSession::resume).
    if t.leg.merged == .joined {
      if t.leg.state != .paused { return }
      return try attempt("Resume failed") { try t.leg.resume() }
    }
    if t.hold.wanted == false { return }
    keepOthersHeld(t)
    // Back to this one before that answer is through (`accept`).
    for other in calls where other.answering {
      other.holdsWhenUp = true
      mute(other, true)
    }
    t.hold.want(false)
    try change(t, "Resume failed")
  }

  /// While the phone's dialler has the line CallKit isn't asked to take a call off hold.
  /// One that comes back by itself is held again. Its far end may say no, twice, and
  /// then hears silence and no music. We hear nothing of it either, so on hold is still
  /// what the app shows.
  public func keepOnHold(_ callId: String) throws {
    let t = try tracked(callId)
    guard Self.up.contains(t.state) || t.state == .heldByRemote else { throw VpEngineError.invalidState("Call isn't up") }
    log("call \(t.id) kept on hold")
    // All of a merge, by leaving it. No far end can refuse that.
    if t.leg.merged != .none, calls.contains(where: { $0 !== t && $0.state != .ended && $0.leg.merged != .none }) {
      return try hold(callId)
    }
    t.keptOnHold = true
    holdAgain(t)
  }

  /// liblinphone has it live, as its far end refused the hold.
  private func startSoundAgain(_ t: Tracked) throws {
    for other in calls where other !== t && (other.state == .connected || other.state == .heldByRemote) {
      try hold(other.id)
    }
    // Not before: it stays as it is when the other one can't be held.
    t.keptOnHold = false
    keepOthersHeld(t)
    soundIsBack(t)
  }

  // MARK: Hold, step by step

  /// The user has moved on to `t`, or to a new call: one whose resume isn't
  /// through yet would take the sound from it.
  private func keepOthersHeld(_ t: Tracked?) {
    for other in calls where other !== t && other.hold.wanted == false {
      mute(other, true)
      other.hold.want(true)
      refresh(other)
      settleSoon()
    }
  }

  private func mute(_ t: Tracked, _ on: Bool) {
    let on = on || t.keptOnHold
    if t.microphoneOff == on { return }
    t.microphoneOff = on
    t.leg.muteMicrophone(on)
  }

  /// Now if liblinphone can, and then its refusal is an error; otherwise as soon
  /// as it can.
  private func change(_ t: Tracked, _ failure: String) throws {
    startHoldTimeout(t)
    if callbackDepth > 0 {
      settleSoon()
    } else {
      try attempt(failure) { try settleHold(t) }
    }
    refresh(t)
  }

  private func startHoldTimeout(_ t: Tracked) {
    t.cancelHoldTimeout?()
    t.cancelHoldTimeout = scheduler.after(Self.answerWait) { [weak self, weak t] in
      if let self, let t { self.holdTimedOut(t) }
    }
  }

  /// On hold by the user's own word, and about to go live, or gone live, without
  /// it. The microphone first.
  private func holdAgain(_ t: Tracked) {
    mute(t, true)
    t.hold.want(true)
    startHoldTimeout(t)
    refresh(t)
    settleSoon()
  }

  /// A merge on hold is a conference we have left, and no call in it is on hold
  /// itself. When one ends, liblinphone takes the other out and holds it, but not
  /// while its far end has us on hold (MediaSession::pauseFromConference). It
  /// would then go live as soon as that one comes back.
  private func rememberMergeHolds() {
    // Not yet what it will be.
    if merging { return }
    for t in calls where !t.isHidden && t.state != .ended {
      switch t.leg.merged {
      case .left: t.heldInMerge = true
      // The last one, which is held as soon as liblinphone has it out.
      case .joined: t.heldInMerge = t.keptOnHold
      case .none:
        guard t.heldInMerge else { continue }
        t.heldInMerge = false
        if Mapping.callState(t.leg.state) != .ended {
          t.insists = true
          holdAgain(t)
        }
      }
    }
  }

  /// Once liblinphone's callback has returned.
  private func settleSoon() {
    if settling { return }
    settling = true
    _ = scheduler.after(0) { [weak self] in
      guard let self else { return }
      self.settling = false
      self.settleAll()
    }
  }

  private func settleAll() {
    rememberMergeHolds()
    for t in calls where t.state != .ended && !t.isHidden && !t.hold.isIdle {
      let command: EngineCommand = t.hold.wanted == false ? .resume : .hold
      do {
        try settleHold(t)
        refresh(t)
      } catch {
        refresh(t)
        failed(t, command)
      }
    }
    for t in calls where t.answering && soundIsFree(for: t) { accept(t) }
    while let i = steps.firstIndex(where: { $0.calls.allSatisfy(isReady) }) {
      let step = steps.remove(at: i)
      step.cancelTimeout?()
      do { try step.run() } catch { fail(step, EngineMergeRule.reason(error)) }
    }
  }

  private func settleHold(_ t: Tracked) throws {
    if t.leg.merged != .none { return holdIsSettled(t) }
    switch t.hold.next(in: t.leg.state) {
    case .wait: break
    case .nothing:
      holdIsSettled(t)
      if t.leg.state != .paused { mute(t, false) }
    case .pause:
      t.hold.ask(true)
      do {
        try t.leg.pause()
      } catch {
        log("call \(t.id) hold refused in \(t.leg.state)")
        holdIsSettled(t)
        mute(t, false)
        throw error
      }
    case .resume:
      // liblinphone holds the other call first, and can't while that one is busy.
      if calls.contains(where: { $0 !== t && $0.state != .ended && EngineHoldPlan.isBusy($0.leg.state) && $0.leg.state != .pausing }) {
        return
      }
      t.hold.ask(false)
      mute(t, false)
      do {
        try t.leg.resume()
      } catch {
        log("call \(t.id) resume refused in \(t.leg.state)")
        mute(t, true)
        holdIsSettled(t)
        throw error
      }
    case .refused(let hold, let stillWanted):
      if hold && stillWanted && t.insists {
        // The hold of a merge that has gone: that one was liblinphone's, and the
        // user's is asked for once.
        t.insists = false
        t.hold.want(true)
        return try settleHold(t)
      }
      holdIsSettled(t)
      log("call \(t.id): the far end refused the \(hold ? "hold" : "resume")")
      if hold { soundIsBack(t) } else { mute(t, true) }
      refresh(t)
      if stillWanted, !t.keptOnHold { failed(t, hold ? .hold : .resume) }
    }
  }

  private func holdIsSettled(_ t: Tracked) {
    t.cancelHoldTimeout?()
    t.cancelHoldTimeout = nil
    t.insists = false
    t.hold = EngineHoldPlan()
  }

  /// liblinphone stops the sound when it asks for a hold, and after a refusal it
  /// says the call is running with the sound still stopped (MediaSessionPrivate::
  /// pause, CallSessionPrivate::failure).
  private func soundIsBack(_ t: Tracked) {
    refresh(t)
    // That may have been CallKit's side saying so.
    if t.keptOnHold { return }
    mute(t, false)
    do {
      try t.leg.restoreSound()
    } catch {
      log("call \(t.id) may have no sound: liblinphone won't start it again", level: "ERROR")
    }
  }

  private func holdTimedOut(_ t: Tracked) {
    guard t.state != .ended, !t.hold.isIdle else { return }
    t.cancelHoldTimeout = nil
    // The far end may not know, but it hears nothing: on hold is still true.
    guard t.hold.wanted == false else {
      return log("call \(t.id): no answer to the hold in \(Int(Self.answerWait)) s, nothing is sent meanwhile", level: "ERROR")
    }
    // An answer that comes after all starts the sound: with the microphone off,
    // and then the call is put on hold again.
    mute(t, true)
    t.hold.want(true)
    log("call \(t.id): no answer to the resume in \(Int(Self.answerWait)) s, it stays on hold", level: "ERROR")
    failed(t, .resume)
    refresh(t)
    settleSoon()
  }

  private func failed(_ t: Tracked, _ command: EngineCommand, _ reason: String? = nil) {
    if t.keptOnHold, command == .hold { return }
    // The merge that waits asks once more, and says so if that fails too.
    if command == .resume, steps.contains(where: { $0.command == .merge && $0.calls.contains { $0 === t } }) {
      return log("call \(t.id): \(command) failed, and a merge waits")
    }
    log("call \(t.id): \(command) failed", level: "ERROR")
    host?.commandFailed(callId: t.id, command, reason: reason)
  }

  /// The state as liblinphone has it now, for the app and CallKit.
  private func refresh(_ t: Tracked) {
    guard !t.isHidden, t.state != .ended, let now = Mapping.callState(t.leg.state), now != .ended else { return }
    let shown = t.transferring ? .transferring : self.shown(now, t)
    if shown == t.state { return report(t, snapshot(t)) }
    t.state = shown
    publish(t)
  }

  /// A transfer or merge that waits for its calls to settle.
  private final class Step {
    let calls: [Tracked]
    let command: EngineCommand
    let run: @MainActor () throws -> Void
    let undo: @MainActor () -> Void
    var cancelTimeout: (() -> Void)?
    /// Resume was tapped, and left to this merge.
    var resumed: Tracked?
    init(
      _ calls: [Tracked], _ command: EngineCommand, run: @escaping @MainActor () throws -> Void,
      undo: @escaping @MainActor () -> Void
    ) {
      self.calls = calls
      self.command = command
      self.run = run
      self.undo = undo
    }
  }

  private func isReady(_ t: Tracked) -> Bool { t.hold.isIdle && !EngineHoldPlan.isBusy(t.leg.state) }

  /// Now, with a refusal thrown, or once every call in it has settled. liblinphone
  /// keeps a transfer it refuses, and sends it later without asking, so it isn't
  /// asked while it would refuse.
  private func whenReady(
    _ calls: [Tracked], _ command: EngineCommand, _ failure: String, run: @escaping @MainActor () throws -> Void,
    undo: @escaping @MainActor () -> Void = {}
  ) throws {
    if callbackDepth == 0, calls.allSatisfy(isReady) {
      do {
        return try attempt(failure, run)
      } catch {
        log("call \(calls[0].id) \(command) refused in \(calls.map { "\($0.leg.state)" }.joined(separator: " and "))")
        throw error
      }
    }
    // A second tap. For a merge also from the other call's screen.
    let isSame = { (step: Step) in
      step.command == command
        && (step.calls.elementsEqual(calls, by: ===) || command == .merge && step.calls.reversed().elementsEqual(calls, by: ===))
    }
    if steps.contains(where: isSame) { return }
    log("call \(calls[0].id) \(command) waits: \(calls.map { "\($0.leg.state)" }.joined(separator: " and "))")
    let step = Step(calls, command, run: run, undo: undo)
    steps.append(step)
    step.cancelTimeout = scheduler.after(Self.answerWait) { [weak self, weak step] in
      guard let self, let step, let i = self.steps.firstIndex(where: { $0 === step }) else { return }
      self.steps.remove(at: i)
      self.fail(step)
    }
    settleSoon()
  }

  private func fail(_ step: Step, _ reason: String? = nil) {
    step.undo()
    failed(step.calls[0], step.command, reason)
  }

  /// `t` has ended, so nothing can wait for it any more. Hung up here, there is
  /// nothing to tell the user.
  private func ended(_ t: Tracked) {
    t.tones?.stop()
    holdIsSettled(t)
    answerIsSettled(t)
    let gone = steps.filter { $0.calls.contains { $0 === t } }
    steps.removeAll { step in gone.contains { $0 === step } }
    for step in gone {
      step.cancelTimeout?()
      if t.intent == .hangUp { step.undo() } else { fail(step) }
      if let back = step.resumed, back !== t, back.state == .heldByMe { try? takeOffHold(back) }
    }
  }

  /// Merged calls are held and resumed together, and liblinphone reports no
  /// state for it. It also leaves a merge by itself when another call takes the
  /// sound.
  private func mergeChanged() {
    rememberMergeHolds()
    for t in calls where !t.isHidden && (Self.up.contains(t.state) || t.state == .heldByRemote) {
      guard t.leg.merged != .none, let now = Mapping.callState(t.leg.state), now != .ended else { continue }
      let shown = self.shown(now, t)
      if shown == t.state { continue }
      t.state = shown
      publish(t)
    }
    // Two live calls are live before a merge and after it, so no state says it. For
    // the app only: nothing changes for CallKit.
    for t in calls where !t.isHidden && t.state != .ended && !t.awaitingMedia {
      let call = snapshot(t)
      if call.merged == t.saidMerged { continue }
      t.saidMerged = call.merged
      host?.emit(call)
    }
  }

  /// On hold until the sound runs again. An offer on its way, ours or theirs,
  /// changes nothing by itself: a far end that holds a call we have on hold must
  /// not show it as connected for a moment.
  private func shown(_ state: VpCallState, _ t: Tracked) -> VpCallState {
    guard state == .connected || state == .heldByRemote else { return state }
    let merged = t.leg.merged
    if t.keptOnHold || merged == .left || (merged == .none && t.hold.wanted == true) { return .heldByMe }
    switch t.leg.state {
    case .resuming: return .heldByMe
    case .updating, .updatedByRemote: return Self.up.contains(t.state) || t.state == .heldByRemote ? t.state : state
    default: return state
    }
  }

  /// Hold and resume as CallKit asks for them: it may repeat itself, and it asks
  /// to resume calls that are not on hold.
  ///
  /// iOS holds a call of ours for a mobile call the user answers, also while ours
  /// still rings out or its answer waits. liblinphone can't hold it then, so it is
  /// remembered: the microphone is off, and the call goes on hold as soon as it is
  /// up.
  public func setHeld(_ callId: String, _ held: Bool) throws {
    let t = try tracked(callId)
    if t.state == .dialling || t.state == .ringing || t.answering {
      t.holdsWhenUp = held
      mute(t, held)
      return
    }
    if held { return try hold(callId) }
    // Not said to be done: if the transfer fails, the call is still on hold.
    if t.state == .transferring { throw VpEngineError.invalidState("Call is being transferred") }
    if t.state == .heldByMe { try resume(callId) }
  }

  public func setMuted(_ muted: Bool) throws {
    try running().isMuted = muted
    host?.mutedChanged(muted)
    sync()
  }

  public func sendDtmf(_ callId: String, _ digits: String) throws {
    let t = try tracked(callId)
    guard t.state == .connected else { throw VpEngineError.invalidState("Call is not connected") }
    guard Rules.isValidDtmf(digits) else { throw VpEngineError.invalidState("Not DTMF digits") }
    tones(of: t).add(digits.uppercased())
  }

  private func tones(of t: Tracked) -> EngineTones {
    if let tones = t.tones { return tones }
    let tones = EngineTones(
      scheduler: scheduler,
      line: { [weak t] in
        guard let t, t.state == .connected else { return .closed }
        return t.leg.state == .streamsRunning ? .open : .notYet
      },
      send: { [weak t] in try t?.leg.sendDtmf($0) },
      sent: { [weak t] in t?.leg.packetsSent },
      out: { [weak self, weak t] in
        self?.log("call \(t?.id ?? "-"): \($0) keypad tone\($0 == 1 ? "" : "s") sent")
      },
      unconfirmed: { [weak self, weak t] in
        self?.log("call \(t?.id ?? "-"): a keypad tone was not confirmed as sent")
      },
      dropped: { [weak self, weak t] in self?.log("call \(t?.id ?? "-"): \($0) keypad tones not sent") })
    t.tones = tones
    return tones
  }

  public func transferBlind(_ callId: String, to number: String) throws {
    // First here too: a REFER would make the platform set the call up.
    try refuseEmergency(number)
    let t = try tracked(callId)
    guard t.state != .ended, t.state != .incoming else {
      throw VpEngineError.invalidState("Call is not connected")
    }
    let uri = try target(number)
    try whenReady([t], .transfer, "Transfer failed") { [weak self] in
      t.intent = .hangUp
      t.referred = true
      do {
        try t.leg.transfer(to: uri)
      } catch {
        t.intent = nil
        t.referred = false
        throw error
      }
      self?.log("call \(t.id) blind transfer")
    }
  }

  /// Joins `callId`'s party and `consultCallId`'s.
  public func transferAttended(_ callId: String, consultCallId: String) throws {
    let held = try tracked(callId)
    let consult = try tracked(consultCallId)
    guard held !== consult else { throw VpEngineError.invalidState("Same call") }
    // The REFER names the second call's party. A call that came in never went
    // through the test build's list.
    try refuseOutsideTest(consult.dialled ?? consult.leg.remoteUser ?? "")
    guard held.state != .ended, Self.up.contains(consult.state) else {
      throw VpEngineError.invalidState("Both calls must be up")
    }
    held.transferring = true
    do {
      try whenReady(
        [held, consult], .transfer, "Transfer failed",
        run: { [weak self] in
          held.intent = .hangUp
          held.referred = true
          do {
            try held.leg.transfer(to: consult.leg)
          } catch {
            held.intent = nil
            held.referred = false
            throw error
          }
          self?.log("call \(held.id) attended transfer via \(consult.id)")
        },
        undo: { [weak self] in
          held.transferring = false
          if self?.giveWay(held) == false { self?.refresh(held) }
        })
    } catch {
      held.transferring = false
      throw error
    }
    held.state = .transferring
    publish(held)
  }

  /// The transfer or merge came to nothing. With another call live as well, its hold
  /// refused meanwhile, both would hear us: `t` goes on hold. Done before CallKit hears
  /// that `t` is live, or it would put the other one on hold.
  private func giveWay(_ t: Tracked) -> Bool {
    let isLive = { [self] (t: Tracked) -> Bool in
      guard !t.isHidden, !t.transferring, t.leg.merged == .none, let now = Mapping.callState(t.leg.state) else { return false }
      return shown(now, t) == .connected
    }
    guard isLive(t), calls.contains(where: { $0 !== t && isLive($0) }) else { return false }
    holdAgain(t)
    return true
  }

  /// Local 3-way.
  public func merge(_ callIdA: String, _ callIdB: String) throws {
    let host = try running()
    let a = try tracked(callIdA)
    let b = try tracked(callIdB)
    guard a !== b else { throw VpEngineError.invalidState("Same call") }
    guard Self.up.contains(a.state), Self.up.contains(b.state) else {
      throw VpEngineError.invalidState("Both calls must be up")
    }
    // The app keeps its Merge button after a merge. liblinphone refuses to add a
    // call again, and CallKit would be told that they are two calls.
    let together = { a.leg.merged != .none && b.leg.merged != .none }
    if together() { return try bringBack([a, b]) }
    // Before anything is touched: both calls stay as they are.
    _ = try mergeOrder(a, b, isNow: false)
    let notMerged = { [weak self] in
      // Posted: it may be a Hold on the other one that stops the merge.
      _ = self?.scheduler.after(0) {
        guard let self else { return }
        // And what CallKit wasn't told while the merge waited.
        if !self.giveWay(a) { self.calls.forEach(self.refresh) }
      }
      guard let reporting = self?.reporting else { return }
      reporting.mergeFailed(callIdA: a.id, callIdB: b.id)
      // CallKit may have been told that this one comes back with the merge.
      for t in [a, b] where t.saidHeld && t.state != .ended { reporting.held(callId: t.id, held: true) }
    }
    try whenReady([a, b], .merge, "Merge failed", run: { [weak self, weak host] in
      guard let self, let host else { return }
      guard Self.up.contains(a.state), Self.up.contains(b.state) else {
        throw VpEngineError.invalidState("Both calls must be up")
      }
      // Merged while this one waited.
      if together() { return try self.bringBack([a, b]) }
      let order = try self.mergeOrder(a, b, isNow: true)
      // Before liblinphone resumes the held one: CallKit answers a plain resume by
      // holding the other call.
      host.merging(callIdA: a.id, callIdB: b.id)
      // liblinphone resumes them itself now.
      for t in [a, b] { self.mute(t, false) }
      self.merging = true
      let sound = host.sound
      do {
        try host.merge(order.first.leg, order.second.leg)
        self.merging = false
      } catch {
        self.merging = false
        for t in [a, b] where t.state == .heldByMe { self.mute(t, true) }
        notMerged()
        throw error
      }
      self.log("merge \(a.id) \(b.id)")
      // liblinphone opens the sound card anew for a conference. It takes the live
      // call's route along only when that one goes in first (ServerConference::
      // addParticipant), and iOS drops the speaker when the session is set up again.
      if EngineSound.putsSpeakerBack(before: sound, after: host.sound) { host.speakerAgain() }
      // The person's own word on one that was kept on hold.
      for t in [a, b] where t.keptOnHold {
        t.keptOnHold = false
        self.mute(t, false)
      }
      self.mergeChanged()
      for t in [a, b] { self.refresh(t) }
    }, undo: notMerged)
  }

  /// The order the two go in, or a refusal: liblinphone would end one of the calls.
  private func mergeOrder(_ a: Tracked, _ b: Tracked, isNow: Bool) throws -> (first: Tracked, second: Tracked) {
    let leg = { (t: Tracked) in
      EngineMergeRule.Leg(id: t.id, party: t.leg.party, inConference: t.leg.merged != .none, ended: t.state == .ended)
    }
    let plan = EngineMergeRule.plan(leg(a), leg(b), all: calls.map(leg))
    // Once for each merge: at the tap only when it's refused there.
    if isNow || plan.refusal != nil { log("merge \(a.id) \(b.id) check: \(plan.log)") }
    if let why = plan.refusal {
      log("merge \(a.id) \(b.id) refused: \(why)")
      throw VpEngineError.invalidState(why)
    }
    return plan.reversed ? (first: b, second: a) : (first: a, second: b)
  }

  /// Merged already. One that is on hold, or whose far end refused to come back for
  /// the merge, is asked again: Merge means both.
  private func bringBack(_ merged: [Tracked]) throws {
    for t in merged where t.state == .heldByMe { try resume(t.id) }
  }

  // MARK: liblinphone's callbacks

  public func legChanged(_ leg: any EngineCallLeg, _ state: LpCallState) {
    callbackDepth += 1
    defer { callbackDepth -= 1 }
    if let t = quiet.first(where: { $0.leg === leg }) { return quietChanged(t, state) }
    let t = track(leg)
    log("call \(t.id) \(state)")
    if state == .pausing { t.pausingAt = clock() }
    if state == .released {
      calls.removeAll { $0 === t }
      return
    }
    if t.state == .ended { return }
    if t.unasked { return unaskedChanged(t, state) }
    if t.refused || t.isCopy { return refusedChanged(t, state) }
    if !t.incoming {
      if state == .end { markRefusedRedirect(t) }
      watchForRedirect(t, state)
    }
    if t.incoming, state == .incomingReceived || state == .incomingEarlyMedia {
      if !t.announced, let id = t.leg.sipCallId, quiet.contains(where: { $0.leg.sipCallId == id }) {
        // Another INVITE of one that rings out: no answer to that either.
        return hide(t)
      }
      if !t.announced, isSecondInvite(t) { return endCopy(t, state) }
      if refusesNewCalls && !t.announced { return refuse(t, state) }
      arrived(t)
    }
    if !t.incoming, t.callerApplied == nil, Self.appliedStates.contains(state) { readApplied(t) }
    // APP13: every checked state is judged, also after the engine has asked for
    // the call to end.
    if let checked = MediaSecurity.CheckedState(state) {
      logMedia(t, state, checked)
      if t.enforcer.entered(checked) { return }
    }
    rememberMergeHolds()
    adoptHold(t, state)
    guard var mapped = Mapping.callState(state) else { return }
    if mapped == .connected && t.connectedAt == nil { t.connectedAt = clock() }
    if t.holdsWhenUp, mapped == .connected || mapped == .heldByRemote {
      t.holdsWhenUp = false
      holdAgain(t)
    }
    mapped = shown(mapped, t)
    if t.transferring && mapped != .ended { mapped = .transferring }
    t.state = mapped
    waitForMedia(t, state)
    if mapped == .ended {
      let e = leg.ending
      let reason = Mapping.endReason(
        .init(
          incoming: t.incoming, wasConnected: t.connectedAt != nil, localIntent: t.intent, finalState: state,
          logStatus: e.logStatus, reason: e.reason, proto: e.proto, protocolCode: e.protocolCode))
      t.endReason = reason
      log("call \(t.id) ended \(reason) (\(Self.why(t.intent, e)))")
      if t.incoming, t.intent != nil || t.connectedAt != nil { remember(t.leg.sipCallId) }
      ended(t)
    }
    publish(t)
    // The next call starts with the microphone on, as CallKit's screen shows it.
    if mapped == .ended { unmuteWhenIdle() }
    mergeChanged()
    if !steps.isEmpty || calls.contains(where: { !$0.hold.isIdle || $0.answering || $0.heldInMerge }) { settleSoon() }
  }

  /// liblinphone holds a call itself when another takes the sound. From here on
  /// that is a hold like the user's own: refused, the sound has to be started
  /// again. And a merged call that doesn't come back for the merge is said.
  private func adoptHold(_ t: Tracked, _ state: LpCallState) {
    if state == .resuming {
      t.comingBack = t.leg.merged != .none
    } else if t.comingBack, state == .paused || state == .streamsRunning || state == .pausedByRemote {
      t.comingBack = false
      // A resume that the user has asked for since is tried next.
      if state == .paused, t.hold.wanted != false {
        failed(t, .resume)
        stayedOnHold(t)
      }
    }
    if t.leg.merged != .none { return }
    guard state == .pausing, !t.hold.isAsked else { return }
    t.hold.ask(true)
    if t.hold.wanted == nil {
      mute(t, true)
      t.hold.want(true)
    }
    startHoldTimeout(t)
  }

  /// For support, in the call log: who ended it, and how.
  static func why(_ intent: Mapping.LocalIntent?, _ e: EngineCallEnding) -> String {
    switch intent {
    case .hangUp, .decline, .toVoicemail: return "asked for on this phone"
    case .insecureMedia: return "its media was not SRTP"
    case .redirected: return "the far end sent it to another address, which the app never follows"
    case nil: break
    }
    if e.protocolCode == 0 && e.reason == .none { return "by the far end, with no reason given" }
    let code = e.protocolCode == 0 ? "no code" : "\(e.proto ?? "SIP") \(e.protocolCode)"
    return e.reason == .none ? code : "\(code), \(e.reason)"
  }

  /// As on Android, and with the suite: its name says nothing about the keys.
  /// liblinphone learns the suite a moment after the state, and with early media
  /// the encryption too.
  private func logMedia(_ t: Tracked, _ state: LpCallState, _ checked: MediaSecurity.CheckedState) {
    let line = { (t: Tracked) in
      "media encryption \(t.leg.encryption.rawValue.uppercased())" + (t.leg.srtpSuite.map { ", \($0)" } ?? "")
    }
    if !checked.isJudgedAfterStreamsStart { log("call \(t.id) \(state) \(line(t))") }
    if t.suiteLogged || t.logsMediaSoon { return }
    if !checked.isJudgedAfterStreamsStart, t.leg.srtpSuite != nil {
      t.suiteLogged = true
      return
    }
    t.logsMediaSoon = true
    _ = scheduler.after(Self.mediaWait) { [weak self, weak t] in
      guard let self, let t else { return }
      t.logsMediaSoon = false
      guard t.state != .ended, t.checkedState != nil else { return }
      t.suiteLogged = t.leg.srtpSuite != nil
      self.log("call \(t.id) \(line(t))")
    }
  }

  // MARK: One call, one INVITE

  /// The edge holds a call for a phone it woke, and forks it again for each
  /// REGISTER in that time. liblinphone 5.5.49 answers no 482: it makes a new call
  /// of an INVITE that differs only in its Via branch, and leaves it to the app
  /// (call_get_or_create in callbacks.c).
  private func isSecondInvite(_ t: Tracked) -> Bool {
    guard let id = t.leg.sipCallId, !id.isEmpty else { return false }
    let now = clock()
    settled.removeAll { now.timeIntervalSince($0.at) > Self.settledFor }
    return settled.contains { $0.id == id }
      || calls.contains { $0 !== t && $0.incoming && !$0.isCopy && $0.state != .ended && $0.leg.sipCallId == id }
  }

  /// 486 on its own branch. Not 482, which a lower code would make the edge's
  /// answer to the caller when the user declines the first.
  private func endCopy(_ t: Tracked, _ state: LpCallState) {
    t.isCopy = true
    t.intent = .decline
    if let mapped = Mapping.callState(state) { t.state = mapped }
    log("call \(t.id) is a second INVITE of a call that is here: ending it, the first goes on")
    declineSoon(t)
  }

  private func remember(_ sipCallId: String?) {
    guard let sipCallId, !sipCallId.isEmpty else { return }
    settled.append((sipCallId, clock()))
  }

  // MARK: No new calls

  /// 486, and nobody here hears of it, but for a push: iOS makes the app show a
  /// call for each one, and then that call ends.
  private func refuse(_ t: Tracked, _ state: LpCallState) {
    t.refused = true
    t.intent = .decline
    if let mapped = Mapping.callState(state) { t.state = mapped }
    log("call \(t.id) refused: the app must be updated")
    host?.callArrived()
    let invite = (callId: t.id, caller: caller(of: t), at: clock())
    let pushId = t.leg.remoteHeader("X-VP-Push-Id")
    if pushId != nil || unmatchedPush.map({ clock().timeIntervalSince($0) < Self.pushMatch }) == true {
      endPushed(invite.callId, invite.caller, pushId: pushId)
    } else {
      forgetOldRefusals()
      refusedInvites.append(invite)
    }
    declineSoon(t)
  }

  /// CallKit's side joins the INVITE to the push's call, and ends that.
  private func endPushed(_ callId: String, _ caller: VpCallerDisplay, pushId: String?) {
    unmatchedPush = nil
    reporting?.incomingInvite(callId: callId, caller: caller, pushId: pushId)
    reporting?.ended(callId: callId, reason: .declined)
  }

  private func forgetOldRefusals() {
    refusedInvites.removeAll { clock().timeIntervalSince($0.at) >= Self.pushMatch }
  }

  /// CallKit has been told of a VoIP push, and shows a call for it.
  public func pushArrived() {
    guard refusesNewCalls else { return }
    forgetOldRefusals()
    // Two callers at once: each push ends one, the first that came.
    guard !refusedInvites.isEmpty else {
      unmatchedPush = clock()
      return
    }
    let invite = refusedInvites.removeFirst()
    // Not from inside CallKit's side, which is in the middle of it.
    _ = scheduler.after(0) { [weak self] in self?.endPushed(invite.callId, invite.caller, pushId: nil) }
  }

  /// Not from inside liblinphone's callback.
  private func declineSoon(_ t: Tracked, after seconds: TimeInterval = 0) {
    _ = scheduler.after(seconds) { [weak self, weak t] in
      guard let self, let t, t.state != .ended, self.calls.contains(where: { $0 === t }) else { return }
      // Its answer went out after all.
      if t.intent == .hangUp, !self.isUnanswered(t) {
        try? self.leave(t)
        return
      }
      if (try? t.leg.declineBusy()) == nil { self.declineSoon(t, after: 1) }
    }
  }

  private func refusedChanged(_ t: Tracked, _ state: LpCallState) {
    if let mapped = Mapping.callState(state) { t.state = mapped }
    host?.callsChanged()
    if t.state == .ended { unmuteWhenIdle() }
  }

  /// In liblinphone's Connected the streams haven't started, so a good call reads
  /// as not encrypted. The app hears of it with the state that comes next, almost
  /// always at once; CallKit hears now. Only the news waits: the SRTP check and
  /// the end of a call don't.
  private func waitForMedia(_ t: Tracked, _ state: LpCallState) {
    t.awaitingMedia = state == .connected && t.leg.encryption != .srtp
    if !t.awaitingMedia { return }
    _ = scheduler.after(Self.mediaWait) { [weak self, weak t] in
      guard let self, let t, t.awaitingMedia else { return }
      t.awaitingMedia = false
      self.publish(t)
    }
  }

  private func unmuteWhenIdle() {
    // CallKit's side may have one more: answered on iOS's screen before its INVITE.
    if !hasLiveCall, reporting?.hasCalls != true, host?.isMuted == true { try? setMuted(false) }
  }

  /// liblinphone placed a call by itself. The app and CallKit never hear of it.
  private func unaskedChanged(_ t: Tracked, _ state: LpCallState) {
    if state == .outgoingInit { t.leg.disarm() }
    if let mapped = Mapping.callState(state) { t.state = mapped }
    host?.callsChanged()
    if t.state != .ended { endSoon(t) }
  }

  /// Each way liblinphone 5.5.49 has of following a redirect:
  /// - at SIP level (SalOp::processRedirect), with no state change. That one is
  ///   refused in advance, and looked for in case it wasn't.
  /// - through a new `outgoingInit` with another address (CallSessionPrivate::
  ///   failure). The same with the same address is its repair of a call after a
  ///   lost network, and is left alone.
  private func watchForRedirect(_ t: Tracked, _ state: LpCallState) {
    let uri = t.leg.remoteUri
    switch state {
    case .outgoingInit, .outgoingProgress:
      if let before = t.remoteUri, before != uri {
        if state == .outgoingInit { t.leg.disarm() }
        redirected(t)
      } else if state == .outgoingProgress {
        t.leg.refuseRedirects(true)
        t.refusingRedirects = true
      }
    case .outgoingRinging, .outgoingEarlyMedia:
      if t.leg.followedRedirect { redirected(t) }
    case .idle, .referred, .earlyUpdating, .earlyUpdatedByRemote, .unknown: break
    default:
      t.leg.refuseRedirects(false)
      t.refusingRedirects = false
    }
    t.remoteUri = uri
  }

  /// A redirect that was refused in advance: liblinphone ends the call by itself,
  /// in End, with a made-up 200 (process_redirect in callbacks.c). Every other
  /// call that isn't answered ends in Error, or in End with a 603, or is ended by
  /// us.
  private func markRefusedRedirect(_ t: Tracked) {
    let e = t.leg.ending
    guard t.refusingRedirects, t.intent == nil, t.connectedAt == nil, e.reason != .declined,
      e.protocolCode < 400
    else { return }
    t.redirected = true
    t.intent = .redirected
  }

  /// Between state changes, as the SIP-level redirect makes none.
  public func checkForRedirects() {
    for t in calls where !t.incoming && !t.unasked && (t.state == .dialling || t.state == .ringing) {
      if t.leg.followedRedirect { redirected(t) }
    }
  }

  private func redirected(_ t: Tracked) {
    if t.redirected { return }
    t.redirected = true
    log("call \(t.id) was redirected by the far end: ending it", level: "ERROR")
    t.intent = .redirected
    endSoon(t)
  }

  /// Not from inside liblinphone's callback: it goes on to send the INVITE, and
  /// aborts the app when the call has ended meanwhile. A refusal is tried again.
  private func endSoon(_ t: Tracked, after seconds: TimeInterval = 0) {
    if t.ending { return }
    t.ending = true
    _ = scheduler.after(seconds) { [weak self, weak t] in
      guard let self, let t, t.state != .ended, self.calls.contains(where: { $0 === t }) else { return }
      if (try? self.leave(t)) != nil { return }
      t.ending = false
      self.endSoon(t, after: 1)
    }
  }

  /// How the call a REFER asked for is getting on.
  public func transferChanged(_ leg: any EngineCallLeg, _ state: LpCallState) {
    guard let t = calls.first(where: { $0.leg === leg }) else { return }
    log("call \(t.id) transfer \(state)")
    guard state == .error, t.state != .ended else { return }
    // The call goes on. Its end is ours only if the user hangs up from here on.
    if t.referred {
      t.referred = false
      t.intent = nil
    }
    if t.transferring {
      t.transferring = false
      if let now = Mapping.callState(leg.state) { t.state = shown(now, t) }
      if !giveWay(t) { publish(t) }
    }
    // The REFER went out and the far end refused it, so the tap has long been
    // answered. Blind or attended, the user must hear of it.
    failed(t, .transfer)
  }

  /// The Core has stopped and says nothing more: every call has ended (sign-out,
  /// a revoked device). `restarting`: a new Core comes at once, and a waiting
  /// call waits for that.
  public func engineStopped(restarting: Bool = false) {
    // CallKit's side ends what it has been asked for, whichever it is.
    if !restarting { endWaiting(.local) } else if waiting?.askedCallKit != nil { endWaiting(.networkLost, .notRegistered) }
    for t in calls where t.state != .ended {
      t.tones?.stop()
      t.state = .ended
      t.awaitingMedia = false
      t.endReason = t.endReason ?? .local
      holdIsSettled(t)
      answerIsSettled(t)
      publish(t)
    }
    steps.forEach { $0.cancelTimeout?() }
    steps.removeAll()
    calls.removeAll()
    quiet.removeAll()
  }

  // MARK: -

  private static let up: Set<VpCallState> = [.connected, .heldByMe]
  /// A call of ours that the far end hasn't answered.
  private static let unanswered: Set<LpCallState> = [
    .outgoingInit, .outgoingProgress, .outgoingRinging, .outgoingEarlyMedia,
  ]

  /// Outgoing states whose reply may carry X-VP-Caller-Applied (180, 183, 200).
  private static let appliedStates: Set<LpCallState> = [
    .outgoingRinging, .outgoingEarlyMedia, .connected, .streamsRunning,
  ]

  private final class Tracked: VpSecuredCall {
    let id: String
    let leg: any EngineCallLeg
    let incoming: Bool
    let startedAt: Date
    unowned let owner: EngineCalls
    var state: VpCallState
    var connectedAt: Date?
    var intent: Mapping.LocalIntent?
    var transferring = false
    var endReason: VpEndReason?
    var called: String?
    var alsoRinging: String?
    var repeatCount: String?
    var lastAnswered: String?
    var callerApplied: String?

    /// liblinphone placed it, not we.
    var unasked = false
    /// It came in while new calls are refused.
    var refused = false
    /// Another INVITE of a call that is here.
    var isCopy = false
    /// Neither the app nor CallKit hears of it.
    var isHidden: Bool { unasked || refused || isCopy }
    var hold = EngineHoldPlan()
    var cancelHoldTimeout: (() -> Void)?
    /// In a merge that is on hold.
    var heldInMerge = false
    /// Held in a merge that has gone, and not on hold by itself yet.
    var insists = false
    /// In a merge, and its far end hasn't answered the resume.
    var comingBack = false
    /// Held by iOS before it was up.
    var holdsWhenUp = false
    /// On hold here whatever liblinphone has, until it is resumed: see `keepOnHold`.
    var keptOnHold = false
    /// Answered by the user, and not by liblinphone yet.
    var answering = false
    var cancelAnswerTimeout: (() -> Void)?
    /// When liblinphone last began to hold it.
    var pausingAt: Date?
    /// A REFER is out, and `intent` is only for the end it brings.
    var referred = false
    /// By us, for a hold: not the user's Mute.
    var microphoneOff = false
    var suiteLogged = false
    var logsMediaSoon = false
    /// What `place` dialled.
    var dialled: String?
    var remoteUri: String?
    var redirected = false
    var refusingRedirects = false
    var ending = false
    /// It got 480, as the engine stops.
    var leaves480 = false
    /// Connected, and the app hasn't heard.
    var awaitingMedia = false
    /// Once a key has been pressed.
    var tones: EngineTones?

    /// The line it came in on, for a user with more than one.
    var line: String?

    /// What CallKit has been told; `caller` before the line is added.
    var announced = false
    var caller: VpCallerDisplay?
    var saidConnecting = false
    var saidConnected = false
    var saidHeld = false
    var saidMerged = false

    lazy var enforcer = MediaSecurity.Enforcer(call: self, scheduler: owner.scheduler)

    init(id: String, leg: any EngineCallLeg, startedAt: Date, owner: EngineCalls) {
      self.id = id
      self.leg = leg
      self.incoming = leg.isIncoming
      self.startedAt = startedAt
      self.owner = owner
      state = leg.isIncoming ? .incoming : .dialling
    }

    // VpSecuredCall

    var checkedState: MediaSecurity.CheckedState? { MediaSecurity.CheckedState(leg.state) }
    var encryption: MediaSecurity.Encryption { leg.encryption }
    var hasEnded: Bool {
      state == .ended || !owner.calls.contains { $0 === self } || Mapping.callState(leg.state) == .ended
    }
    func markInsecure() {
      owner.log("call \(id) ending: \(leg.state) media encryption \(leg.encryption), not SRTP (APP13)", level: "ERROR")
      intent = .insecureMedia
    }
    func markAllInsecure() {
      for t in owner.calls where t.state != .ended { t.intent = .insecureMedia }
    }
    func terminate() -> Bool { (try? owner.leave(self)) != nil }
    func terminateAll() -> Bool {
      guard let host = owner.host else { return false }
      owner.refuseRinging()
      return (try? host.terminateAll()) != nil
    }
    func insecureEnding(_ ending: MediaSecurity.Ending) {
      if ending == .terminated { return }
      owner.log("call \(id) not SRTP, terminate refused: \(ending) (APP13)", level: "ERROR")
    }
  }

  private func track(_ leg: any EngineCallLeg) -> Tracked {
    if let t = calls.first(where: { $0.leg === leg }) { return t }
    let w = leg.isIncoming ? nil : inviting
    if w != nil { inviting = nil }
    let t = Tracked(id: w?.id ?? newId(), leg: leg, startedAt: w?.startedAt ?? clock(), owner: self)
    if !leg.isIncoming && !placing {
      t.unasked = true
      log("an outgoing call we didn't place: ending it", level: "ERROR")
    }
    calls.append(t)
    return t
  }

  private func arrived(_ t: Tracked) {
    if t.announced { return }
    t.announced = true
    t.called = t.leg.remoteHeader(EngineLineCalled.header)
    t.alsoRinging = t.leg.remoteHeader("X-VP-Also-Ringing")
    t.repeatCount = t.leg.remoteHeader("X-VP-Repeat")
    t.lastAnswered = t.leg.remoteHeader("X-VP-Last-Answered")
    host?.callArrived()
    if let line = EngineLineCalled(t.called), host?.hasOtherLines(than: line) == true { t.line = line.label }
    let caller = caller(of: t)
    t.caller = caller
    reporting?.incomingInvite(
      callId: t.id, caller: withLine(caller, t), pushId: t.leg.remoteHeader("X-VP-Push-Id"))
  }

  /// CallKit's screen only. The app gets the header, and has room for the line.
  private func withLine(_ caller: VpCallerDisplay, _ t: Tracked) -> VpCallerDisplay {
    guard let line = t.line, !EmergencyNumbers.isEmergency(caller.number) else { return caller }
    let text = EngineCallerLine.text(
      name: caller.name, number: caller.number, line: line, contact: { [weak host] in host?.contactName(for: $0) })
    return VpCallerDisplay(number: caller.number, name: text, line: line)
  }

  /// The caller ID the platform presented, from the first reply that says
  /// (follow-up 51). Raw; Dart takes only `withheld` or an E.164 number.
  private func readApplied(_ t: Tracked) {
    guard let value = t.leg.remoteHeader("X-VP-Caller-Applied"),
      !value.trimmingCharacters(in: .whitespaces).isEmpty
    else { return }
    t.callerApplied = String(value.prefix(32))
  }

  /// After a redirect, still the number the user called.
  private func number(of t: Tracked) -> String {
    if t.redirected, let dialled = t.dialled { return dialled }
    return Self.text(t.leg.remoteUser) ?? "anonymous"
  }
  private func name(of t: Tracked) -> String? { Self.text(t.leg.remoteName) }
  private func caller(of t: Tracked) -> VpCallerDisplay { VpCallerDisplay(number: number(of: t), name: name(of: t)) }

  private static func text(_ s: String?) -> String? {
    guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    return s
  }

  /// CallKit first, then the app, as on Android.
  private func publish(_ t: Tracked) {
    if t.isHidden { return }
    let call = snapshot(t)
    t.saidMerged = call.merged
    report(t, call)
    host?.callsChanged()
    // CallKit's side may have put it on hold again just now, and that was told.
    if !t.awaitingMedia, t.state == call.state { host?.emit(call) }
  }

  private func report(_ t: Tracked, _ call: EngineCallSnapshot) {
    // An outgoing call's first callbacks come from inside `host.invite`.
    guard let reporting, t.announced else { return }
    if call.state == .ended { return reporting.ended(callId: t.id, reason: call.endReason ?? .remote) }
    let caller = caller(of: t)
    if caller != t.caller {
      t.caller = caller
      reporting.updated(callId: t.id, caller: withLine(caller, t))
    }
    if call.state == .ringing && !t.saidConnecting {
      t.saidConnecting = true
      reporting.outgoingConnecting(callId: t.id)
    }
    if call.connectedAt != nil && !t.saidConnected {
      t.saidConnected = true
      reporting.connected(callId: t.id)
    }
    // A call being transferred stays as it was. CallKit goes by what was asked:
    // it may ask for a hold again, for a mobile call, before a resume is through.
    let held = call.state == .transferring ? t.saidHeld : call.state == .heldByMe && t.hold.wanted != false
    // Nothing while a merge waits for it, or it is on its way back for one. Told that
    // one of them is live, iOS would put the other on hold, and in a merge that is
    // both. The merge itself takes them off hold there.
    let isMerging = (t.comingBack && t.leg.merged != .none) || steps.contains { $0.command == .merge && $0.calls.contains { $0 === t } }
    if held != t.saidHeld, !isMerging {
      t.saidHeld = held
      reporting.held(callId: t.id, held: held)
    }
  }

  private func snapshot(_ t: Tracked) -> EngineCallSnapshot {
    let ended = t.state == .ended
    return EngineCallSnapshot(
      id: t.id,
      incoming: t.incoming,
      state: t.state,
      number: number(of: t),
      name: name(of: t),
      startedAt: t.startedAt,
      connectedAt: t.connectedAt,
      muted: host?.isMuted ?? false,
      encrypted: !ended && t.connectedAt != nil && t.leg.encryption == .srtp && host?.signallingIsTls == true,
      hdAudio: !ended && Mapping.isHd(mimeType: t.leg.audioCodec),
      endReason: t.endReason,
      called: t.called,
      alsoRinging: t.alsoRinging,
      repeatCount: t.repeatCount,
      lastAnswered: t.lastAnswered,
      callerApplied: t.callerApplied,
      merged: !ended && t.leg.merged != .none)
  }

  private func snapshot(_ w: Waiting, ended: VpEndReason? = nil) -> EngineCallSnapshot {
    EngineCallSnapshot(
      id: w.id, incoming: false, state: ended == nil ? .dialling : .ended, number: Rules.dialString(w.number),
      startedAt: w.startedAt, muted: host?.isMuted ?? false, encrypted: false, hdAudio: false, endReason: ended)
  }

  // MARK: Checks

  private func running() throws -> any EngineCallHost {
    guard let host, host.isRunning else { throw VpEngineError.invalidState("Engine not started") }
    return host
  }

  private func tracked(_ callId: String) throws -> Tracked {
    if waiting?.id == callId { throw VpEngineError.invalidState("Call is not connected") }
    guard let t = calls.first(where: { $0.id == callId }) else { throw VpEngineError.noSuchCall(callId) }
    return t
  }

  private func ringing(_ callId: String) throws -> Tracked {
    let t = try tracked(callId)
    guard t.state == .incoming, !t.refused else { throw VpEngineError.invalidState("Call is not ringing") }
    return t
  }

  private func requireSrtpOnly(_ host: any EngineCallHost) throws {
    if host.isSrtpOnly { return }
    log("call refused: media encryption not mandatory SRTP (APP13)")
    throw VpEngineError.invalidState("Media encryption is not mandatory SRTP")
  }

  /// The SIP URI for a number, an extension or a feature code. Backstop for
  /// every request that sets a call up: never one towards an emergency number.
  private func target(_ number: String) throws -> String {
    try refuseEmergency(number)
    try refuseOutsideTest(number)
    guard let domain = host?.domain else { throw VpEngineError.notRegistered }
    let dial = Rules.dialString(number)
    guard Rules.isDialable(dial) else { throw VpEngineError.invalidState("Not a dialable number") }
    return "sip:\(dial)@\(domain)"
  }

  /// liblinphone's own error says nothing useful, and might quote a number.
  private func attempt<T>(_ failure: String, _ body: () throws -> T) throws -> T {
    do {
      return try body()
    } catch let e as VpEngineError {
      throw e
    } catch {
      throw VpEngineError.invalidState(failure)
    }
  }

  /// Now, or once liblinphone's callback has returned. By then nobody is
  /// waiting for an error, so a command that fails ends the call: CallKit
  /// already shows it as done.
  private func perform(_ failure: String, on t: Tracked, _ body: @escaping @MainActor () throws -> Void) throws {
    if callbackDepth == 0 { return try attempt(failure) { try body() } }
    _ = scheduler.after(0) { [weak self, weak t] in
      guard let self, let t, t.state != .ended, self.calls.contains(where: { $0 === t }) else { return }
      do {
        try body()
      } catch {
        self.log("call \(t.id): \(failure), ending it")
        t.intent = t.intent ?? .hangUp
        if self.isUnanswered(t) { self.declineSoon(t, after: 1) } else { try? self.leave(t) }
      }
    }
  }

  private func log(_ message: String, level: String = "ENGINE") { host?.log(message, level: level) }
}
