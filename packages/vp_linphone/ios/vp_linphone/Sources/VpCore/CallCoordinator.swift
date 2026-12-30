import Foundation

/// The mapping between CallKit's call UUIDs and the engine's call ids, and
/// every rule between the two. Pure, so all of it runs in tests with a fake
/// CallKit, engine and clock; CallKitProvider and PushKitReceiver only
/// translate Apple's types.
///
/// - **Pushes.** iOS ends an app that takes a VoIP push without reporting a
///   call, and then stops its pushes. So `pushArrived` always reports a new
///   call, before anything else, and only then calls the push's completion
///   handler. A repeat is reported with the UUID of the call it repeats, which
///   CallKit refuses unseen. Any other push with no call of its own to show
///   (signed out, too old, cancelled, not a call) is reported and ended at once.
/// - **A cancel push** ends the call it names while that waits or rings, and never
///   one that was answered. The newest word on a call wins: an INVITE that comes
///   after its cancel push still rings, because a caller who had gone would have
///   none, and SIP's own CANCEL follows it on the same connection. Not ringing
///   would lose a real call; ringing costs a moment.
/// - **Which INVITE belongs to which push** is what the INVITE's push id says.
///   Only an INVITE without one is matched by order.
/// - **A Focus** can't know the caller of a nameless push, so iOS is asked again
///   when the INVITE has brought the number. If it still says no, the call rings
///   out unseen here and the other devices go on ringing. Only a caller the user
///   has blocked is declined.
/// - **A call nobody answers** is ended by CallKit itself after a minute. That is no
///   Decline: it is a missed call here, and goes on ringing for the caller.
/// - **The engine is the truth.** What it reports is passed on to CallKit as a
///   request where CallKit has to perform it (answer, hold, mute). CallKit then
///   calls back, and that echo is recognised and never sent to the engine.
/// - **An outgoing call** is CallKit's before it is the far end's: the engine
///   sends the INVITE only when CallKit performs the start. Refused, nothing has
///   been sent.
/// - **Audio.** The engine gets the audio session only from CallKit's
///   didActivate, however early the call connects.
/// - **Emergency numbers** never reach CallKit (APP6).
///
/// `log` gets words and the engine's own call ids. A number, a name, a push id or a
/// token must never reach it.
@MainActor public final class CallCoordinator: VpCallReporting {
  /// How long a call reported for a push waits for its INVITE. The edge holds
  /// the INVITE for 8 s while the phone registers (PushHandler's
  /// REGISTER_BUDGET_MS on Android); 2 s more lets an INVITE released at the
  /// last moment arrive. Longer only rings for a caller who has gone. The same
  /// time decides whether a push and an INVITE can belong together.
  public static let inviteTimeout: TimeInterval = 10

  /// The same for a call that somebody has answered. They wait with the phone at their
  /// ear, and the edge's 8 s, its 1 s for the push's id and the gateway's 2 s can come
  /// to more than 10.
  public static let answeredInviteTimeout: TimeInterval = 13

  /// The edge sends a held INVITE once the phone has registered. It waits up to
  /// 1 s for the push's id, and the gateway 2 s, so none in this time means that
  /// the caller has gone. If they were only slow, the INVITE still rings, as a
  /// new call.
  public static let inviteAfterRegistering: TimeInterval = 4

  /// How long a call that is over is remembered by its push's id, so that a push
  /// for it that comes late doesn't ring.
  public static let endedPushLifetime: TimeInterval = 60

  /// CallKit ends a call that nobody answers by itself, 60.06 s after it was reported
  /// (measured on an iPhone, iOS 26.5), and its End says nothing of why. Only the time
  /// tells it from a tap on Decline. Half a second early for a timer that isn't ours.
  /// Five late, for a main queue that was busy: no tap can come by then. No longer, in
  /// case another iOS lets it ring on, and people can tap.
  static let ringsOutAfter: Range<TimeInterval> = 59.5..<65

  /// Off, for the same reasons Android leaves self-managed calls out of the
  /// phone's call log:
  /// - the phone's Recents syncs to the user's other devices through iCloud,
  ///   which would put customers' numbers outside the app (APP5), and we can't
  ///   clear them at sign-out;
  /// - pushes with no call to show would each leave an "Incoming call" entry;
  /// - the app's own Recents is the complete one (answered elsewhere, shared
  ///   lines, voicemail).
  /// Calls asked for by Siri, a car or older entries still work.
  public static let includesCallsInRecents = false

  /// One call and one waiting; the engine's merge joins at most those two.
  public static let maximumCalls = 2

  /// How long a call from Siri or a car waits for the engine to have an account.
  static let systemCallTimeout: TimeInterval = 10
  static let systemCallRetry: TimeInterval = 0.5
  /// A merge resumes the held call within this, or it failed.
  static let joinTimeout: TimeInterval = 5
  static let diallerLasts: TimeInterval = 30 * 60
  private static let rememberedPushes = 64

  /// One call in CallKit.
  private final class Entry {
    /// What the user did before the INVITE came, applied when it does.
    enum Intent { case none, answer, decline }

    var uuid: UUID
    var outgoing: Bool
    /// Nil while a push waits for its INVITE.
    var callId: String?
    var display: CallKitDisplay
    /// CallKit has it: the report was accepted, or the start was performed.
    var reported = false
    /// It ended before CallKit accepted the report, which must come first.
    var endReason: CallKitEndReason?
    var intent = Intent.none
    /// The push it was reported for, others taken for repeats of it, and the one
    /// its INVITE names.
    var pushId: String?
    var otherPushIds: [String] = []
    var invitePushId: String?
    /// The push's age when it came, by the phone's clock.
    var pushAge: TimeInterval?
    /// iOS refused it and it isn't declined: it rings out, and CallKit doesn't
    /// have it.
    var silent = false
    /// When CallKit was told of it, for a push before its INVITE.
    var reportedAt: TimeInterval?
    /// CallKit's answer, not completed until the INVITE is here.
    var heldAnswer: ((Bool) -> Void)?
    /// `onHeldAnswer` has said that it waits, and not yet what became of it.
    var isShownHeld = false
    var cancelTimeout: (() -> Void)?
    /// When the wait for its INVITE began: at its push, or the last one taken for it.
    var waitsSince: TimeInterval = 0
    var cancelEarlyEnd: (() -> Void)?
    /// The INVITE came less than `inviteTimeout` ago.
    var inviteIsRecent = false

    /// The engine keeps the INVITE until CallKit performs the start.
    var awaitsStart = false

    var answered = false
    var answerRequested = false
    var connected = false
    var connecting = false
    var toldConnecting = false
    var toldConnected = false

    /// The engine's hold state, or what it was last told to make it.
    var engineHeld = false
    /// CallKit's, or what it was last asked to make it.
    var kitHeld = false
    /// Merged, and still on hold in CallKit whatever `kitHeld` says: see `liftHold`.
    var leftHeld = false
    /// CallKit has been asked to resume it, and isn't asked again.
    var askedToLift = false
    /// The dialler was opened for an emergency number while this call was up, or one
    /// it has been merged with since. For the rest of that call CallKit is asked to answer
    /// it or to take it off hold only as somebody resumes it, and once for each time.
    var keepsQuiet = false
    var isResumed = false
    /// By the same clock as `diallerOpened`.
    var began: TimeInterval = 0
    /// On hold and being merged. CallKit learns of that resume from the merge.
    var joining = false
    var cancelJoining: (() -> Void)?
    var kitMuted = false
    /// Requests CallKit has accepted and not yet performed.
    var holdEchoes: [Bool] = []
    var muteEchoes: [Bool] = []
    /// Muted for safety while CallKit and the engine disagree. The last echo
    /// settles it, so nothing is asked of CallKit until then.
    var muteInDoubt = false
    /// With which call; nil to be on its own again.
    var groupEchoes: [UUID?] = []
    /// Merged with this one on iOS's screen only, and CallKit hasn't been asked to undo
    /// that yet.
    var staysGrouped: UUID?

