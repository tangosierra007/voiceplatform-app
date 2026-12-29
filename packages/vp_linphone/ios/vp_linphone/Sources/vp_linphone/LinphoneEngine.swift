import AVFAudio
import Contacts
import Foundation
import UIKit
import VpCore
import linphonesw

/// What the Flutter side hears from the engine.
@MainActor protocol EngineListener: AnyObject {
  func onRegistration(_ event: EngineRegistrationEvent)
  func onCall(_ call: EngineCallSnapshot)
  func onAudio(_ audio: EngineAudioState)
  func onInputLevel(_ dbm0: Double)
  func onCallQuality(_ quality: EngineCallQuality)
  func onNotice(_ notice: EngineNotice)
  func onUiRequest(_ request: EngineUiRequest)
  /// A call answered on the system's screen was lost: the microphone is off.
  /// `takeMicrophoneRequest` still answers true until the app has taken it.
  func onMicrophoneNeeded()
  /// A hold, resume, transfer or merge that had begun has failed. The call's
  /// state is right already.
  /// `reason` is one of `EngineMergeRule`'s, or nil.
  func onCommandFailed(callId: String, _ command: EngineCommand, reason: String?)
}

extension EngineListener {
  func onMicrophoneNeeded() {}
  func onCommandFailed(callId: String, _ command: EngineCommand, reason: String?) {}
}

/// What CallKit's side needs to know beyond `VpCallReporting`.
@MainActor protocol EngineCallKitHooks: AnyObject {
  func engineStarted()
  /// `restarting`: a new Core comes at once, so a pushed call can still get its
  /// INVITE.
  func engineStopped(restarting: Bool)
  func pushCannotConnect()
  func muteChanged(_ muted: Bool)
  func merged(callIdA: String, callIdB: String)
}

/// liblinphone's RTCP figures for one call (MOS hooks for v1.x).
struct EngineCallQuality {
  let callId: String
  /// 0 to 5; nil until liblinphone has an estimate.
  let quality: Double?
  let jitterMs: Double
  let localLossPercent: Double
  let remoteLossPercent: Double
  let roundTripMs: Double
}

/// The one liblinphone Core of the app, on the main thread, where liblinphone
/// iterates and calls back.
///
/// The rules are in VpCore: `EngineCalls` for the calls, `EngineLink` for when
/// the connection is open on a phone that suspends the app, `EngineRegistration`
/// for what the app is told. This class owns the Core and the account, and
/// translates.
///
/// Credentials: the password is handed to liblinphone's in-memory AuthInfo, to
/// the log scrubber and to `CredentialStore` (the keychain). The Core's config
/// has no file; the password is never logged and never in an event.
@MainActor final class LinphoneEngine {
  static let shared = LinphoneEngine()

  static let userAgent = "VoicePlatform-app"
  static let version = "0.1.0"
  private static let levelInterval: TimeInterval = 0.05
  private static let silenceDbm0 = -130.0
  private static let qualityEveryTicks = 40  // 2 s at 50 ms
  private static let unsentTokenKey = "vp_linphone.push_token_unsent"
  private static let exitTurn: useconds_t = 10_000

  /// CallKit's side. It is held here: nothing else keeps it while calls run.
  var reporting: (any VpCallReporting & EngineCallKitHooks)? {
    didSet { calls.reporting = reporting }
  }

  let inbox = EngineInbox(memory: InboxMemory())
  let callLog: CallLogFile

  private let scrubber: LogScrubber
  private let store = CredentialStore()
  private let scheduler = EngineScheduler()
  private let routes = AudioRoutes()
  private let dialOnly = EngineDialOnly(Bundle.main.object(forInfoDictionaryKey: "VPDialOnly") as? String)
  private lazy var calls = EngineCalls(host: self, scheduler: scheduler, dialOnly: dialOnly)
  private lazy var earlyClose = EngineEarlyClose(host: self, scheduler: scheduler)
  private let lines = EngineLines(memory: LinesMemory())
  private let backgroundRefresh = BackgroundRefresh()
  private lazy var refresh = EngineRefresh(host: self)
  private lazy var pushContact = EnginePushContact(host: self, scheduler: scheduler)
  private lazy var unregistering = EngineUnregister(scheduler: scheduler) { [weak self] in self?.dropAccount() }
  private lazy var link = EngineLink(
    host: self, scheduler: scheduler, inFront: UIApplication.shared.applicationState != .background)

  private struct WeakListener {
    weak var it: (any EngineListener)?
  }
  private var listeners: [WeakListener] = []

  private var core: Core?
  private var coreDelegate: CoreDelegate?
  private var logDelegate: LoggingServiceDelegate?
  /// Kept for as long as the app runs, or it crashes. Without it the wrapper makes
  /// and drops one for every message, on the thread that logs. Each one changes
  /// liblinphone's reference count and data list, which have no lock. When two
  /// threads log at once, as on a change of speaker, the count can reach 0 and the
  /// log service is freed while the audio thread is still using it.
  private var logging: LoggingService?
  /// The scrubbing and the file are too slow for the audio thread, which logs too.
  private let logLines: CallLogQueue
  private var account: Account?
  private var accountDomain: String?
  /// What the account was registered with, and when the edge last took it.
  private var running: EngineAccountRecord?
  private var registeredAt: Date?
  private var accountIdentity: String?
  /// The account's `pn-` parameters, also while the contact goes without them.
  private var contactPush: [AccountPlan.ContactUriParameter] = []
  /// `expiresSeconds` as the API served it.
  private var servedExpires: Int64 = 0
  /// Replaced by an account at another address, and un-REGISTERing.
  private var leaving: (account: Account, auth: AuthInfo?)?
  /// Kept while a call lives: `EngineCalls` knows a call by its leg object.
  private var legs: [OpaquePointer: LinphoneLeg] = [:]

  /// The bare UUID the current Core puts in `+sip.instance`. liblinphone reads
  /// it from the config's `[misc] uuid` once, when the Core starts, and sends
  /// `+sip.instance="<urn:uuid:...>"`. Nil until register() names one.
  private var coreInstance: String?
  private var lastInstance: String?

  /// From liblinphone's network callback; it has no getter in Swift. Nil until
  /// the Core has said anything.
  private var reachable: Bool?
  private var lastRegistration: EngineRegistrationEvent?
  private var lastAudio: EngineAudioState?
  /// The device in use when we left a merge.
  private var mergeRoute = EngineMergeRoute()
  private var cancelTick: (() -> Void)?
  private var ticks = 0
  private var audioWatch = EngineAudioWatch()
  private var backgroundTask = UIBackgroundTaskIdentifier.invalid

  private init() {
    scrubber = LogScrubber()
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    callLog = CallLogFile(
      directory: support.appendingPathComponent("vp_linphone", isDirectory: true), scrubber: scrubber)
    logLines = CallLogQueue(log: callLog)
    routes.onChange = { [weak self] in self?.emitAudio() }
    routes.log = { [weak self] in self?.log($0) }
    observeApp()
  }

  // MARK: Listeners

  func addListener(_ l: any EngineListener) {
    removeListener(l)
    listeners.append(WeakListener(it: l))
  }

  func removeListener(_ l: any EngineListener) { listeners.removeAll { $0.it == nil || $0.it === l } }

  private func tell(_ body: (any EngineListener) -> Void) {
    for l in listeners.compactMap(\.it) { body(l) }
  }

  /// Re-sends everything to a Flutter engine that attaches late (after a push wake).
  func syncState() {
    emit(currentRegistration)
    calls.sync()
    lastAudio = nil
    emitAudio()
  }

  // MARK: The app's life

