import XCTest

@testable import VpCore

/// Time that only moves when a test says so.
@MainActor final class EngineTestClock: VpScheduling {
  private(set) var now = Date(timeIntervalSince1970: 1_800_000_000)
  private var tasks: [(id: Int, at: Date, work: @MainActor () -> Void)] = []
  private var next = 0
  var pending: Int { tasks.count }
  /// The app is suspended: time passes and nothing runs.
  var suspended = false

  func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
    let id = next
    next += 1
    tasks.append((id, now.addingTimeInterval(seconds), work))
    return { [weak self] in self?.tasks.removeAll { $0.id == id } }
  }

  func advance(_ seconds: TimeInterval) {
    let end = now.addingTimeInterval(seconds)
    while !suspended, let due = tasks.filter({ $0.at <= end }).min(by: { ($0.at, $0.id) < ($1.at, $1.id) }) {
      tasks.removeAll { $0.id == due.id }
      now = max(now, due.at)
      due.work()
    }
    now = end
  }
}

struct EngineRefused: Error {}

/// The conference liblinphone mixes for a merge.
@MainActor final class EngineFakeConference { var isIn = true }

@MainActor final class EngineFakeLeg: EngineCallLeg {
  var state: LpCallState
  let isIncoming: Bool
  var remoteUser: String? = "+61355501234"
  var remoteName: String? = "Mia Chen"
  var encryption = MediaSecurity.Encryption.srtp
  var srtpSuite: String? = EngineSrtp.suites
  var audioCodec: String? = "opus"
  var ending = EngineCallEnding()
  var headers: [String: String] = [:]
  var sipCallId: String?
  var refuses: Set<String> = []
  private(set) var did: [String] = []

  init(incoming: Bool) {
    isIncoming = incoming
    state = incoming ? .incomingReceived : .outgoingInit
  }

  /// Someone else for each leg, whatever number it shows. The Contact is the same,
  /// as the platform sends it.
  var party = EngineMergeParty(
    user: UUID().uuidString, host: "democo.sip.example.com", contact: "mod_sofia@192.0.2.10:5061")

  func forget() { did = [] }
  private func act(_ what: String) throws {
    did.append(what)
    if refuses.contains(String(what.prefix { $0 != " " })) { throw EngineRefused() }
  }

  var remoteUri: String? { remoteUser.map { "sip:\($0)@democo.sip.example.com" } }
  var followedRedirect = false
  private(set) var refusing: [Bool] = []
  private(set) var disarmed = 0
  func refuseRedirects(_ on: Bool) { if refusing.last != on { refusing.append(on) } }
  func disarm() { disarmed += 1 }

  func remoteHeader(_ name: String) -> String? { headers[name] }
  func accept() throws { try act("accept") }
  func declineBusy() throws { try act("486") }
  func declineUnavailable() throws { try act("480") }
  private(set) var isHushed = false
  func hush() { isHushed = true }
  func redirect(to uri: String) throws { try act("302 \(uri)") }
  func terminate() throws { try act("terminate") }
  var conference: EngineFakeConference?
  var merged: EngineMergeState { conference.map { $0.isIn ? .joined : .left } ?? .none }
  /// As liblinphone refuses it for a merged call.
  func pause() throws {
    try act("pause")
    if conference != nil { throw EngineRefused() }
    try move(to: .pausing, from: [.streamsRunning, .pausedByRemote])
  }
  func resume() throws {
    try act("resume")
    try move(to: .resuming, from: [.paused])
  }
  private(set) var microphoneMuted = false
  func muteMicrophone(_ on: Bool) { microphoneMuted = on }
  func restoreSound() throws {
    try act("restoreSound")
    try move(to: .updating, from: [.streamsRunning, .pausedByRemote])
  }
  /// Set, it changes state as liblinphone does, inside the command, and refuses
  /// what liblinphone would.
  var onState: ((LpCallState) -> Void)?
  private func move(to next: LpCallState, from allowed: Set<LpCallState>) throws {
    guard let onState else { return }
    guard allowed.contains(state) else { throw EngineRefused() }
    state = next
    onState(next)
  }
  private func dialogIsFree() throws {
    if onState != nil, EngineHoldPlan.isBusy(state) { throw EngineRefused() }
  }
  /// Set, tones behave as liblinphone's do.
  var tones: EngineTestTones?
  func sendDtmf(_ digit: Character) throws {
    try act("dtmf \(digit)")
    tones?.send(digit)
  }
  var packetsSent: UInt64? { tones?.sent }
  func transfer(to uri: String) throws {
    try act("refer \(uri)")
    try dialogIsFree()
  }
  func transfer(to other: any EngineCallLeg) throws {
    try act("replaces")
    try dialogIsFree()
  }
}

@MainActor final class EngineFakeHost: EngineCallHost {
  var isRunning = true
  var domain: String? = "democo.sip.example.com"
  var isRegistered = true
  var microphoneGranted = true
  var isSrtpOnly = true
  var signallingIsTls = true
  var isMuted = false
  var registrationMayCome = false