    init(uuid: UUID, outgoing: Bool, callId: String?, display: CallKitDisplay) {
      self.uuid = uuid
      self.outgoing = outgoing
      self.callId = callId
      self.display = display
    }

    /// Hold and mute mean something to CallKit from here on.
    var up: Bool { outgoing ? reported : answered }
    var waitingOnScreen: Bool { callId == nil && intent != .decline }
    /// CallKit has it, or has its report and hasn't answered yet.
    var ringing: Bool { callId != nil && !outgoing && !answered && !answerRequested && !connected }
    var inCallKit: Bool { intent != .decline && !silent && (reported || !outgoing) }
    func has(pushId: String) -> Bool {
      self.pushId == pushId || invitePushId == pushId || otherPushIds.contains(pushId)
    }
  }

  /// An INVITE that came without a push: its push may still be on the way.
  private final class PushlessInvite {
    let callId: String
    let pushId: String?
    var endReason: CallKitEndReason?
    init(_ callId: String, _ pushId: String?) {
      self.callId = callId
      self.pushId = pushId
    }
  }

  /// A push whose call has left the screen, or never got there, and whose INVITE
  /// may still come.
  private struct Lapsed {
    let pushId: String?
    let age: TimeInterval?
    let at: TimeInterval
  }

  /// The UUID of a report that has nothing new to show. For the release it is this
  /// default, and only a debug build's push proof sets another
  /// (tool/ios/push_proof.py).
  public var repeatReport = PushRepeatReport.callsOwn

  /// The engine. Weak: it holds the coordinator as its `VpCallReporting`.
  public weak var control: VpCallControlling?

  private let kit: CallKitPresenting
  private let scheduler: VpScheduling
  private let emergencyNumber: @MainActor (String) -> String?
  private let isSignedIn: @MainActor () -> Bool
  private let makeId: () -> UUID
  /// Every id that CallKit had from us.
  private var ourIds: Set<UUID> = []
  private let clock: PushCallClock

  /// Oldest first.
  private var calls: [Entry] = []
  private var pushless: [PushlessInvite] = []
  private var lapsed: [Lapsed] = []
  private var seenPushes: [String] = []
  /// Oldest first.
  private var endedPushes: [(id: String, at: TimeInterval)] = []
  /// Pushes whose call the user declined before its INVITE.
  private var declinedPushes: [String] = []
  private var mergedCalls: Set<String> = []
  /// CallKit has performed it, and shows both live, whatever the engine has.
  private var mergeIsShown = false
  /// The engine is being told of a merge that CallKit asked for.
  private var grouping = false
  private var engineMuted = false
  private var tellingMute = false
  private var audioActive = false
  private var cancelAwake: (() -> Void)?
  private var awakeUntil: TimeInterval = 0
  private var systemCall: SystemCall?

  /// `emergencyNumber` is `EmergencyNumbers.emergencyNumber(in:)`. It has no
  /// default, so no caller can leave the rule out by accident.
  public init(
    kit: CallKitPresenting,
    scheduler: VpScheduling,
    emergencyNumber: @escaping @MainActor (String) -> String?,
    isSignedIn: @escaping @MainActor () -> Bool,
    clock: PushCallClock? = nil,
    newId: @escaping () -> UUID = { UUID() }
  ) {
    self.kit = kit
    self.scheduler = scheduler
    self.emergencyNumber = emergencyNumber
    self.isSignedIn = isSignedIn
    makeId = newId
    self.clock = clock ?? PushCallClock()
  }

  /// A push has just put a call on the screen, and its INVITE isn't here yet, so
  /// the engine has no call to tell the app about. A recording must stop now: the
  /// user can answer first, and then the INVITE, the answer and the call's audio
  /// come in one go (IOS-67).
  public var onCallComing: (@MainActor () -> Void)?

  /// An answer waits for its INVITE, or no longer does.
  public var onHeldAnswer: (@MainActor (HeldAnswer) -> Void)?

  /// The call log. An answer on iOS's screen can be lost in many ways, and each of them
  /// says so here.
  public var log: (@MainActor (String) -> Void)?

  /// Whether iOS lists a call that isn't ours (`hasOther`).
  public var hasOtherCall: (@MainActor () -> Bool)?

  /// Whether CallKit may be asked to take a call off hold. While the phone has a call
  /// that isn't ours, only as somebody resumes it: nothing of ours competes with that one.
  private func mayLift(_ call: Entry) -> Bool {
    let isNearDialler = diallerOpened.map { call.began < $0 + Self.diallerLasts } ?? false
    return call.isResumed || !(call.keepsQuiet || isNearDialler || hasOtherCall?() == true)
  }
  /// When the phone's dialler was last opened for an emergency number. Nothing says when
  /// it is done, so a call that begins soon after counts as one that was there then.
  private var diallerOpened: TimeInterval?

  /// Whether CallKit may offer "merge calls".
  public var canMerge: Bool { control is VpCallMerging }

  // ---- pushes

  /// A VoIP push. `done` is PushKit's completion handler: called once, after
  /// CallKit has answered the report, on every path.
  public func pushArrived(_ push: PushCallPayload, done: @escaping () -> Void) {
    switch push {
    // Signed out as well: the call it names may still be on the screen.
    case .callCancelled(let pushId): callCancelled(pushId, done)
    case .incomingCall(let pushId, let sentAt) where isSignedIn(): callPushed(pushId, sentAt, done)
    case .incomingCall, .notACall: reportAgain(nil, .failed, done)
    }
  }

  private func callPushed(_ pushId: String?, _ sentAt: String?, _ done: @escaping () -> Void) {
    let age = clock.age(sentAt: sentAt)
    let isNews = !(pushId.map { seenPushes.contains($0) || hasEnded($0) } ?? false)
    if let shown = alreadyShown(pushId, age) {
      reportAgain(shown.call, shown.reason, done)
    } else {
      let call = Entry(uuid: newId(), outgoing: false, callId: nil, display: .waiting)
      call.pushId = pushId
      call.pushAge = age
      begin(call)
      startTimeout(call)
      report(call, then: done)
      onCallComing?()
    }
    // After the report, so nothing the engine does can get in its way. Also for
    // a push that shows nothing: it may be another call, whose INVITE then
    // reports itself.
    if isNews { forgetDeclined() }
    stayAwake(for: Self.inviteTimeout)
    control?.wakeForPush(pushId: pushId)
  }