  private func on(_ name: Notification.Name, _ body: @escaping @MainActor (LinphoneEngine) -> Void) {
    _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        if let self { body(self) }
      }
    }
  }

  private func observeApp() {
    on(UIApplication.didEnterBackgroundNotification) {
      $0.link.enteredBackground()
      $0.refresh.enteredBackground()
      $0.updateProximity()
    }
    on(UIApplication.willEnterForegroundNotification) { $0.enteredForeground() }
    // A first launch straight to the front posts only this one.
    on(UIApplication.didBecomeActiveNotification) { $0.enteredForeground() }
    // No queue: it must have run when iOS's call returns, as the process ends then.
    _ = NotificationCenter.default.addObserver(
      forName: UIApplication.willTerminateNotification, object: nil, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.appIsEnding() }
    }
  }

  private func enteredForeground() {
    link.enteredForeground()
    updateProximity()
  }

  /// Swiped away with a call up. Nothing is unregistered: the push contact stays,
  /// so the next call still rings. The Core isn't stopped either: that can take
  /// longer than the time there is, and nothing of it is on disk.
  private func appIsEnding() {
    guard let c = core, calls.hasLiveCall else { return }
    log("app is ending: ending every call")
    calls.endAll()
    let told = EngineExit.drain(
      now: { ProcessInfo.processInfo.systemUptime }, isDone: { !calls.hasLegs },
      turn: {
        c.iterate()
        usleep(Self.exitTurn)
      })
    log(told ? "far end told" : "far end may not have heard")
    logLines.drain()
  }

  /// Screen off at the ear. iOS leaves the property false on a device without
  /// the sensor.
  private func updateProximity() {
    let live = calls.liveStates
    // Without a call the audio session needn't be asked.
    UIDevice.current.isProximityMonitoringEnabled =
      !live.isEmpty && EngineProximity.isWanted(calls: live, route: routes.state.route, inFront: link.inFront)
  }

  // MARK: Renewing in the background

  /// Call it in `VpLinphonePlugin.startAtLaunch`: iOS takes the handler only
  /// before the app has finished launching.
  func startBackgroundRefresh() {
    let permitted = backgroundRefresh.register(
      run: { [weak self] done in
        guard let self else { return done(false) }
        self.log("background refresh")
        self.refresh.run(done)
      },
      expired: { [weak self] in self?.link.timeExpired() })
    if !permitted { log("background refresh not permitted by Info.plist", level: "ERROR") }
  }

  // MARK: Start and stop

  func start() throws {
    store.clearLeftover(unlocked: UIApplication.shared.isProtectedDataAvailable)
    if core != nil { return }
    // The stored device id, so the coming register() needn't restart the Core.
    if lastInstance == nil { lastInstance = storedAccount().flatMap { Rules.instanceUuid($0.instanceId) } }
    do {
      try startCore()
    } catch {
      log("engine start failed: \(type(of: error))")
      throw error as? VpEngineError ?? .invalidState("Engine could not start")
    }
  }

  func stop() {
    guard core != nil else { return }
    let hadAccount = account != nil
    stopCore(restarting: false)
    // So the app's next resume starts and registers again.
    if hadAccount { emit(EngineRegistrationEvent(.cleared)) }
  }

  /// Once per process, before the first Core: liblinphone writes no log files,
  /// and our scrubbed sink is its only listener.
  private func initLogging() {
    guard logDelegate == nil else { return }
    Factory.Instance.enableLogCollection(state: .Disabled)
    let logging = LoggingService.Instance
    self.logging = logging
    logging.domain = "vp_linphone"
    // Warning and above only: at Message level belle-sip dumps whole SIP
    // messages (with Authorization headers). The scrubber is the second line.
    logging.logLevel = .Warning
    let sink = logLines
    // From any thread, Apple's audio thread among them.
    let delegate = LoggingServiceDelegateStub(onLogMessageWritten: { _, _, level, message in
      let name = level.contains(.Fatal) ? "FATAL" : level.contains(.Error) ? "ERROR" : "WARNING"
      sink.hand(message, level: name)
    })
    logging.addDelegate(delegate: delegate)
    logDelegate = delegate
  }

  private func startCore() throws {
    if core != nil { return }
    initLogging()
    let factory = Factory.Instance
    // A config with no file: nothing (auth info included) is written to disk.
    let config = try factory.createConfigFromString(data: "")
    if let lastInstance { config.setString(section: "misc", key: "uuid", value: lastInstance) }
    // No database at all: this one is asked before any of them is opened
    // (CorePrivate::init). In the config, as `Core.databaseEnabled` is refused in
    // every state but one, with no error.
    config.setBool(section: "misc", key: "use_database", value: false)
    // And should it ever be on, none to open: "null" is liblinphone's own word for
    // that. The first is its main one, call history included; the others are what
    // older versions used.
    for key in ["uri", "call_logs_db_uri", "zrtp_secrets_db_uri", "friends_db_uri"] {
      config.setString(section: "storage", key: key, value: "null")
    }
    // Chat encryption has a database of its own, and chat is off.
    config.setBool(section: "lime", key: "enabled", value: false)
    // Otherwise the Core copies the SIP password into its config.
    config.setBool(section: "sip", key: "save_auth_info", value: false)
    let refreshAt = AccountPlan.refreshPercent
    config.setString(section: "sip", key: "refresh_window", value: "\(refreshAt)-\(refreshAt)")
    // Otherwise the Core places a call by itself for every REFER, one that the
    // user never asked for.
    config.setInt(section: "sip", key: "auto_accept_refer", value: 0)
    // Otherwise an INVITE that replaces a live call is answered by liblinphone
    // itself, with its own params: nobody asked the user, CallKit or `accept`.
    // Off, it rings like any other, and the old call ends when it is answered.
    config.setInt(section: "sip", key: "auto_answer_replacing_calls", value: 0)
    // Otherwise a second caller with the same number as a live call gets 486 from
    // liblinphone itself, and nobody is told: two people calling from one office
    // number, or two withheld ones.
    config.setInt(section: "sip", key: "reject_duplicated_calls", value: 0)
    let c = try factory.createCoreWithConfig(config: config, systemContext: nil)
    let delegate = makeCoreDelegate()
    reachable = nil
    do {
      try configure(c)
      c.addDelegate(delegate: delegate)
      try c.start()
      if !EngineHold.silence(LinphoneHoldSettings(c)) { log("hold music is still set", level: "ERROR") }
      if c.databaseEnabled { log("liblinphone's database is still on, with no file to open", level: "ERROR") }
    } catch {
      c.removeDelegate(delegate: delegate)
      c.stop()
      throw error
    }
    core = c
    coreDelegate = delegate
    coreInstance = lastInstance
    log("core started \(Core.getVersion)")
    if CallIdSetter.shared == nil { log("redirects can't be refused in advance", level: "ERROR") }
    // Offline at the start, liblinphone says nothing at all.
    _ = scheduler.after(2) { [weak self, weak c] in
      guard let self, let c, self.core === c, self.reachable == nil else { return }
      self.networkChanged(false)
    }
    link.engineStarted()
    reporting?.engineStarted()
    emitAudio()
  }

  private func stopCore(restarting: Bool) {
    guard let c = core else { return }
    stopTicking()
    if let coreDelegate { c.removeDelegate(delegate: coreDelegate) }
    refuseRinging(c)
    // Only what was answered is left, or is our own: BYE or CANCEL.
    try? c.terminateAllCalls()
    c.stop()
    core = nil
    coreDelegate = nil
    // The delegate is gone, so liblinphone reports no End: tell the app and
    // CallKit that every call has ended (sign-out, revoked).
    calls.engineStopped(restarting: restarting)
    updateProximity()
    legs.removeAll()
    account = nil
    accountDomain = nil
    accountIdentity = nil
    leaving = nil
    reachable = nil
    pushContact.accountGone()
    earlyClose.forget()
    routes.deactivated()
    callLog.callsEnded()
    clearSecrets()
    link.engineStopped()
    reporting?.engineStopped(restarting: restarting)
    unregistering.finish()
    log("core stopped")
  }

  /// 480, and the time for it to leave. liblinphone would end a ringing call with
  /// 603, which stops the user's other phones as well.
  private func refuseRinging(_ c: Core) {
    calls.refuseRinging()
    if calls.refusalsAreOut { return }
    let out = EngineExit.drain(
      limit: EngineExit.refusalLimit, now: { ProcessInfo.processInfo.systemUptime }, isDone: { calls.refusalsAreOut },
      turn: {
        c.iterate()
        usleep(Self.exitTurn)
      })
    log(out ? "ringing calls refused" : "ringing calls refused, no answer to it yet")
  }

  private func configure(_ c: Core) throws {
    c.setUserAgent(name: Self.userAgent, version: Self.version)
    // Client TLS only: no UDP or TCP listener, a random local TLS port.
    guard let t = c.transports else { throw VpEngineError.invalidState("No SIP transports") }
    t.udpPort = 0
    t.tcpPort = 0
    t.dtlsPort = 0
    t.tlsPort = -1
    try c.setTransports(newValue: t)
    c.verifyServerCertificates(yesno: true)
    c.verifyServerCn(yesno: true)
    try trustTestCa(c)
    // APP13: SRTP (SDES) on every call, mandatory: RTP/SAVP only in the SDP, and
    // liblinphone answers 488 to an offer without crypto. No SRTP in the build
    // means no engine, never plain RTP.
    guard c.mediaEncryptionSupported(menc: .SRTP) else {
      throw VpEngineError.invalidState("SRTP is not available in this build")
    }
    try c.setMediaencryption(newValue: .SRTP)
    c.mediaEncryptionMandatory = true
    c.srtpCryptoSuites = EngineSrtp.suites
    // On, liblinphone may put RTP/AVP on the m-line and offer SRTP only as an
    // alternative.
    c.capabilityNegociationEnabled = false
    log("media encryption \(c.mediaEncryption), mandatory \(c.isMediaEncryptionMandatory), \(c.srtpCryptoSuites)")
    c.videoCaptureEnabled = false
    c.videoDisplayEnabled = false
    // RFC 4733 telephone-event, never SIP INFO.
    c.useRfc2833ForDtmf = true
    c.useInfoForDtmf = false
    // No liblinphone push handling: PushKit is ours, and so are the RFC 8599
    // parameters.
    c.pushNotificationEnabled = false
    c.disableChat(denyReason: .NotImplemented)
    // The platform's no-answer timer decides when ringing stops.
    c.incTimeout = 600
    // CallKit rings, and opens the audio session.
    c.disableCallRinging(yesno: true)
    c.callkitEnabled = true
    c.keepAliveEnabled = true
    c.autoIterateEnabled = true
    applyCodecOrder(c)
  }

  /// G8: a debug build given the test stack's CA (`VP_TEST_CA_B64`, which
  /// tool/ios/debug_info_plist.sh puts in its Info.plist) trusts it as well as
  /// the bundled roots. Other builds have neither the key nor this code.
  private func trustTestCa(_ c: Core) throws {
    #if DEBUG
    let testCa = Bundle.main.object(forInfoDictionaryKey: "VPTestCa") as? String
    let bundled = c.rootCa.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
    guard let data = try EngineBuild.rootCaData(debug: true, testCa: testCa, bundled: bundled) else { return }
    c.rootCaData = data
    log("debug build: test stack CA trusted for SIP TLS")
    #endif
  }

  private func applyCodecOrder(_ c: Core) {
    c.audioPayloadTypes = EngineCodecs.apply(to: c.audioPayloadTypes.map(LinphoneCodec.init)).map(\.type)
    // The Core's own list, afresh: it is what the next INVITE offers.
    let now = c.audioPayloadTypes.map(LinphoneCodec.init)
    log("audio codecs \(EngineCodecs.summary(of: now))")
    let unwanted = EngineCodecs.unwanted(in: now)
    if !unwanted.isEmpty { log("codecs that stayed on: \(EngineCodecs.summary(of: unwanted))", level: "ERROR") }
  }

  /// liblinphone calls back from its iterate, which runs on the main thread.
  private func makeCoreDelegate() -> CoreDelegate {
    CoreDelegateStub(
      onCallStateChanged: { [weak self] _, call, state, _ in
        Self.onMain { self?.callChanged(call, state) }
      },
      onTransferStateChanged: { [weak self] _, call, state in
        Self.onMain {
          guard let self, let leg = call.getCobject.flatMap({ self.legs[$0] }) else { return }
          self.calls.transferChanged(leg, LpCallState(linphone: state.rawValue))
        }
      },
      onNetworkReachable: { [weak self] _, reachable in
        Self.onMain { self?.networkChanged(reachable) }
      },
      onFirstCallStarted: { [weak self] _ in
        Self.onMain {
          self?.callLog.callStarted()
          self?.startTicking()
        }
      },
      onLastCallEnded: { [weak self] _ in
        Self.onMain {
          self?.callLog.callsEnded()
          self?.stopTicking()
        }
      },
      onAudioDevicesListUpdated: { [weak self] _ in
        Self.onMain { self?.emitAudio() }
      },
      onAccountRegistrationStateChanged: { [weak self] _, account, state, _ in
        Self.onMain { self?.registrationChanged(account, state) }
      })
  }

  private nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(body)
    } else {
      DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }
  }

  // MARK: Registration

  /// Somebody is signed in on this phone, or may be: before the first unlock
  /// the account can't be read.
  var hasStoredAccount: Bool {
    do { return try store.load() != nil } catch { return true }
  }

  /// `urn:uuid:<device id>` of who is signed in here; nil when nobody is, or
  /// when the account can't be read yet.
  var signedInInstance: String? {
    if let stored = try? store.load() { return stored.instanceId }
    // Registered, though the keychain wouldn't keep it.
    return account == nil ? nil : coreInstance.map { "urn:uuid:\($0)" }
  }

  private func storedAccount() -> EngineAccountRecord? {
    do {
      return try store.load()
    } catch {
      log("stored account can't be read: \((error as? CredentialStore.Failure)?.status ?? 0)")
      return nil
    }
  }

  /// Every `POST /devices/me/sip-credentials` rotates the password, so the
  /// account is kept for push wakes first, whatever the register itself does.
  func register(_ record: EngineAccountRecord) throws {
    calls.refuseNewCalls(false)
    if keepsRunning(record) {
      log("register: the account that runs already, kept as it is")
      // What Dart waits for after a register.
      return emit(currentRegistration)
    }
    link.accountGiven()
    try AccountPlan.keepThenRegister(
      keep: { try store.save(record) },
      onKeepFailed: { log("account not kept for push wakes: \(($0 as? CredentialStore.Failure)?.status ?? 0)") },
      register: { try registerNow(record) })
  }

  /// The app has no new credentials, as the platform's API gives no answer. Only
  /// with the account of the device that is signed in: one that a sign-out
  /// couldn't remove is another person's.
  func useStored(deviceId: String) -> Bool {
    guard let record = storedAccount(), let kept = Rules.instanceUuid(record.instanceId),
      kept.lowercased() == deviceId.lowercased()
    else { return false }
    log("no answer from the platform: the stored account is used")
    return link.useStored()
  }

  private func keepsRunning(_ given: EngineAccountRecord) -> Bool {
    EngineRegistration.keeps(
      running: running, given: given, state: registrationState, ago: registeredAt.map { Date().timeIntervalSince($0) },
      forPush: link.wakeInProgress,
      isUsable: link.isOpen && reachable != false && !link.isRefused && !unregistering.isWaiting
        && pushContact.state != .refused)
  }

  private func registerNow(_ given: EngineAccountRecord) throws {
    let r = dialOnly.isOn ? given.withoutPush() : given
    // After a sign-out the log stays shut until an account registers.
    callLog.open()
    guard core != nil else { throw VpEngineError.invalidState("Engine not started") }
    let plan = try AccountPlan(
      authUsername: r.authUsername, sipDomain: r.domain, outboundProxy: r.outboundProxy, displayName: r.displayName,
      pushProvider: r.pushProvider, pushPrid: r.pushPrid, pushParam: r.pushParam)
    guard let uuid = Rules.instanceUuid(r.instanceId) else {
      throw VpEngineError.invalidState("instanceId must be urn:uuid:<uuid>")
    }
    lastInstance = uuid
    if uuid != coreInstance {
      // liblinphone takes the instance only when a Core starts, so a new device
      // id means a new Core (no call can be in progress).
      if calls.hasDialledCall { throw VpEngineError.invalidState("Calls in progress") }
      stopCore(restarting: true)
      try startCore()
      log("core restarted for a new instance id")
    }
    guard let c = core else { throw VpEngineError.invalidState("Engine not started") }
    if EngineRegistration.mustLeave(old: accountIdentity, new: plan.identity) { leaveAccount() } else { replaceAccount() }
    scrubber.addSecret(r.password)
    scrubber.addSecret(r.pushPrid)
    // False for a while after a 555, whoever signs in.
    let withPush = pushContact.registering(wantsPush: !plan.contactUriParameters.isEmpty)
    let expires = AccountPlan.expires(Int64(r.expiresSeconds), withPush: withPush)
    do {
      let params = try c.createAccountParams()
      try plan.apply(to: LinphoneAccountParams(params))
      if !withPush { params.clearContactUriParameters() }
      params.registerEnabled = true
      params.expires = expires
      params.publishEnabled = false
      params.pushNotificationAllowed = false
      params.remotePushNotificationAllowed = false
      // Stopping the engine must keep the push contact.
      params.unregisterAtStopEnabled = false

      let auth = try Factory.Instance.createAuthInfo(
        username: r.authUsername, userid: nil, passwd: r.password, ha1: nil, realm: nil, domain: r.domain)
      c.addAuthInfo(info: auth)
      let acc = try c.createAccount(params: params)
      // Before it is added: adding calls back.
      account = acc
      accountDomain = r.domain
      accountIdentity = plan.identity
      contactPush = plan.contactUriParameters
      servedExpires = Int64(r.expiresSeconds)
      try c.addAccount(account: acc)
      c.defaultAccount = acc
    } catch {
      dropAccount()
      throw error as? VpEngineError ?? .invalidState("liblinphone refused the account")
    }
    (running, registeredAt) = (given, nil)
    log("register \(withPush ? "with" : "without") push params, expires \(expires)")
    link.use()
  }

  /// New push params on the live account: a re-REGISTER, calls untouched.
  func updatePush(provider: String, prid: String, param: String) throws {
    guard account != nil else { throw VpEngineError.notRegistered }
    try applyPush(provider: provider, prid: prid, param: param)
    if var r = storedAccount() {
      (r.pushProvider, r.pushPrid, r.pushParam) = (provider, prid, param)
      do { try store.save(r) } catch { log("new push params not kept") }
    }
  }

  private func applyPush(provider: String, prid: String, param: String) throws {
    scrubber.addSecret(prid)
    if dialOnly.isOn { return }
    let parameters = try AccountPlan.pushParameters(provider: provider, prid: prid, param: param)
    guard account != nil else { throw VpEngineError.notRegistered }
    contactPush = parameters
    running?.pushProvider = provider
    running?.pushPrid = prid
    running?.pushParam = param
    registeredAt = nil
    setContact(withPush: pushContact.registering(wantsPush: !parameters.isEmpty))
    link.use()
    log("push params updated")
  }

  /// PushKit gave a token, perhaps with no Flutter running: the stored account
  /// and the SIP contact get it now, and the app sends it to the API when it
  /// next runs (`pushTokenUnsent`).
  func voipTokenChanged(_ token: String) {
    scrubber.addSecret(token)
    guard let r = storedAccount()?.withPushToken(token) else { return }
    do { try store.save(r) } catch { log("new push token not kept") }
    UserDefaults.standard.set(true, forKey: Self.unsentTokenKey)
    if account != nil, let provider = r.pushProvider, let param = r.pushParam {
      try? applyPush(provider: provider, prid: token, param: param)
    }
  }

  var pushTokenUnsent: Bool { UserDefaults.standard.bool(forKey: Self.unsentTokenKey) }
  func markPushTokenSent() { UserDefaults.standard.removeObject(forKey: Self.unsentTokenKey) }

  /// The app's sign-out asks for this first, ahead of its `unregister`: with the
  /// stored account a push would make a signed-out phone ring.
  func forgetStoredAccount() -> Bool { store.clear() }

  func unregister(_ done: @escaping () -> Void) {
    calls.refuseRinging()
    forgetLocalData()
    guard let acc = account else {
      clearSecrets()
      return done()
    }
    guard isRegistered || acc.state == .Progress, let params = acc.params?.clone() else {
      dropAccount()
      emit(EngineRegistrationEvent(.cleared))
      return done()
    }
    guard unregistering.wait(done) else { return }
    pushContact.accountGone()
    link.use()
    params.registerEnabled = false
    acc.params = params
    // It goes out on liblinphone's next turn, and until then nothing sets None.
    unregistering.sent()
  }

  /// Every sign-out path (the app's unregister, `signed_out`): what the engine
  /// keeps on the phone goes. The next account's register opens an empty log.
  private func forgetLocalData() {
    if !store.clear() { log("stored account could not be removed") }
    inbox.clear()
    calls.cancelWaiting()
    lines.clear()
    refresh.signedOut()
    markPushTokenSent()
    callLog.clear()
  }

  /// The next account has the same address: nothing is sent for this one
  /// (`EngineRegistration.mustLeave`). liblinphone un-REGISTERs an account it
  /// removes unless its registering is off.
  private func replaceAccount() {
    if let acc = account, let params = acc.params?.clone() {
      account = nil
      params.registerEnabled = false
      acc.params = params
      core?.removeAccount(account: acc)
    }
    dropAccount()
  }

  /// The next account has another address: this one un-REGISTERs, and its
  /// password stays in the Core until it has, as the platform asks for it again.
  private func leaveAccount() {
    guard let c = core, let acc = account else { return dropAccount() }
    finishLeaving()
    // The Core's own copy: the only one it has.
    let auth = c.authInfoList.first
    account = nil
    running = nil
    accountDomain = nil
    accountIdentity = nil
    leaving = (acc, auth)
    pushContact.accountGone()
    c.removeAccount(account: acc)
    _ = scheduler.after(EngineUnregister.limit) { [weak self] in
      if let self, self.leaving?.account.getCobject == acc.getCobject { self.finishLeaving() }
    }
    log("another account: un-registering the one before it")
  }

  private func finishLeaving() {
    if let auth = leaving?.auth { core?.removeAuthInfo(info: auth) }
    leaving = nil
  }

  /// Forgets the account and its password (liblinphone's copy and ours).
  private func dropAccount() {
    let acc = account
    account = nil
    running = nil
    accountDomain = nil
    accountIdentity = nil
    leaving = nil
    pushContact.accountGone()
    if let c = core {
      if let acc { c.removeAccount(account: acc) }
      // All of them, not ours by name: addAuthInfo keeps a copy of what it is
      // given, so the Core doesn't know our object.
      c.clearAllAuthInfo()
      if !c.authInfoList.isEmpty { log("the SIP password is still in the Core", level: "ERROR") }
    }
    clearSecrets()
  }

  /// Once every line that may hold one has been scrubbed of it.
  private func clearSecrets() { logLines.drain { scrubber.clearSecrets() } }

  private func registrationChanged(_ acc: Account, _ state: RegistrationState) {
    let lp = LpRegistrationState(linphone: state.rawValue)
    if let old = leaving, acc.getCobject == old.account.getCobject, lp == .cleared || lp == .failed || lp == .none {
      // Not from inside its own callback.
      _ = scheduler.after(0) { [weak self] in
        if let self, self.leaving?.account.getCobject == old.account.getCobject { self.finishLeaving() }
      }
    }
    guard let current = account, acc.getCobject == current.getCobject else { return }
    log("registration \(lp)")
    let info = acc.errorInfo
    let event = EngineRegistration.event(
      lp, code: info?.protocolCode ?? 0, reason: LpReason(linphone: acc.error.rawValue), phrase: info?.phrase,
      linkOpen: link.isOpen)
    let canRetry = EngineRegistration.canRetry(event?.failure)
    // Not the answer to an un-REGISTER: that one is over, whatever it was.
    if !unregistering.isWaiting, pushContact.changed(lp, code: info?.protocolCode ?? 0, canRetry: canRetry) { return }
    if let event, !pushContact.hides(event, last: lastRegistration) { emit(event) }
    if lp == .ok { registeredAt = Date() }
    if lp == .ok { refresh.registered(renewIn: pushContact.renewIn(expires: acc.params?.expires ?? 0), inFront: link.inFront) }
    link.registrationChanged(lp, canRetry: canRetry)
    calls.registrationChanged(lp, canRetry: canRetry)
    if lp == .ok { reporting?.registered() }
    unregistering.changed(lp)
  }

  private func networkChanged(_ up: Bool) {
    reachable = up
    // Closed by us, in the background: not a lost network.
    guard link.isOpen else { return }
    log("network reachable \(up)")
    link.networkChanged(up)
    // FU47: liblinphone says nothing of the account when the network goes, so
    // the app would show it as registered.
    emit(currentRegistration)
  }

  private var currentRegistration: EngineRegistrationEvent {
    EngineRegistration.current(
      hasAccount: account != nil, state: registrationState, reachable: reachable ?? true, linkOpen: link.isOpen,
      last: lastRegistration)
  }

  private func emit(_ event: EngineRegistrationEvent) {
    lastRegistration = event
    tell { $0.onRegistration(event) }
  }

  // MARK: Notices

  /// An ordinary notification (voicemail, message, sign-out, config). `signsOut`:
  /// it names the device signed in here (`AlertRules.signsOut`). True when it
  /// signed somebody out here.
  func deliver(_ notice: EngineNotice, signsOut: Bool) -> Bool {
    guard inbox.isNew(notice) else { return false }
    // Here first, so a revoked phone stops even with no Flutter running. With
    // nobody signed in there is nothing to forget, and somebody may be signing
    // in just now: the Core they are about to register with stays. The app is
    // told either way, and asks the server.
    if signsOut { signOutFromPush() }
    if listeners.contains(where: { $0.it != nil }) {
      tell { $0.onNotice(notice) }
    } else {
      inbox.keep(notice)
    }
    return signsOut
  }

  private func signOutFromPush() {
    // The Core stays for a call that is up, not for one that rings.
    let isFree = !calls.hasLiveCall || calls.onlyRings
    calls.refuseRinging()
    forgetLocalData()
    dropAccount()
    log("signed out by push: account forgotten")
    if isFree { stop() }
    // The notice may be an old one, and somebody has signed in again since:
    // the app then has to start and register again, so it must know. Also with
    // a call up, when the Core stays but the account is gone.
    emit(EngineRegistrationEvent(.cleared))
  }

  // MARK: Commands from Flutter

  func call(number: String, callerId: String?) throws -> String {
    try calls.place(number: number, callerId: callerId, waits: true)
  }
  func cancelWaitingCall() { calls.cancelWaiting() }
  func toVoicemail(callId: String, voicemailUser: String) throws {
    try calls.toVoicemail(callId, voicemailUser: voicemailUser)
  }
  func answerFromApp(callId: String) throws { try calls.answer(callId) }
  /// Until the next `register`: the app is below the minimum version.
  func refuseNewCalls(_ on: Bool) { calls.refuseNewCalls(on) }
  func hold(callId: String) throws { try calls.hold(callId) }
  func resume(callId: String) throws { try calls.resume(callId) }
  func setMutedFromApp(_ muted: Bool) throws { try calls.setMuted(muted) }
  func transferBlind(callId: String, target: String) throws { try calls.transferBlind(callId, to: target) }
  func transferAttended(callId: String, consultCallId: String) throws {
    try calls.transferAttended(callId, consultCallId: consultCallId)
  }
  /// Also for CallKit's own "merge calls".
  func merge(callIdA: String, callIdB: String) throws { try calls.merge(callIdA, callIdB) }
  func systemMergeRefused(callId: String, _ error: any Error) {
    guard let reason = EngineMergeRule.reason(error) else { return }
    commandFailed(callId: callId, .merge, reason: reason)
  }

  /// The app has the user's numbers: with more than one, the system's call screen
  /// says which was called.
  func userHasLines(_ count: Int) { lines.told(count: count) }

  func setAudioRoute(_ route: VpAudioRoute) throws {
    guard let core else { throw VpEngineError.invalidState("Engine not started") }
    try routes.set(route, core: core)
    mergeRoute.chosen()
    emitAudio()
  }

  // MARK: Audio, levels and quality

  private func emitAudio() {
    updateProximity()
    let now = routes.state
    if now == lastAudio { return }
    lastAudio = now
    tell { $0.onAudio(now) }
  }

  private func startTicking() {
    stopTicking()
    audioWatch = EngineAudioWatch()
    tick()
  }

  private func stopTicking() {
    cancelTick?()
    cancelTick = nil
  }

  private func tick() {
    guard let c = core else { return }
    calls.checkForRedirects()
    watchAudio(c.currentCall)
    // Nobody is looking in the background: no level, but the quality still.
    if link.inFront, let call = c.currentCall, call.state == .StreamsRunning {
      let level = c.micEnabled ? Double(call.recordVolume) : Self.silenceDbm0
      tell { $0.onInputLevel(level) }
    }
    ticks += 1
    if ticks % Self.qualityEveryTicks == 0 { emitQuality() }
    cancelTick = scheduler.after(Self.levelInterval) { [weak self] in self?.tick() }
  }

  /// Lost audio, for the call log. Also in the background: a call answered on
  /// the lock screen.
  private func watchAudio(_ call: Call?) {
    let running = call.flatMap { $0.state == .StreamsRunning ? $0 : nil }
    let stats = running?.audioStats
    let lines = audioWatch.tick(
      now: ProcessInfo.processInfo.systemUptime,
      // An address in memory, only to tell one call from the next. Never logged.
      call: running?.getCobject.map { "\($0)" }, sent: stats?.rtpPacketSent ?? 0,
      received: stats?.rtpPacketRecv ?? 0, playLevel: Double(running?.playVolume ?? -.infinity))
    lines.forEach { log($0) }
  }

  private func emitQuality() {
    for (id, leg) in calls.connected {
      guard let call = (leg as? LinphoneLeg)?.call, let stats = call.audioStats else { continue }
      let estimate = Double(call.currentQuality)
      let quality = EngineCallQuality(
        callId: id,
        // No estimate yet (liblinphone gives a negative value): nil, never 0.
        quality: estimate >= 0 ? estimate : nil,
        jitterMs: Double(stats.receiverInterarrivalJitter),
        localLossPercent: Double(stats.localLossRate),
        remoteLossPercent: Double(stats.receiverLossRate),
        roundTripMs: Double(stats.roundTripDelay) * 1000)
      tell { $0.onCallQuality(quality) }
    }
  }

  // MARK: liblinphone's calls

  private func leg(for call: Call) -> LinphoneLeg? {
    guard let pointer = call.getCobject else { return nil }
    if let known = legs[pointer] { return known }
    let new = LinphoneLeg(call)
    legs[pointer] = new
    return new
  }

  private func callChanged(_ call: Call, _ state: Call.State) {
    guard let leg = leg(for: call) else { return }
    let lp = LpCallState(linphone: state.rawValue)
    calls.legChanged(leg, lp)
    if lp == .released, let pointer = call.getCobject { legs[pointer] = nil }
  }

  /// SRTP only, on every INVITE and every answer.
  fileprivate static func secure(_ params: CallParams) {
    params.videoEnabled = false
    params.mediaEncryption = .SRTP
    params.capabilityNegotiationsEnabled = false
    params.capabilityNegotiationReinviteEnabled = false
  }
}