  var invites: [String] = []
  var callerIds: [String?] = []
  var onInvite: () -> EngineFakeLeg? = { EngineFakeLeg(incoming: false) }
  var mergeRefused = false
  var terminateAllRefused = false
  var events: [EngineCallSnapshot] = []
  var logs: [String] = []
  /// In the order they happened, CallKit's side included.
  var order: [String] = []

  func callWaiting() { order.append("callWaiting") }
  func answerNeededMicrophone() { order.append("answerNeededMicrophone") }
  func invite(_ uri: String, callerId: EngineCallerId?) throws -> (any EngineCallLeg)? {
    invites.append(uri)
    callerIds.append(callerId?.value)
    return onInvite()
  }
  func prepareAudio() { order.append("prepareAudio") }
  var isAudioActive = false
  func sayAudioClosed() { order.append("sayAudioClosed") }
  /// In the order they went in.
  private(set) var mixed: [EngineFakeLeg] = []
  func merge(_ a: any EngineCallLeg, _ b: any EngineCallLeg) throws {
    order.append("merge")
    mixed = [a, b].compactMap { $0 as? EngineFakeLeg }
    if mergeRefused { throw EngineRefused() }
    let conference = EngineFakeConference()
    for leg in [a, b] { (leg as? EngineFakeLeg)?.conference = conference }
  }
  var isOnSpeaker = false
  var sound: EngineSound? { EngineSound(onSpeaker: isOnSpeaker) }
  func speakerAgain() { order.append("speakerAgain") }
  var rejoinRefused = false
  func leaveMerge(_ leg: any EngineCallLeg) throws {
    order.append("leaveMerge")
    (leg as? EngineFakeLeg)?.conference?.isIn = false
  }
  func rejoinMerge(_ leg: any EngineCallLeg) throws {
    order.append("rejoinMerge")
    if rejoinRefused { throw EngineRefused() }
    (leg as? EngineFakeLeg)?.conference?.isIn = true
  }
  var severalLines = false
  var linesAsked: [EngineLineCalled] = []
  func hasOtherLines(than line: EngineLineCalled) -> Bool {
    linesAsked.append(line)
    return severalLines
  }
  var contacts: [String: String] = [:]
  func contactName(for number: String) -> String? { contacts[number] }
  var failures: [String] = []
  func commandFailed(callId: String, _ command: EngineCommand, reason: String?) {
    failures.append(["\(callId) \(command)", reason].compactMap { $0 }.joined(separator: " "))
  }
  func terminateAll() throws {
    order.append("terminateAll")
    if terminateAllRefused { throw EngineRefused() }
  }
  func callArrived() { order.append("callArrived") }
  /// Whether a call was up each time the connection was told to look.
  var changes: [Bool] = []
  weak var calls: EngineCalls?
  func callsChanged() { changes.append(calls?.hasLiveCall ?? false) }
  var onMuted: ((Bool) -> Void)?
  func mutedChanged(_ muted: Bool) {
    order.append("muted \(muted)")
    onMuted?(muted)
  }
  func merging(callIdA: String, callIdB: String) { order.append("merging \(callIdA) \(callIdB)") }
  func emit(_ call: EngineCallSnapshot) {
    events.append(call)
    order.append("emit \(call.state)")
  }
  func log(_ message: String, level: String) { logs.append("\(level) \(message)") }
}

@MainActor final class EngineFakeCallKit: VpCallReporting {
  var told: [String] = []
  var onInvite: ((String) -> Void)?
  weak var host: EngineFakeHost?

  private func say(_ s: String) {
    told.append(s)
    host?.order.append("callkit \(s)")
  }
  var pushIds: [String?] = []
  var callers: [VpCallerDisplay] = []
  func incomingInvite(callId: String, caller: VpCallerDisplay, pushId: String?) {
    pushIds.append(pushId)
    incomingInvite(callId: callId, caller: caller)
  }
  func incomingInvite(callId: String, caller: VpCallerDisplay) {
    callers.append(caller)
    say("incoming \(callId) \(caller.number) \(caller.name ?? "-")")
    onInvite?(callId)
  }
  /// Accepts every call at once, unless `accepts` is off: then a test answers.
  weak var calls: EngineCalls?
  var accepts = true
  func outgoingStarted(callId: String, number: String) {
    say("outgoing \(callId) \(number)")
    if accepts { try? calls?.startCall(callId) }
  }
  func outgoingConnecting(callId: String) { say("connecting \(callId)") }
  func connected(callId: String) { say("connected \(callId)") }
  func updated(callId: String, caller: VpCallerDisplay) {
    say("updated \(callId) \(caller.number) \(caller.name ?? "-")")
  }
  func held(callId: String, held: Bool) { say("held \(callId) \(held)") }
  func ended(callId: String, reason: VpEndReason) { say("ended \(callId) \(reason)") }
  func mergeFailed(callIdA: String, callIdB: String) { say("merge failed \(callIdA) \(callIdB)") }
  func resuming(callId: String) {}
  func stayedOnHold(callId: String) { say("still held \(callId)") }
  var hasCalls = false
}