  /// The caller hung up. A call still waiting for its INVITE is over. One whose
  /// INVITE is here has usually ended by SIP already; if not, this ends it, on
  /// this phone only. An INVITE that named no push was matched by order and may
  /// be another call's, with its caller still there, so that is left to SIP.
  private func callCancelled(_ pushId: String, _ done: @escaping () -> Void) {
    let call = calls.first { $0.invitePushId == pushId || ($0.invitePushId == nil && $0.has(pushId: pushId)) }
    let isRepeat = hasEnded(pushId)
    rememberEnded(pushId)
    // A repeat is no news: an INVITE that is here now came after the first one.
    guard let call, !(isRepeat && call.callId != nil), isOver(call, pushId) else {
      // Declined before its INVITE, which now won't come.
      if let call, call.callId == nil, call.intent == .decline { remove(call) }
      return reportAgain(call.flatMap { has($0) ? $0 : nil }, .remoteEnded, done)
    }
    let uuid = repeatId(call.inCallKit ? call : nil)
    let hadInvite = call.callId != nil
    let end = { [weak self] (refusal: CallKitRefusal?) in
      guard let self else { return }
      // It may have been answered, or its INVITE have come, since.
      let ends = self.has(call) && (call.callId != nil) == hadInvite && (!hadInvite || call.ringing)
      // Or have been declined.
      let declined = call.intent == .decline
      let shown = ends && !declined && call.reported && call.uuid == uuid
      if refusal == nil, !shown { self.kit.reportEnded(uuid, .remoteEnded) }
      guard ends else { return }
      if !hadInvite { self.lapse(call) }
      if declined { self.remove(call) } else { self.finish(call, .remoteEnded, endInEngine: true) }
    }
    kit.reportIncoming(uuid, call.inCallKit ? call.display : .waiting) { refusal in
      end(refusal)
      done()
    }
  }

  /// Whether the cancelling of `pushId`'s call ends this one.
  private func isOver(_ call: Entry, _ pushId: String) -> Bool {
    if call.callId == nil {
      guard call.intent != .decline else { return false }
      // Shown for two pushes: it goes on for the other.
      if call.pushId == pushId, !call.otherPushIds.isEmpty { call.pushId = call.otherPushIds.removeFirst() }
      call.otherPushIds.removeAll { $0 == pushId }
      return call.pushId == pushId
    }
    return call.ringing && call.invitePushId == pushId
  }

  private func rememberEnded(_ pushId: String) {
    endedPushes.removeAll { $0.id == pushId }
    endedPushes.append((pushId, clock.uptime()))
    if endedPushes.count > Self.rememberedPushes { endedPushes.removeFirst() }
  }

  private func hasEnded(_ pushId: String) -> Bool {
    let now = clock.uptime()
    endedPushes.removeAll { now - $0.at > Self.endedPushLifetime }
    return endedPushes.contains { $0.id == pushId }
  }

  /// Why this push needs no call of its own on screen and which call it belongs
  /// to, or nil when it needs one. A push doesn't say which INVITE it belongs
  /// to, so without the INVITE's push id this goes by time. A wrong guess hides
  /// nothing: an INVITE nothing is waiting for is always reported as a new call.
  private func alreadyShown(_ pushId: String?, _ age: TimeInterval?) -> (call: Entry?, reason: CallKitEndReason)? {
    if let pushId {
      if seenPushes.contains(pushId) { return (calls.first { $0.has(pushId: pushId) }, .answeredElsewhere) }
      Self.remember(pushId, in: &seenPushes)
      if let call = calls.first(where: { $0.invitePushId == pushId }) {
        pushless.removeAll { $0.callId == call.callId }
        clock.callCame(age: age)
        return (call, .answeredElsewhere)
      }
      if hasEnded(pushId) { return (nil, .remoteEnded) }
    }
    // The INVITE beat its push here.
    if let index = pushless.firstIndex(where: { $0.pushId == nil || $0.pushId == pushId }) {
      let invite = pushless.remove(at: index)
      clock.callCame(age: age)
      let call = find(invite.callId)
      if let pushId { call?.otherPushIds.append(pushId) }
      return (call, invite.endReason ?? .answeredElsewhere)
    }
    if clock.isTooOld(age) {
      lapsed.append(Lapsed(pushId: pushId, age: age, at: clock.uptime()))
      return (nil, .unanswered)
    }
    // A call is already waiting for its INVITE. Two nameless "Incoming call"s
    // would tell the user nothing, so this only restarts the wait.
    if let waiting = calls.first(where: \.waitingOnScreen) {
      if let pushId { waiting.otherPushIds.append(pushId) }
      startTimeout(waiting)
      return (waiting, .answeredElsewhere)
    }
    // A second push for the call that is ringing now, unless its INVITE named
    // another push.
    if let ringing = calls.first(where: {
      $0.inviteIsRecent && !$0.answered && !$0.connected && $0.invitePushId == nil
    }) {
      if let pushId { ringing.otherPushIds.append(pushId) }
      return (ringing, .answeredElsewhere)
    }
    return nil
  }

  /// A report made only because iOS requires one for each push. During a call it
  /// has that call's UUID, as Apple advises: CallKit then refuses it unseen
  /// (https://developer.apple.com/forums/thread/817976). If CallKit takes it, the
  /// call had just gone from the screen, and this ends it again.
  private func reportAgain(_ call: Entry?, _ reason: CallKitEndReason, _ done: @escaping () -> Void) {
    let shown = call.flatMap { $0.inCallKit ? $0 : nil } ?? calls.first { $0.reported && $0.inCallKit }
    let uuid = repeatId(shown)
    kit.reportIncoming(uuid, shown?.display ?? .waiting) { [weak self] refusal in
      if refusal == nil { self?.kit.reportEnded(uuid, reason) }
      done()
    }
  }

  private func repeatId(_ shown: Entry?) -> UUID {
    guard let shown else { return newId() }
    switch repeatReport {
    case .callsOwn: return shown.uuid
    case .freshWhileRinging: return calls.contains { $0.up || $0.connected } ? shown.uuid : newId()
    case .alwaysFresh: return newId()
    }
  }

  /// Without its push's id an INVITE goes to the oldest call waiting. With
  /// another call on its way that may be the wrong one, and the wrong call must
  /// never be declined. At worst the declined one rings again.
  private func forgetDeclined() {
    for call in calls where call.callId == nil && call.intent == .decline {
      lapse(call)
      remove(call)
    }
  }

  private func lapse(_ call: Entry) {
    lapsed.append(Lapsed(pushId: call.pushId, age: call.pushAge, at: clock.uptime()))
  }

  /// Whether this INVITE's push has been and gone.
  private func takeLapsed(_ pushId: String?) -> Bool {
    let now = clock.uptime()
    lapsed.removeAll { now - $0.at > Self.inviteTimeout }
    guard let index = lapsed.firstIndex(where: { pushId == nil || $0.pushId == pushId }) else {
      return pushId.map(seenPushes.contains) ?? false
    }
    clock.callCame(age: lapsed.remove(at: index).age)
    return true
  }

  private static func remember(_ pushId: String, in list: inout [String]) {
    list.append(pushId)
    if list.count > rememberedPushes { list.removeFirst() }
  }

  /// The phone has registered. Safe to call at any time.
  public func registered() {
    for call in calls where call.waitingOnScreen {
      call.cancelEarlyEnd?()
      call.cancelEarlyEnd = scheduler.after(Self.inviteAfterRegistering) { [weak self, weak call] in
        // Not when somebody has answered it, and waits: `answeredInviteTimeout`.
        if let call, call.intent != .answer { self?.stopWaiting(call, .remoteEnded) }
      }
    }
  }

  private func startTimeout(_ call: Entry) {
    cancelTimers(call)
    call.waitsSince = clock.uptime()
    waitForInvite(call)
  }

  /// For what is left of its time, which an answer makes longer.
  private func waitForInvite(_ call: Entry) {
    let isAnswered = call.intent == .answer
    let left = (isAnswered ? Self.answeredInviteTimeout : Self.inviteTimeout) - (clock.uptime() - call.waitsSince)
    call.cancelTimeout?()
    call.cancelTimeout = scheduler.after(max(0, left)) { [weak self, weak call] in
      if let call { self?.stopWaiting(call) }
    }
    if isAnswered { stayAwake(for: left) }
  }