// MARK: - CallKit's commands

extension LinphoneEngine: VpCallControlling {
  /// From Siri, a car or the phone's Recents. The same checks as the app's own.
  func placeCall(number: String, callerId: String?) throws -> String {
    let id = try calls.place(number: number, callerId: callerId)
    showCall(id)
    return id
  }

  func startCall(callId: String) throws { try calls.startCall(callId) }
  func startRefused(callId: String) { calls.startRefused(callId) }
  func whenSent(callId: String, _ done: @escaping @MainActor (VpEngineError?) -> Void) { calls.whenSent(callId, done) }

  func answer(callId: String) throws {
    // After "Hold & Accept" the other call's `pausing` is just above this line.
    log("call \(callId) answered on iOS's screen")
    try calls.answer(callId, fromSystem: true)
    showCall(callId)
  }

  func decline(callId: String) throws { try calls.decline(callId) }
  func hangUp(callId: String) throws { try calls.hangUp(callId) }
  func rangOut(callId: String) throws { try calls.ringOut(callId) }
  func setHeld(callId: String, held: Bool) throws { try calls.setHeld(callId, held) }
  func keepOnHold(callId: String) throws { try calls.keepOnHold(callId) }
  func setMuted(_ muted: Bool) { try? calls.setMuted(muted) }
  func sendDtmf(callId: String, digits: String) throws { try calls.sendDtmf(callId, digits) }

  func audioSessionActivated() {
    log("audio session active")
    // The route first: liblinphone starts the sound at once.
    routes.activated(core: core)
    core?.activateAudioSession(activated: true)
    earlyClose.opened()
  }

  func audioSessionDeactivated() {
    log("audio session not active")
    core?.activateAudioSession(activated: false)
    routes.deactivated()
    earlyClose.closed()
  }

  func wakeForPush(pushId: String?) {
    link.push()
    calls.pushArrived()
  }

  /// True once: the app explains that the microphone is off. Not when it has
  /// been turned on since.
  func takeMicrophoneRequest() -> Bool { inbox.takeMicrophoneRequest(microphoneGranted: microphoneGranted) }

  /// Kept until Dart has it: Flutter may still be starting.
  private func showCall(_ callId: String) {
    let request = EngineUiRequest(callId: callId)
    inbox.keep(request)
    tell { $0.onUiRequest(request) }
  }
}

// MARK: - What the rules ask for

extension LinphoneEngine: EngineCallHost {
  var isRunning: Bool { core != nil }
  var domain: String? { account == nil ? nil : accountDomain }
  var isRegistered: Bool { registrationState == .ok || registrationState == .refreshing }
  var microphoneGranted: Bool { AVAudioApplication.shared.recordPermission == .granted }
  var isSrtpOnly: Bool {
    guard let core else { return false }
    return MediaSecurity.coreCompliant(
      encryption: LinphoneLeg.encryption(core.mediaEncryption), mandatory: core.isMediaEncryptionMandatory)
  }
  var signallingIsTls: Bool { account?.params?.transport == .Tls }
  var isMuted: Bool {
    get { core?.micEnabled == false }
    set { core?.micEnabled = !newValue }
  }