  private func cancelTimers(_ call: Entry) {
    call.cancelTimeout?()
    call.cancelTimeout = nil
    call.cancelEarlyEnd?()
    call.cancelEarlyEnd = nil
    notJoining(call)
  }

  /// No INVITE came. `reason` when the phone was registered in time for one.
  private func stopWaiting(_ call: Entry, _ reason: CallKitEndReason? = nil) {
    // Declined: CallKit let it go long ago.
    if call.intent == .decline { return remove(call) }
    lapse(call)
    finish(call, reason ?? (call.intent == .answer ? .failed : .unanswered))
  }

  /// Never for less than was asked before.
  private func stayAwake(for seconds: TimeInterval) {
    let now = clock.uptime()
    if let cancelAwake { cancelAwake() } else { kit.keepAwake(true) }
    awakeUntil = max(awakeUntil, now + seconds)
    cancelAwake = scheduler.after(awakeUntil - now) { [weak self] in
      self?.cancelAwake = nil
      self?.kit.keepAwake(false)
    }
  }

  // ---- reporting an incoming call

  /// `then` runs whatever iOS decides, after the call has been ended if it is
  /// to be.
  private func report(_ call: Entry, then: @escaping () -> Void = {}) {
    let shown = call.display
    call.reportedAt = clock.uptime()
    kit.reportIncoming(call.uuid, shown) { [weak self] refusal in
      self?.reportAnswered(call, refusal, shown)
      then()
    }
  }

  private func reportAnswered(_ call: Entry, _ refusal: CallKitRefusal?, _ shown: CallKitDisplay) {
    if let refusal {
      if call.endReason == nil, has(call) { refused(call, refusal, shown) }
      return
    }
    call.reported = true
    if let reason = call.endReason {
      kit.reportEnded(call.uuid, reason)
      return
    }
    guard calls.contains(where: { $0 === call }) else { return }
    if call.display != shown { kit.update(call.uuid, call.display) }
    bringUpToDate(call)
  }

  private func refused(_ call: Entry, _ refusal: CallKitRefusal, _ shown: CallKitDisplay) {
    if call.callId == nil {
      // The INVITE brings the number, and is reported as a new call.
      lapse(call)
      remove(call)
    } else if shown == .waiting, call.display != .waiting {
      // The INVITE came while iOS was deciding about a nameless call.
      call.uuid = newId()
      report(call)
    } else if call.connected {
      if call.keepsQuiet { (call.silent, call.engineHeld) = (true, keepInEngine(call)) } else { startInstead(call) }
    } else if refusal == .blocked {
      remove(call, endInEngine: true)
    } else {
      call.silent = true
    }
  }

  /// Answered in our own screen while iOS won't show it as an incoming call.
  /// Without CallKit it would have no audio, and a Focus doesn't stop a call the
  /// user starts.
  private func startInstead(_ call: Entry) {
    call.silent = false
    call.outgoing = true
    call.uuid = newId()
    requestStart(call)
  }

  // ---- the engine's reports (VpCallReporting)

  public func incomingInvite(callId: String, caller: VpCallerDisplay) {
    incomingInvite(callId: callId, caller: caller, pushId: nil)
  }

  /// `pushId` is the INVITE's `PushCallPayload.inviteHeader`, when it has one.
  public func incomingInvite(callId: String, caller: VpCallerDisplay, pushId: String?) {
    if find(callId) != nil {
      updated(callId: callId, caller: caller)
      return
    }
    let pushId = PushCallPayload.text(pushId)
    if let pushId, declinedPushes.contains(pushId) {
      log?("INVITE of call \(callId): declined here before it came")
      calls.first { $0.callId == nil && $0.pushId == pushId }.map { remove($0) }
      return endInEngine(callId, ringing: true)
    }
    let display = display(caller)
    let match = calls.first {
      guard $0.callId == nil else { return false }
      guard let pushId else { return true }
      return $0.intent != .decline && $0.has(pushId: pushId)
    }
    guard let waiting = match else {
      let call = Entry(uuid: newId(), outgoing: false, callId: callId, display: display)
      call.invitePushId = pushId
      sayNotJoined(callId, pushId)
      begin(call)
      markRecent(call)
      if !takeLapsed(pushId) { expectPush(callId, pushId) }
      report(call)
      return
    }
    cancelTimers(waiting)
    waiting.callId = callId
    waiting.invitePushId = pushId
    if waiting.intent == .decline {
      log?("INVITE of call \(callId): declined here before it came")
      return remove(waiting, endInEngine: true)
    }
    clock.callCame(age: waiting.pushAge)
    markRecent(waiting)
    show(waiting, display)
    if let answer = waiting.heldAnswer {
      waiting.heldAnswer = nil
      // The time first: after an id that ends in digits it reads as a phone number,
      // and the log's scrubber takes it out.
      log?("held answer: its INVITE is here, \(sincePush(waiting)), call \(callId)")
      tellHeld(waiting, .came)
      answerInEngine(waiting, answer)
      // The engine wouldn't have it, and perhaps says nothing of it to anybody.
      if !has(waiting) { onHeldAnswer?(HeldAnswer(waiting.uuid, .ended)) }
    }
  }

  /// Why this INVITE is a new call. With a call on the screen that waits for one, that
  /// call's answer waits on for nothing.
  private func sayNotJoined(_ callId: String, _ pushId: String?) {
    let waiting = calls.filter { $0.callId == nil }
    if waiting.isEmpty {
      let push = pushId.map { seenPushes.contains($0) ? "came before" : "not here yet" } ?? "not named"
      log?("INVITE of call \(callId): no push call waits for it, its push: \(push)")
    }
    for call in waiting {
      let ids = call.pushId == nil ? "the push had none" : pushId.map(call.has) == true ? "the same" : "they differ"
      let how = call.intent == .answer ? "answered" : call.intent == .decline ? "declined" : "ringing"
      log?("INVITE of call \(callId) not joined to a push call that waits (\(how)), push ids: \(ids)")
    }
  }

  private func sincePush(_ call: Entry) -> String {
    "\(Int(((clock.uptime() - call.waitsSince) * 1000).rounded())) ms after its push"
  }

  private func expectPush(_ callId: String, _ pushId: String?) {
    let invite = PushlessInvite(callId, pushId)
    pushless.append(invite)
    _ = scheduler.after(Self.inviteTimeout) { [weak self] in
      self?.pushless.removeAll { $0 === invite }
    }
  }

  public func outgoingStarted(callId: String, number: String) {
    guard find(callId) == nil else { return }
    // The engine refuses these before anything else; if one ever got this far it
    // must still not become a CallKit call, and is never sent.
    guard emergencyNumber(number) == nil else {
      try? control?.hangUp(callId: callId)
      return
    }
    let call = Entry(
      uuid: newId(), outgoing: true, callId: callId, display: display(VpCallerDisplay(number: number, name: nil)))
    call.awaitsStart = true
    begin(call)
    requestStart(call)
  }

  private func begin(_ call: Entry) {
    call.began = clock.uptime()
    calls.append(call)
  }

  private func requestStart(_ call: Entry) {
    kit.request(.start(call.uuid, call.display.handle)) { [weak self] accepted in
      guard let self, !accepted, self.has(call) else { return }
      // iOS won't have it (a mobile call it can't hold, for example), and
      // without CallKit it would have no audio.
      self.remove(call, endInEngine: true)
    }
  }

  public func outgoingConnecting(callId: String) {
    guard let call = find(callId), call.outgoing else { return }
    call.connecting = true
    bringUpToDate(call)
  }

  public func connected(callId: String) {
    guard let call = find(callId) else { return }
    call.connected = true
    if call.silent { startInstead(call) } else { bringUpToDate(call) }
  }

  public func updated(callId: String, caller: VpCallerDisplay) {
    guard let call = find(callId) else { return }
    show(call, display(caller))
  }

  public func held(callId: String, held: Bool) {
    guard let call = find(callId) else { return }
    call.engineHeld = held
    if held { call.isResumed = false }
    if held { mergeIsHeld(callId) }
    bringUpToDate(call)
  }

  /// In the app or on iOS's screen, and merged calls come back together.
  public func resuming(callId: String) {
    guard let call = find(callId) else { return }
    call.isResumed = true
    if mergedCalls.contains(callId) { calls.forEach { $0.isResumed = true } }
    for grouped in calls where grouped.staysGrouped != nil {
      grouped.staysGrouped = nil
      group(grouped, with: nil)
    }
    if call.silent, call.connected { startInstead(call) }
  }

  public func stayedOnHold(callId: String) {
    guard let call = find(callId) else { return }
    notJoining(call)
    (call.engineHeld, call.isResumed) = (true, false)
    bringUpToDate(call)
  }

  public func ended(callId: String, reason: VpEndReason) {
    let outgoing = find(callId)?.outgoing ?? false
    let end = CallKitEndReason.of(reason, outgoing: outgoing)
    pushless.first { $0.callId == callId }?.endReason = end
    guard let call = find(callId) else { return }
    finish(call, end)
  }

  /// The microphone was muted or unmuted, in our own screen or by us.
  public func muteChanged(_ muted: Bool) {
    engineMuted = muted
    if tellingMute { return }
    calls.forEach { $0.muteInDoubt = false }
    calls.forEach(bringUpToDate)
  }

  private func setEngineMuted(_ muted: Bool) {
    engineMuted = muted
    // It reports this back, which is no news.
    tellingMute = true
    control?.setMuted(muted)
    tellingMute = false
  }

  /// The engine is joining these two calls. Call it before reporting the held
  /// one as resumed: CallKit answers a plain resume by holding the other call.
  public func merged(callIdA: String, callIdB: String) {
    let both: Set<String> = [callIdA, callIdB]
    // Also for a merge from CallKit, which knows of it already.
    for call in both.compactMap({ find($0) }) where call.kitHeld || call.engineHeld { join(call) }
    guard mergedCalls != both, let a = find(callIdA), let b = find(callIdB) else { return }
    calls.forEach { $0.staysGrouped = nil }
    mergedCalls = both
    mergeIsShown = false
    group(b, with: a.uuid)
  }

  private func group(_ call: Entry, with other: UUID?) {
    call.groupEchoes.append(other)
    kit.request(.group(call.uuid, with: other)) { accepted in
      guard !accepted, let echo = call.groupEchoes.firstIndex(of: other) else { return }
      call.groupEchoes.remove(at: echo)
    }
  }

  private func join(_ call: Entry) {
    call.joining = true
    call.cancelJoining?()
    call.cancelJoining = scheduler.after(Self.joinTimeout) { [weak self, weak call] in
      guard let self, let call else { return }
      self.notJoining(call)
      self.bringUpToDate(call)
    }
  }

  private func notJoining(_ call: Entry) {
    call.joining = false
    call.cancelJoining?()
    call.cancelJoining = nil
  }

  /// Grouped on iOS's screen, both calls are shown live and merged. Taken back.
  public func mergeFailed(callIdA: String, callIdB: String) {
    // CallKit's own request, which fails at once: it has grouped nothing.
    if grouping { return }
    let both = [callIdA, callIdB].compactMap { find($0) }
    both.forEach(notJoining)
    if mergedCalls == [callIdA, callIdB] {
      mergedCalls = []
      if let first = both.first, let last = both.last, both.count == 2 {
        // Not while the phone's dialler has the line: as somebody resumes one of them.
        if both.contains(where: { !mayLift($0) }) { last.staysGrouped = first.uuid } else { group(last, with: nil) }
      }
    }
    both.forEach(bringUpToDate)
  }

  /// The Core stopped, or never started. Its calls are gone. `restarting`
  /// keeps a push's call waiting, because the INVITE can still come.
  public func engineStopped(restarting: Bool) {
    for call in calls where call.callId != nil || !restarting {
      if call.intent == .decline { remove(call) } else { finish(call, .failed) }
    }
  }

  /// The platform refused this phone's account, so no INVITE can come for a push.
  /// A call already on its way or up isn't touched.
  public func pushCannotConnect() {
    for call in calls where call.callId == nil && !call.outgoing { stopWaiting(call, .failed) }
  }

  /// A new Core is up. Its microphone is on, and CallKit won't say again that the
  /// call is muted or that the session is active. The mute first, so nothing is
  /// heard in between.
  public func engineStarted() {
    if engineMuted { setEngineMuted(true) }
    if audioActive { control?.audioSessionActivated() }
  }

  // ---- CallKit's actions. `done(true)` fulfils the action, `done(false)` fails it.

  public func performStart(_ uuid: UUID, _ handle: String, _ done: @escaping (Bool) -> Void) {
    guard emergencyNumber(handle) == nil, let call = find(uuid), call.outgoing else { return done(false) }
    if call.awaitsStart, let callId = call.callId {
      call.awaitsStart = false
      // The engine sets the audio session up for the call here, and CallKit
      // activates it once this is fulfilled. When the INVITE doesn't go out, or
      // the call is over at once, failing the action ends it in CallKit.
      let sent = tell { try $0.startCall(callId: callId) }
      guard sent, has(call) else {
        remove(call)
        return done(false)
      }
    }
    call.reported = true
    done(true)
    kit.update(call.uuid, call.display)
    bringUpToDate(call)
  }

  /// Before the INVITE, `done` is kept: CallKit shows the call as connecting
  /// until it is completed.
  public func performAnswer(_ uuid: UUID, _ done: @escaping (Bool) -> Void) {
    log?("iOS hands over an answer, \(calls.count) calls here")
    guard let call = find(uuid), !call.outgoing, call.intent != .decline else {
      let why = find(uuid).map { $0.outgoing ? "an outgoing call" : "declined before its INVITE" } ?? "no such call here"
      log?("answer refused: \(why)")
      return done(false)
    }
    guard call.callId != nil else {
      log?("answer held for the INVITE, \(sincePush(call))\(call.heldAnswer == nil ? "" : ", once more")")
      call.heldAnswer?(false)
      call.intent = .answer
      call.heldAnswer = done
      tellHeld(call, .waiting)
      return waitForInvite(call)
    }
    answerInEngine(call, done)
  }

  /// CallKit gave up on an answer still waiting for its INVITE. That action
  /// must not be completed any more, and may already have ended the call.
  public func answerTimedOut(_ uuid: UUID) {
    guard let call = find(uuid) else { return }
    log?("iOS gave up on an answer\(call.heldAnswer == nil ? "" : " held for the INVITE")")
    call.heldAnswer = nil
    if call.callId == nil { lapse(call) }
    finish(call, .failed, endInEngine: true)
  }