  var registrationMayCome: Bool {
    !link.isRefused
      && EngineRegistration.mayCome(signedIn: account != nil || hasStoredAccount, last: lastRegistration)
  }

  func callWaiting() { link.callWaiting(canRetry: EngineRegistration.canRetry(lastRegistration?.failure)) }

  func answerNeededMicrophone() {
    inbox.keepMicrophoneRequest()
    tell { $0.onMicrophoneNeeded() }
  }

  func invite(_ uri: String, callerId: EngineCallerId?) throws -> (any EngineCallLeg)? {
    guard let core, let account else { return nil }
    let address = try Factory.Instance.createAddress(addr: uri)
    let params = try core.createCallParams(call: nil)
    params.account = account
    Self.secure(params)
    if let callerId { params.addCustomHeader(headerName: EngineCallerId.header, headerValue: callerId.value) }
    return core.inviteAddressWithParams(addr: address, params: params).flatMap(leg(for:))
  }

  func prepareAudio() {
    let refused = routes.prepareForCall()
    if !refused.isEmpty { log("audio session: iOS refused \(refused.joined(separator: ", "))") }
    let start = ProcessInfo.processInfo.systemUptime
    core?.configureAudioSession()
    // In a second call liblinphone turns the session off and on here, on the main
    // thread, before the answer goes out (IOS-58). Not after `sayAudioClosed`.
    let took = EngineAudioWords.milliseconds(ProcessInfo.processInfo.systemUptime - start)
    log("audio session set up for a call, took \(took) ms")
  }