  private func tellHeld(_ call: Entry, _ what: HeldAnswer.What) {
    guard call.isShownHeld || what == .waiting else { return }
    call.isShownHeld = what == .waiting
    onHeldAnswer?(HeldAnswer(call.uuid, what, callId: call.callId))
  }

  /// Hang up on our own screen, while an answer waits or as its INVITE comes.
  public func endHeldAnswer(_ id: String) {
    guard let call = calls.first(where: { $0.uuid.uuidString == id }), call.intent == .answer else { return }
    if call.callId != nil { return finish(call, .remoteEnded, endInEngine: true) }
    failHeldAnswer(call, "hung up in the app")
    declineLater(call)
    // Its report came first: the user has answered it.
    kit.reportEnded(call.uuid, .remoteEnded)
  }

  public func performEnd(_ uuid: UUID, _ done: @escaping (Bool) -> Void) {
    // Already over: ending it is what was asked.
    guard let call = find(uuid) else { return done(true) }
    if hasRungOut(call) {
      ringOut(call)
      return done(true)
    }
    failHeldAnswer(call)
    if call.callId == nil {
      declineLater(call)
    } else {
      // The user's own hang up, also before the INVITE.
      call.awaitsStart = false
      remove(call, endInEngine: true)
    }
    done(true)
  }

  /// Whether this End is CallKit's own, for a call nobody has answered. One answered in
  /// any way, or being answered, is ended as ever.
  private func hasRungOut(_ call: Entry) -> Bool {
    let unanswered = call.ringing || (call.callId == nil && call.intent == .none)
    guard call.reported, unanswered, let at = call.reportedAt else { return false }
    return Self.ringsOutAfter.contains(clock.uptime() - at)
  }

  /// Over on this phone, our own screen included, and no answer is sent.
  private func ringOut(_ call: Entry) {
    // Pushes came one after the other, and no INVITE yet. Nobody has said no, so one
    // that still comes has a caller there, and rings.
    if call.callId == nil { lapse(call) }
    remove(call)
    guard let callId = call.callId else { return }
    // Answered in our own screen, and waiting for the sound: ended as ever.
    if !tell({ try $0.rangOut(callId: callId) }) { endInEngine(call) }
  }

  /// As with the mute below: with a request of ours under way, a user's own tap
  /// can't be told from its echo, so the last one settles it.
  public func performHold(_ uuid: UUID, _ held: Bool, _ done: @escaping (Bool) -> Void) {
    guard let call = find(uuid), let callId = call.callId else { return done(false) }
    let echo = call.holdEchoes.firstIndex(of: held)
    if let echo { call.holdEchoes.remove(at: echo) }
    // A Hold that comes before the resume of `liftHold` is performed counts at once.
    let overtakesLift = held && echo == nil && call.askedToLift && call.holdEchoes == [false]
    guard call.holdEchoes.isEmpty || overtakesLift else { return done(true) }
    let before = (engine: call.engineHeld, kit: call.kitHeld, left: call.leftHeld)
    (call.kitHeld, call.leftHeld) = (held, false)
    // CallKit shows merged calls live before they are. A Hold then has to reach the
    // engine, though that call is on hold there: it is about to come back.
    let holdsJoining = held && echo == nil && !before.kit
    guard call.engineHeld != held || holdsJoining else { return done(true) }
    if !held, echo != nil {
      // The echo of a resume that has been overtaken, by a hold of iOS's own for
      // example. A resume is never believed on that: CallKit is asked to hold again.
      done(true)
      return bringUpToDate(call)
    }
    call.engineHeld = held
    let ok = tell { try $0.setHeld(callId: callId, held: held) }
    // CallKit stays as it was, and is told again if that isn't so.
    if !ok { (call.engineHeld, call.kitHeld, call.leftHeld) = before }
    done(ok)
    if held { mergeIsHeld(callId) }
  }

  /// Merged calls are held together, so none is on its way back any more.
  private func mergeIsHeld(_ callId: String) {
    find(callId).map(notJoining)
    guard mergedCalls.contains(callId) else { return }
    for call in calls where call.callId.map(mergedCalls.contains) == true {
      notJoining(call)
      bringUpToDate(call)
    }
  }

  /// CallKit shows `muted` for this call now. A user's tap on the lock screen
  /// looks the same as the echo of our own request, so with both under way
  /// neither can be told apart. CallKit performs them in order, so the last one
  /// is what the screen ends up showing, and the engine is made to match that.
  /// Until then a mute is believed and an unmute is not.
  public func performMute(_ uuid: UUID, _ muted: Bool, _ done: @escaping (Bool) -> Void) {
    guard let call = find(uuid) else { return done(false) }
    let echo = call.muteEchoes.firstIndex(of: muted)
    if let echo { call.muteEchoes.remove(at: echo) }
    guard call.muteEchoes.isEmpty else {
      if echo == nil, muted, !engineMuted {
        call.muteInDoubt = true
        setEngineMuted(true)
      }
      return done(true)
    }
    call.muteInDoubt = false
    call.kitMuted = muted
    // A user's own tap is always passed on, even if we think it is so already:
    // a user who unmutes must be heard.
    if echo == nil || engineMuted != muted { setEngineMuted(muted) }
    done(true)
    // The microphone is one for all calls.
    calls.forEach(bringUpToDate)
  }

  public func performDtmf(_ uuid: UUID, _ digits: String, _ done: @escaping (Bool) -> Void) {
    guard let callId = find(uuid)?.callId else { return done(false) }
    // CallKit passes a dial string's pauses along (",", ";"); it has waited.
    let tones = digits.filter { "0123456789*#ABCDabcd".contains($0) }
    if tones.isEmpty { return done(true) }
    done(tell { try $0.sendDtmf(callId: callId, digits: tones) })
  }

  public func performGroup(_ uuid: UUID, with other: UUID?, _ done: @escaping (Bool) -> Void) {
    if let call = find(uuid), let echo = call.groupEchoes.firstIndex(of: other) {
      call.groupEchoes.remove(at: echo)
      done(true)
      if let a = call.callId, let b = other.flatMap({ find($0) })?.callId {
        if mergedCalls == [a, b] { mergeIsShown = true }
        showedMerged(a, b)
      }
      return
    }
    guard let a = find(uuid)?.callId, let other, let b = find(other)?.callId, let merger = control as? VpCallMerging
    else { return done(false) }
    let before = (calls: mergedCalls, shown: mergeIsShown)
    (mergedCalls, mergeIsShown) = ([a, b], false)
    grouping = true
    defer { grouping = false }
    do {
      try merger.merge(callIdA: a, callIdB: b)
      done(true)
      calls.forEach { $0.staysGrouped = nil }
      // It may wait its turn in the engine.
      for call in [a, b].compactMap({ find($0) }) where call.engineHeld && !call.joining { join(call) }
      mergeIsShown = true
      showedMerged(a, b)
    } catch {
      (mergedCalls, mergeIsShown) = before
      [a, b].compactMap { find($0) }.forEach(notJoining)
      done(false)
      merger.systemMergeRefused(callId: a, error)
    }
  }

  /// CallKit has performed the merge, and both count as live there from now on. One
  /// that isn't live in the engine, and not on its way, is put on hold again. One
  /// that was on hold in CallKit really still is: `liftHold` sees to that.
  private func showedMerged(_ a: String, _ b: String) {
    let both = [a, b].compactMap { find($0) }
    // Merged with a call that was up as the dialler opened: the same goes for both.
    if both.contains(where: \.keepsQuiet) { both.forEach { $0.keepsQuiet = true } }
    for call in both where call.holdEchoes.isEmpty {
      if call.kitHeld { (call.leftHeld, call.askedToLift) = (true, false) }
      call.kitHeld = false
      bringUpToDate(call)
    }
  }

  /// iOS merges two calls and leaves the first on hold (measured on iOS 26.5). With
  /// only that one left it closes the audio session: up, and silent both ways. So
  /// once the call is back in the engine, CallKit is asked to resume it: once, and
  /// if it refuses once more when the other call has gone. Never after the dialler
  /// was opened for an emergency number: see `leaveOnHold`.
  private func liftHold(_ call: Entry) {
    guard call.leftHeld, !call.engineHeld, call.holdEchoes.isEmpty else { return }
    if call.keepsQuiet || !mayLift(call) { return leaveOnHold(call) }
    if call.askedToLift { return }
    (call.askedToLift, call.isResumed) = (true, false)
    call.holdEchoes.append(false)
    kit.request(.hold(call.uuid, false)) { [weak self] accepted in
      guard !accepted, let echo = call.holdEchoes.firstIndex(of: false) else { return }
      call.holdEchoes.remove(at: echo)
      self?.notLifted(call)
    }
  }

  /// CallKit won't take it off hold. So it is on hold here as well, and Resume asks again.
  private func notLifted(_ call: Entry) {
    if has(call), call.holdEchoes.isEmpty, !call.engineHeld { leaveOnHold(call) }
  }

  /// On hold in CallKit and live in the engine, while the phone has a call of its own.
  /// CallKit isn't asked to change that, so the engine is, and the app shows a call on
  /// hold with Resume to tap. Not one merged with a call that is live in CallKit: it has
  /// its sound with that one's.
  private func leaveOnHold(_ call: Entry) {
    let merged = calls.filter { $0 === call || ($0.callId.map(mergedCalls.contains) == true && mergedCalls.contains(call.callId ?? "")) }
    if merged.contains(where: { $0 !== call && $0.up && !$0.kitHeld && !$0.leftHeld }) {
      (call.kitHeld, call.leftHeld) = (false, true)
      return
    }
    for held in merged where held === call || held.leftHeld { (held.kitHeld, held.leftHeld) = (true, false) }
    call.engineHeld = keepInEngine(call)
  }

  private func keepInEngine(_ call: Entry) -> Bool {
    guard let callId = call.callId else { return false }
    return tell { try $0.keepOnHold(callId: callId) }
  }

  /// One of the merged calls has gone, and the other is a call like any other
  /// again. If CallKit never performed the merge, it won't now.
  private func mergeIsOver() {
    mergedCalls = []
    if !mergeIsShown { calls.forEach(notJoining) }
    mergeIsShown = false
    for call in calls where call.holdEchoes.isEmpty { call.askedToLift = false }
    calls.forEach(bringUpToDate)
  }

  public func audioActivated() {
    guard !audioActive else { return }
    audioActive = true
    control?.audioSessionActivated()
  }

  public func audioDeactivated() {
    guard audioActive else { return }
    audioActive = false
    control?.audioSessionDeactivated()
  }

  /// CallKit started over and has forgotten every call: ours end too. Its old
  /// actions are dead, so none is completed.
  public func providerReset() {
    audioDeactivated()
    // CallKit never had a silent one, so that rings on.
    for call in calls where !call.silent {
      call.heldAnswer = nil
      // In case its report is still on the way.
      call.endReason = .failed
      remove(call, endInEngine: true)
    }
  }

  // ---- shared

  private func find(_ uuid: UUID) -> Entry? { calls.first { $0.uuid == uuid } }
  private func find(_ callId: String) -> Entry? { calls.first { $0.callId == callId } }
  private func has(_ call: Entry) -> Bool { calls.contains { $0 === call } }

  private func display(_ caller: VpCallerDisplay) -> CallKitDisplay {
    .of(caller, isEmergency: { self.emergencyNumber($0) != nil })
  }

  private func show(_ call: Entry, _ display: CallKitDisplay) {
    guard call.display != display else { return }
    call.display = display
    if call.reported { kit.update(call.uuid, display) }
  }

  private func markRecent(_ call: Entry) {
    call.inviteIsRecent = true
    _ = scheduler.after(Self.inviteTimeout) { [weak call] in call?.inviteIsRecent = false }
  }

  private func answerInEngine(_ call: Entry, _ done: (Bool) -> Void) {
    guard let callId = call.callId else { return done(false) }
    // Answered here already, or in our own screen and CallKit is catching up.
    let answering = !call.answered && !call.connected
    if !answering { log?("answer: call \(callId) \(call.answered ? "was answered already" : "was answered in the app")") }
    call.answered = true
    if answering, !tell({ try $0.answer(callId: callId) }) {
      log?("answer: the engine refused call \(callId), and it ends")
      call.answered = false
      done(false)
      finish(call, .failed, endInEngine: true)
      return
    }
    // The engine may have ended it while answering.
    guard has(call) else {
      log?("answer: call \(callId) ended meanwhile")
      return done(false)
    }
    if answering { log?("answer: call \(callId) answered") }
    // Fulfilled now, not at `connected`: CallKit activates the audio session
    // only after this, and the engine may be waiting for it.
    done(true)
    bringUpToDate(call)
  }

  /// Tells CallKit what the engine has that CallKit doesn't, once CallKit is
  /// able to take it. Safe to call at any time.
  private func bringUpToDate(_ call: Entry) {
    guard call.reported, has(call) else { return }
    if call.outgoing {
      if (call.connecting || call.connected) && !call.toldConnecting {
        call.toldConnecting = true
        kit.reportOutgoingConnecting(call.uuid)
      }
      if call.connected && !call.toldConnected {
        call.toldConnected = true
        kit.reportOutgoingConnected(call.uuid)
      }
    } else if call.connected && !call.answered && !call.answerRequested {
      if !call.keepsQuiet || call.isResumed { requestAnswer(call) } else if !call.engineHeld { call.engineHeld = keepInEngine(call) }
    }
    guard call.up else { return }
    syncHold(call)
    liftHold(call)
    syncMute(call)
  }

  /// Answered in our own screen. CallKit has no way to report that: it has to
  /// be asked to answer, which also brings the audio session.
  private func requestAnswer(_ call: Entry) {
    call.answerRequested = true
    kit.request(.answer(call.uuid)) { [weak self] accepted in
      guard let self, !accepted, !call.answered, self.has(call) else { return }
      self.finish(call, .failed, endInEngine: true)
    }
  }

  private func syncHold(_ call: Entry) {
    let held = call.engineHeld
    if held == call.kitHeld {
      if !held { notJoining(call) }
      // Live on both sides: that tap has done its work.
      if !held, !call.leftHeld, call.holdEchoes.isEmpty { call.isResumed = false }
      return
    }
    if !held, !mayLift(call) { return leaveOnHold(call) }
    // Joined calls are both live, and count as that once CallKit has merged them. So
    // a held one that is on its way back isn't held there again, and one that is back
    // isn't resumed there before: that would hold the other. With a request under
    // way the resume has to follow it.
    if call.joining, held || (!mergeIsShown && call.holdEchoes.isEmpty) { return }
    call.isResumed = false
    call.kitHeld = held
    call.holdEchoes.append(held)
    kit.request(.hold(call.uuid, held)) { [weak self] accepted in
      guard !accepted, let echo = call.holdEchoes.firstIndex(of: held) else { return }
      call.holdEchoes.remove(at: echo)
      call.kitHeld = !held
      if !held { self?.notLifted(call) }
    }
  }