  var isAudioActive: Bool { routes.isActive }
  func sayAudioClosed() { earlyClose.say() }

  func merge(_ a: any EngineCallLeg, _ b: any EngineCallLeg) throws {
    guard let core, let a = (a as? LinphoneLeg)?.call, let b = (b as? LinphoneLeg)?.call else {
      throw VpEngineError.invalidState("Merge failed")
    }
    let conference: Conference
    if let existing = a.conference ?? b.conference {
      conference = existing
      try existing.addParticipant(call: a.conference == nil ? a : b)
    } else {
      let params = try core.createConferenceParams(conference: nil)
      params.videoEnabled = false
      params.audioEnabled = true
      params.localParticipantEnabled = true
      conference = try core.createConferenceWithParams(params: params)
      // One by one: `addParticipants` returns liblinphone's true as a 1, which its
      // Swift takes for an error, so it throws when both were added
      // (linphone_conference_add_participants in c-conference.cpp).
      try conference.addParticipant(call: a)
      do {
        try conference.addParticipant(call: b)
      } catch {
        // `a` is on hold then, as a call taken out of a conference is.
        for p in conference.participantList { try? conference.removeParticipant(participant: p) }
        throw error
      }
    }
    // liblinphone goes in with a call that is live. With both on hold it would
    // leave us out.
    if !conference.isIn { _ = conference.enter() }
  }

  var sound: EngineSound? { routes.sound }
  /// As a tap on Speaker. Refused by iOS, it is in the log, and the merge goes on.
  func speakerAgain() {
    if let core { try? routes.set(.speaker, core: core) }
  }

  func leaveMerge(_ leg: any EngineCallLeg) throws {
    guard let conference = (leg as? LinphoneLeg)?.call.conference else {
      throw VpEngineError.invalidState("Not a merged call")
    }
    mergeRoute.left(conference.outputAudioDevice?.deviceName)
    guard conference.leave() == 0 else { throw VpEngineError.invalidState("Hold failed") }
    log("left the merge")
  }

  func rejoinMerge(_ leg: any EngineCallLeg) throws {
    guard let conference = (leg as? LinphoneLeg)?.call.conference else {
      throw VpEngineError.invalidState("Not a merged call")
    }
    guard conference.enter() == 0 else { throw VpEngineError.invalidState("Resume failed") }
    // Unlike a call, a conference forgets its device when we leave it.
    if let name = mergeRoute.back(), let device = core?.extendedAudioDevices.first(where: { $0.deviceName == name }) {
      conference.outputAudioDevice = device
    }
    log("back in the merge")
  }