  private func syncMute(_ call: Entry) {
    guard engineMuted != call.kitMuted, !call.muteInDoubt else { return }
    let muted = engineMuted
    call.kitMuted = muted
    call.muteEchoes.append(muted)
    kit.request(.mute(call.uuid, muted)) { [weak self] accepted in
      guard !accepted, let echo = call.muteEchoes.lastIndex(of: muted) else { return }
      call.muteEchoes.remove(at: echo)
      call.kitMuted = !muted
      // Still shown as muted, so it has to be.
      guard let self, !muted, !self.engineMuted, self.has(call) else { return }
      self.setEngineMuted(true)
      self.calls.forEach(self.bringUpToDate)
    }
  }

  /// False when there is no engine or it refused.
  private func tell(_ command: (VpCallControlling) throws -> Void) -> Bool {
    guard let control else { return false }
    do {
      try command(control)
      return true
    } catch {
      return false
    }
  }

  /// Ends the engine's side: a ringing call is declined (486, this phone only),
  /// any other is hung up. The engine's `ended` for it is then ignored.
  private func endInEngine(_ call: Entry) {
    guard let callId = call.callId else { return }
    if call.awaitsStart {
      control?.startRefused(callId: callId)
      return
    }
    endInEngine(callId, ringing: !call.outgoing && !call.answered && !call.connected)
  }

  private func endInEngine(_ callId: String, ringing: Bool) {
    if ringing, tell({ try $0.decline(callId: callId) }) { return }
    _ = tell { try $0.hangUp(callId: callId) }
  }

  /// Stays in `calls`, off the screen, so the INVITE is declined when it comes:
  /// 486, for this phone only.
  private func declineLater(_ call: Entry) {
    tellHeld(call, .ended)
    call.intent = .decline
    // Only the push the user was shown: one taken for a repeat may be another
    // call's.
    if let pushId = call.pushId { Self.remember(pushId, in: &declinedPushes) }
    unmuteWhenIdle()
  }

  private func failHeldAnswer(_ call: Entry, _ why: String = "its call is over") {
    guard let answer = call.heldAnswer else { return }
    log?("held answer dropped: \(why), \(sincePush(call)), and no INVITE came")
    call.heldAnswer = nil
    answer(false)
  }

  /// The call is over: tells CallKit, now or as soon as it has the report.
  private func finish(_ call: Entry, _ reason: CallKitEndReason, endInEngine: Bool = false) {
    guard has(call) else { return }
    failHeldAnswer(call)
    tellHeld(call, reason == .remoteEnded ? .cancelled : .failed)
    if call.reported {
      kit.reportEnded(call.uuid, reason)
    } else {
      call.endReason = reason
    }
    remove(call, endInEngine: endInEngine)
  }

  /// Out of the list first, so what the engine reports while it ends the call
  /// changes nothing.
  private func remove(_ call: Entry, endInEngine end: Bool = false) {
    tellHeld(call, .failed)
    cancelTimers(call)
    calls.removeAll { $0 === call }
    // One call is no group.
    for other in calls where other.staysGrouped == call.uuid { other.staysGrouped = nil }
    if let callId = call.callId, mergedCalls.contains(callId) {
      mergeIsOver()
    }
    // Its own push may still be on its way.
    if let pushId = call.invitePushId { rememberEnded(pushId) }
    if end { endInEngine(call) }
    // Like the phone's own calls, the next one starts unmuted. Only once this
    // one has ended, so a muted caller is never heard for a moment.
    unmuteWhenIdle()
  }

  /// One the user declined before its INVITE is off the screen.
  public var hasCalls: Bool { calls.contains { $0.intent != .decline } }

  /// Whether one of these calls, as iOS lists them, isn't ours. One of ours that has
  /// just ended may still be there.
  public func hasOther(than all: [UUID]) -> Bool { all.contains { !ourIds.contains($0) } }

  private func newId() -> UUID {
    let id = makeId()
    ourIds.insert(id)
    return id
  }

  private func unmuteWhenIdle() {
    // The engine may have one more: a call waiting for the registration.
    if engineMuted, !hasCalls, control?.hasLiveCall != true { setEngineMuted(false) }
  }

  // ---- calls from Recents, Siri and cars

  private final class SystemCall {
    let number: String
    let done: (SystemCallOutcome) -> Void
    var waited: TimeInterval = 0
    var cancel: (() -> Void)?
    init(_ number: String, _ done: @escaping (SystemCallOutcome) -> Void) {
      self.number = number
      self.done = done
    }
  }

  /// A call the phone asks us to place (INStartCallIntent). The emergency rule
  /// comes before everything else, the engine and CallKit included. If the app
  /// was started for this call, the account may not be loaded yet, so it waits
  /// a little for that.
  public func startFromSystem(_ handle: String?, _ done: @escaping (SystemCallOutcome) -> Void) {
    let raw = CallCoordinatorHandle(handle ?? "")
    for form in raw.forms {
      if let emergency = emergencyNumber(form) {
        // First: nothing of ours may be dialled while the user is on that call.
        cancelWaitingCall()
        return done(.useDialler(emergencyNumber: emergency))
      }
    }
    guard let number = raw.number else { return done(.notANumber) }
    dropSystemCall()
    let call = SystemCall(number, done)
    systemCall = call
    place(call)
  }

  /// The user goes to the phone's dialler for an emergency number, from our own
  /// screen or one of iOS's. A call from the phone still waiting for the engine is
  /// dropped. So is one answered before its INVITE: it could connect up to ten
  /// seconds later. The engine does the same for an answer that waits there.
  public func cancelWaitingCall() {
    diallerOpened = clock.uptime()
    // A resume from before it no longer counts.
    for call in calls where call.up || call.connected { (call.keepsQuiet, call.isResumed) = (true, false) }
    // On its way back for a merge that CallKit has yet to perform.
    calls.filter(\.joining).forEach(bringUpToDate)
    dropSystemCall()
    for call in calls where call.callId == nil && call.intent == .answer {
      failHeldAnswer(call, "dropped on this phone")
      declineLater(call)
      // For a report still on its way as well.
      if call.reported { kit.reportEnded(call.uuid, .failed) } else { call.endReason = .failed }
    }
  }

  private func dropSystemCall() {
    guard let earlier = systemCall else { return }
    systemCall = nil
    earlier.cancel?()
    earlier.done(.failed(.notRegistered))
  }

  private func place(_ call: SystemCall) {
    let outcome: SystemCallOutcome
    do {
      guard let control else { throw VpEngineError.notRegistered }
      let callId = try control.placeCall(number: call.number, callerId: nil)
      systemCall = nil
      // CallKit may still refuse it, and then the user is told.
      return control.whenSent(callId: callId) { error in
        call.done(error.map { .failed($0) } ?? .placed(callId: callId))
      }
    } catch VpEngineError.notRegistered where call.waited < Self.systemCallTimeout {
      if call.waited == 0 { control?.wakeForPush(pushId: nil) }
      call.waited += Self.systemCallRetry
      call.cancel = scheduler.after(Self.systemCallRetry) { [weak self, weak call] in
        guard let self, let call, self.systemCall === call else { return }
        self.place(call)
      }
      return
    } catch VpEngineError.emergencyUseDialler {
      // The engine's own check: the same rule, so never expected here.
      outcome = .useDialler(emergencyNumber: call.number)
    } catch {
      outcome = .failed(error as? VpEngineError ?? .invalidState("call failed"))
    }
    systemCall = nil
    call.done(outcome)
  }
}