  func hasOtherLines(than line: EngineLineCalled) -> Bool { lines.called(line) }

  /// iOS looks a number up by itself, but not once we give it a name to show, and
  /// a line is only shown as part of one. Nothing is asked for here, and before
  /// the first unlock it finds nothing.
  func contactName(for number: String) -> String? {
    switch CNContactStore.authorizationStatus(for: .contacts) {
    case .notDetermined, .restricted, .denied: return nil
    // Limited too (iOS 18): the contacts the user picked.
    default: break
    }
    let found = try? CNContactStore().unifiedContacts(
      matching: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: number)),
      keysToFetch: [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)])
    return found?.first.flatMap { CNContactFormatter.string(from: $0, style: .fullName) }
  }

  func terminateAll() throws { try core?.terminateAllCalls() }
  func commandFailed(callId: String, _ command: EngineCommand, reason: String?) {
    tell { $0.onCommandFailed(callId: callId, command, reason: reason) }
  }
  func callArrived() { link.callArrived() }
  func callsChanged() { link.callsChanged() }
  func mutedChanged(_ muted: Bool) { reporting?.muteChanged(muted) }
  func merging(callIdA: String, callIdB: String) { reporting?.merged(callIdA: callIdA, callIdB: callIdB) }

  func emit(_ call: EngineCallSnapshot) {
    if call.state == .ended { inbox.callEnded(call.id) }
    // Speaker tapped for a call that never got its sound isn't for the next one.
    if !calls.hasLiveCall {
      routes.forgetAsked()
      earlyClose.callsEnded()
    }
    updateProximity()
    tell { $0.onCall(call) }
  }

  func log(_ message: String, level: String) { callLog.append(message, level: level) }
}

extension LinphoneEngine: EngineEarlyCloseHost {
  var isAudioInterrupted: Bool { routes.isInterrupted }
  func tellLiblinphone(audioActive: Bool) { core?.activateAudioSession(activated: audioActive) }
  var packetsSent: (call: String, count: UInt64)? {
    guard let call = core?.currentCall, call.state == .StreamsRunning, let pointer = call.getCobject else { return nil }
    // An address in memory, only to tell one call from the next. Never logged.
    return ("\(pointer)", call.audioStats?.rtpPacketSent ?? 0)
  }
}

extension LinphoneEngine: EngineLinkHost {
  var hasAccount: Bool { account != nil }
  /// Stopped after a refusal, liblinphone says None: the phone still can't ring.
  var registrationState: LpRegistrationState {
    guard let account else { return .none }
    return link.isStopped ? .failed : LpRegistrationState(linphone: account.state.rawValue)
  }
  var isUnregistering: Bool { unregistering.isWaiting }
  var hasLiveCall: Bool { calls.hasLiveCall }

  func bringUp() -> Bool {
    if registerStored() { return true }
    // No INVITE can come: the call CallKit is showing for the push ends now, not
    // when its wait runs out.
    if !calls.hasLiveCall { reporting?.engineStopped(restarting: false) }
    return false
  }

  private func registerStored() -> Bool {
    guard let record = storedAccount() else { return false }
    do {
      if core == nil {
        // The stored device id, so the new Core sends the right +sip.instance.
        lastInstance = Rules.instanceUuid(record.instanceId)
        try startCore()
      }
      try registerNow(record)
      log("push wake: registering")
      return true
    } catch {
      log("push wake failed: \((error as? VpEngineError)?.code ?? "\(type(of: error))")")
      return false
    }
  }

  func openLink() {
    // First, so that the REGISTER that comes with it already asks for push.
    pushContact.connecting()
    // liblinphone keeps this beside what it sees of the network itself, and
    // connects only when both are up.
    core?.networkReachable = true
    // Still down, so it called nothing back: the app learns it here.
    if reachable == false { emit(currentRegistration) }
  }

  func closeLink() { core?.networkReachable = false }

  func refreshRegistration() {
    if pushContact.refreshing() { return }
    account?.refreshRegister()
    log("registration refreshed")
  }

  func pauseRegistration() { account?.pauseRegister() }
  func stopRegistering() { setRegistering(false) }
  func resumeRegistering() { setRegistering(true) }

  private func setRegistering(_ on: Bool) {
    guard let acc = account, let params = acc.params?.clone() else { return }
    params.registerEnabled = on
    acc.params = params
    log(on ? "registering allowed again" : "no more registering until there is a new password")
  }

  var keptRefusal: Date? { storedAccount()?.refusedAt }

  func keepRefusal(_ at: Date?) {
    guard var r = storedAccount() else { return }
    r.refusedAt = at
    do { try store.save(r) } catch { log("time of the refusal not kept") }
  }

  func pushCannotConnect() { reporting?.pushCannotConnect() }

  func keepAwake(_ on: Bool) {
    if on, backgroundTask == .invalid {
      backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "vp_linphone") { [weak self] in
        MainActor.assumeIsolated {
          self?.link.timeExpired()
          self?.keepAwake(false)
        }
      }
    } else if !on, backgroundTask != .invalid {
      let task = backgroundTask
      backgroundTask = .invalid
      UIApplication.shared.endBackgroundTask(task)
    }
  }

  func log(_ message: String) { callLog.append(message) }
}

extension LinphoneEngine: EnginePushContactHost {
  /// No `refreshRegister` here: changed params alone make liblinphone register
  /// afresh (`mRegisterChanged` in account.cpp). `refreshRegister` would first
  /// send the old request once more, with the old contact.
  func setContact(withPush: Bool) {
    guard let acc = account, let params = acc.params?.clone() else { return }
    LinphoneAccountParams(params).setContactUriParameters(withPush ? contactPush : [])
    params.expires = AccountPlan.expires(servedExpires, withPush: withPush)
    acc.params = params
  }
}

extension LinphoneEngine: EngineRefreshHost {
  func askForRefresh(notBefore: Date) { backgroundRefresh.ask(notBefore: notBefore) }
  func forgetRefresh() { backgroundRefresh.forget() }
  func renewRegistration(_ done: @escaping (Bool) -> Void) { link.renew(done) }
}

/// liblinphone exports this function, but not to Swift and not in its public
/// headers. Looked up by name, so a version without it still loads.
@MainActor private struct CallIdSetter {
  static let shared = CallIdSetter()
  private typealias Function = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?) -> Void
  private let function: Function

  private init?() {
    // RTLD_DEFAULT, which Swift doesn't import.
    let anywhere = UnsafeMutableRawPointer(bitPattern: -2)
    guard let symbol = dlsym(anywhere, "linphone_call_log_set_call_id") else { return nil }
    function = unsafeBitCast(symbol, to: Function.self)
  }

  func set(_ log: CallLog, _ callId: String) { callId.withCString { function(log.getCobject, $0) } }
}

// MARK: - Adapters

/// Yes or no, and nothing about the call.
private final class InboxMemory: EngineInboxMemory {
  private static let key = "vp_linphone.microphone_needed"
  var microphoneNeeded: Bool {
    get { UserDefaults.standard.bool(forKey: Self.key) }
    set {
      if newValue {
        UserDefaults.standard.set(true, forKey: Self.key)
      } else {
        UserDefaults.standard.removeObject(forKey: Self.key)
      }
    }
  }
}

/// The company's own line, not a caller's number.
private final class LinesMemory: EngineLinesMemory {
  private static let firstKey = "vp_linphone.first_line"
  private static let severalKey = "vp_linphone.several_lines"
  private static let toldKey = "vp_linphone.told_several_lines"
  var firstLine: String? {
    get { UserDefaults.standard.string(forKey: Self.firstKey) }
    set { UserDefaults.standard.set(newValue, forKey: Self.firstKey) }
  }
  var hasSeveral: Bool {
    get { UserDefaults.standard.bool(forKey: Self.severalKey) }
    set { UserDefaults.standard.set(newValue, forKey: Self.severalKey) }
  }
  var toldSeveral: Bool {
    get { UserDefaults.standard.bool(forKey: Self.toldKey) }
    set { UserDefaults.standard.set(newValue, forKey: Self.toldKey) }
  }
}

@MainActor private final class LinphoneHoldSettings: EngineHoldSettings {
  private let core: Core
  init(_ core: Core) { self.core = core }
  var holdMusicFile: String? {
    get { core.callOnHoldMusicFile }
    set { core.callOnHoldMusicFile = newValue }
  }
  var playFile: String? {
    get { core.playFile }
    set { core.playFile = newValue }
  }
}

private struct LinphoneCodec: EngineCodec {
  let type: PayloadType
  init(_ type: PayloadType) { self.type = type }
  var mimeType: String { type.mimeType }
  var clockRate: Int { type.clockRate }
  var isOn: Bool { type.enabled() }
  func turn(on: Bool) { _ = type.enable(enabled: on) }
}

/// `after(0)` posts: it never runs from inside the caller.
@MainActor final class EngineScheduler: VpScheduling {
  func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
    let item = DispatchWorkItem { MainActor.assumeIsolated(work) }
    if seconds <= 0 {
      DispatchQueue.main.async(execute: item)
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }
    return { item.cancel() }
  }
}

/// `AccountPlan` on liblinphone's AccountParams.
private final class LinphoneAccountParams: AccountPlanParams {
  private let params: AccountParams
  init(_ params: AccountParams) { self.params = params }

  func setIdentity(uri: String, displayName: String) throws {
    let address = try Factory.Instance.createAddress(addr: uri)
    try address.setDisplayname(newValue: displayName)
    try params.setIdentityaddress(newValue: address)
  }

  func setServer(uri: String) throws {
    try params.setServeraddress(newValue: Factory.Instance.createAddress(addr: uri))
  }

  func setOutboundProxyEnabled(_ enabled: Bool) { params.outboundProxyEnabled = enabled }

  func setContactUriParameters(_ parameters: [AccountPlan.ContactUriParameter]) {
    params.clearContactUriParameters()
    for p in parameters { params.addContactUriParameter(key: p.key, value: p.value) }
  }
}

/// One liblinphone call for `EngineCalls`.
@MainActor final class LinphoneLeg: EngineCallLeg {
  let call: Call
  init(_ call: Call) { self.call = call }

  var state: LpCallState { LpCallState(linphone: call.state.rawValue) }
  var isIncoming: Bool { call.dir == .Incoming }
  var remoteUser: String? { call.remoteAddress?.username }
  var remoteName: String? { call.remoteAddress?.displayName }
  var remoteUri: String? { call.remoteAddress?.asStringUriOnly() }
  var sipCallId: String? { call.callLog?.callId }
  var encryption: MediaSecurity.Encryption { Self.encryption(call.currentParams?.mediaEncryption) }
  var srtpSuite: String? { call.audioStats.flatMap { EngineSrtp.name(ofSuite: $0.srtpSuite.rawValue) } }
  var audioCodec: String? { call.currentParams?.usedAudioPayloadType?.mimeType }

  var ending: EngineCallEnding {
    let info = call.errorInfo
    return EngineCallEnding(
      logStatus: LpCallStatus(linphone: call.callLog?.status.rawValue),
      reason: LpReason(linphone: call.reason.rawValue),
      proto: info?.proto,
      protocolCode: info?.protocolCode ?? 0)
  }

  /// liblinphone's Swift gives "" for a header that isn't there.
  /// The remote params have the headers of the last message from the far end,
  /// with or without SDP in it.
  func remoteHeader(_ name: String) -> String? {
    guard let value = call.remoteParams?.getCustomHeader(headerName: name), !value.isEmpty else { return nil }
    return value
  }

  func accept() throws {
    guard let core = call.core else { throw VpEngineError.invalidState("Answer failed") }
    let params = try core.createCallParams(call: call)
    LinphoneEngine.secure(params)
    try call.acceptWithParams(params: params)
  }

  func declineBusy() throws { try call.decline(reason: .Busy) }
  func declineUnavailable() throws { try call.decline(reason: .TemporarilyUnavailable) }
  func hush() {
    guard let core = call.core else { return }
    // ToneManager::notifyIncomingCall asks the call's own params each time.
    if let params = try? core.createCallParams(call: call) {
      LinphoneEngine.secure(params)
      params.toneIndicationsEnabled = false
      call.params = params
    }
    // The beep there is now: ToneManager::stopTone does the same.
    core.stopDtmf()
  }
  func redirect(to uri: String) throws {
    try call.redirectTo(redirectAddress: Factory.Instance.createAddress(addr: uri))
  }
  func terminate() throws { try call.terminate() }
  func pause() throws { try call.pause() }
  func resume() throws { try call.resume() }
  func muteMicrophone(_ on: Bool) { call.microphoneMuted = on }

  /// With params, or liblinphone would send the hold's own offer again.
  func restoreSound() throws {
    guard let core = call.core else { throw VpEngineError.invalidState("Call is over") }
    let params = try core.createCallParams(call: call)
    LinphoneEngine.secure(params)
    try call.update(params: params)
  }

  var party: EngineMergeParty {
    let address = call.remoteAddress
    let contact = call.remoteContactAddress.map { "\($0.username ?? "")@\($0.domain ?? ""):\($0.port)" }
    return EngineMergeParty(
      user: address?.username, host: address?.domain, port: address?.port ?? 0, displayName: address?.displayName,
      contact: contact)
  }

  /// The first test is liblinphone's own before it refuses a pause. A call that
  /// has come out of the conference may still name it.
  var merged: EngineMergeState {
    guard call.params?.localConferenceMode == true, let conference = call.conference, conference.state == .Created
    else { return .none }
    return conference.isIn ? .joined : .left
  }
  func sendDtmf(_ digit: Character) throws {
    guard let ascii = digit.asciiValue else { throw VpEngineError.invalidState("Not DTMF digits") }
    try call.sendDtmf(dtmf: CChar(bitPattern: ascii))
  }
  var packetsSent: UInt64? { call.audioStats?.rtpPacketSent }
  func transfer(to uri: String) throws {
    try call.transferTo(referTo: Factory.Instance.createAddress(addr: uri))
  }
  func transfer(to other: any EngineCallLeg) throws {
    guard let other = other as? LinphoneLeg else { throw VpEngineError.invalidState("Transfer failed") }
    try call.transferToAnother(dest: other.call)
  }

  // MARK: Redirects

  private static let noCallId = "vp-no-redirect"
  /// The Call-ID that belongs in the call's log.
  private var realCallId: String?

  /// liblinphone looks the call up by its Call-ID before it follows a redirect
  /// (process_redirect in callbacks.c). It finds none under this one, and then it
  /// terminates the call and sends nothing. There is no setting for it.
  func refuseRedirects(_ on: Bool) {
    guard let log = call.callLog, let setter = CallIdSetter.shared else { return }
    if on {
      if log.callId == Self.noCallId { return }
      realCallId = log.callId
      setter.set(log, Self.noCallId)
    } else if let id = realCallId {
      realCallId = nil
      setter.set(log, id)
    }
  }

  /// Following one gives the call's log the new INVITE's Call-ID.
  var followedRedirect: Bool {
    guard realCallId != nil, let now = call.callLog?.callId else { return false }
    return now != Self.noCallId
  }

  /// The INVITE is built from this address after the callback returns.
  func disarm() { try? call.remoteAddress?.setUsername(newValue: "refused") }

  static func encryption(_ value: MediaEncryption?) -> MediaSecurity.Encryption {
    switch value {
    case .SRTP: return .srtp
    case .ZRTP: return .zrtp
    case .DTLS: return .dtls
    case .some(.None): return .none
    case nil: return .unknown
    }
  }
}
