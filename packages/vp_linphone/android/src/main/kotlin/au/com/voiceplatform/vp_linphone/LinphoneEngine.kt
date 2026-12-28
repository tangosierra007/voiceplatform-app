package au.com.voiceplatform.vp_linphone

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.annotation.VisibleForTesting
import androidx.core.content.ContextCompat
import java.io.File
import java.util.concurrent.CopyOnWriteArraySet
import org.linphone.core.Account
import org.linphone.core.AudioDevice
import org.linphone.core.AuthInfo
import org.linphone.core.Call
import org.linphone.core.CallParams
import org.linphone.core.Conference
import org.linphone.core.Core
import org.linphone.core.CoreListenerStub
import org.linphone.core.Factory
import org.linphone.core.LogCollectionState
import org.linphone.core.LogLevel
import org.linphone.core.LoggingService
import org.linphone.core.LoggingServiceListener
import org.linphone.core.MediaEncryption
import org.linphone.core.Reason
import org.linphone.core.RegistrationState
import org.linphone.core.TransportType

/**
 * The one liblinphone [Core] of the app. It is created by [EngineService]
 * (the foreground service) and lives exactly as long as it does. Everything
 * here runs on the main looper, where liblinphone iterates.
 *
 * Credentials: the password is handed to liblinphone's in-memory AuthInfo, to
 * the log scrubber and to [CredentialStore] (Keystore-encrypted, so a push can
 * re-register while the app is not running). The Core's config has no file;
 * the password is never logged and never in an event.
 */
object LinphoneEngine {

    interface Listener {
        fun onRegistration(event: RegistrationMsg)
        fun onCall(call: CallMsg)
        fun onAudio(audio: AudioMsg)
        fun onInputLevel(dbm0: Double)
        fun onCallQuality(quality: QualityMsg) {}
    }

    const val USER_AGENT = "VoicePlatform-app"
    const val VERSION = "0.1.0"
    private const val LEVEL_INTERVAL_MS = 50L
    private const val SILENCE_DBM0 = -130.0
    private const val QUALITY_EVERY_TICKS = 40 // 2 s at 50 ms
    private const val UNREGISTER_TIMEOUT_MS = 5000L
    private const val INSECURE_RETRY_MS = 1000L

    private const val REGISTER_OUT_MS = 5_000L

    /** For the 480 to a ringing call before the Core stops: one round trip. */
    private const val REFUSAL_FLUSH_MS = 500L

    /** An incoming call's states before its 200. */
    private val UNANSWERED = setOf(
        Call.State.IncomingReceived,
        Call.State.PushIncomingReceived,
        Call.State.IncomingEarlyMedia,
        Call.State.EarlyUpdatedByRemote,
        Call.State.EarlyUpdating,
    )

    /** Longer than the edge holds a call for a phone it woke (8 s). */
    private const val SETTLED_MS = 30_000L

    private val main = Handler(Looper.getMainLooper())
    private val listeners = CopyOnWriteArraySet<Listener>()
    val scrubber = LogScrubber()

    private var logFile: CallLogFile? = null
    private var core: Core? = null
    private var account: Account? = null
    /** What [account] was registered with; read only while [account] is set. */
    private var accountBinding: AccountSetup.Binding? = null

    /**
     * What the account was registered with, and when the edge last took it
     * ([AccountSetup.keepsRunning]). By the clock that goes on while the phone sleeps.
     */
    private var running: AccountRecord? = null
    private var registeredAtMs: Long? = null

    /** When the last register with credentials went out ([registerIsOut]). */
    private var registerSentAtMs: Long? = null
    private var authInfo: AuthInfo? = null
    private var domain: String? = null
    private var service: EngineService? = null

    private var pendingUnregister: (() -> Unit)? = null

    /** The edge refused the account's password: no re-REGISTER until new credentials. */
    private val hold = RegisterHold(::pauseHeldAccount)

    /** Outgoing call states whose reply may carry X-VP-Caller-Applied (180/183, 200). */
    private val APPLIED_STATES = setOf(
        Call.State.OutgoingRinging,
        Call.State.OutgoingEarlyMedia,
        Call.State.Connected,
        Call.State.StreamsRunning,
    )

    private class Tracked(val id: String, val call: Call, val incoming: Boolean, val startedAt: Long) {
        var state: CallStateMsg = if (incoming) CallStateMsg.INCOMING else CallStateMsg.DIALLING
        var connectedAt: Long? = null
        var intent: Mapping.LocalIntent? = null
        var transferring = false
        var endReason: EndReasonMsg? = null
        var hdrCalled: String? = null
        var hdrAlsoRinging: String? = null
        var hdrRepeat: String? = null
        var hdrLastAnswered: String? = null
        var hdrCallerApplied: String? = null
        var saidMerged = false
        /** [MergeHold.isOn] as last told. */
        var saidHold = false
        var isMuted = false
        /** What Telecom last heard. */
        var told: CallStateMsg? = null
        val mergeHold = MergeHold()
        var announced = false
        var answering = false
        val retry = MediaSecurity.Retry()
    }

    private val calls = LinkedHashMap<String, Tracked>()

    /** An emergency number is among the calls, or was since there last were none. As in the app (calls_together.dart). */
    private var emergencySeen = false

    /** While a merge is being made, its conference may not have us in it yet. */
    private var merging = false

    private val oneActive = OneActive()

    /** For tests off the phone: every state that Telecom hears. */
    internal var telecomTold: ((CallMsg) -> Unit)? = null
    private val idByPointer = HashMap<Long, String>()

    /** Second INVITEs of a call that is here, being ended: nobody hears of them ([endCopy]). */
    private val copies = HashMap<Long, Call>()

    /** The SIP Call-IDs of calls answered, declined or ended here, and when ([SETTLED_MS]). */
    private val settled = LinkedHashMap<String, Long>()

    /** Keypad tones, one key at a time so none is lost ([EngineTones]). */
    private val tones = EngineTones(
        scheduler = { delay, task ->
            val r = Runnable { task() }
            main.postDelayed(r, delay)
            Cancellable { main.removeCallbacks(r) }
        },
        clock = { System.nanoTime() / 1_000_000 },
        log = { log(it) },
    )

    fun addListener(l: Listener) = listeners.add(l)
    fun removeListener(l: Listener) = listeners.remove(l)

    val isStarted: Boolean get() = core != null

    // ---------------------------------------------------------------- logging

    private var factoryLogging = false

    /** The call log file; cheap, no native code loaded. */
    @Synchronized
    fun attach(context: Context) {
        appContext = context.applicationContext
        if (logFile == null) logFile = CallLogFile(File(context.noBackupFilesDir, "vp_linphone"), scrubber)
        if (TelecomBridge.control == null) TelecomBridge.control = telecomControl
    }

    /** Once per process, before the first Core: no logcat, no liblinphone log files. */
    @Synchronized
    private fun initLogging(context: Context) {
        attach(context)
        if (factoryLogging) return
        factoryLogging = true
        val factory = Factory.instance()
        factory.setLoggerDomain("vp_linphone")
        factory.enableLogcatLogs(false)
        factory.enableLogCollection(LogCollectionState.Disabled)
        val logging = factory.loggingService
        // Warning and above only: at Message level belle-sip dumps whole SIP
        // messages (with Authorization headers). The scrubber is the second line.
        logging.setLogLevel(LogLevel.Warning)
        logging.addListener(object : LoggingServiceListener {
            override fun onLogMessageWritten(
                logService: LoggingService,
                domain: String,
                level: LogLevel?,
                message: String,
            ) {
                logFile?.write(level?.name?.uppercase() ?: "LOG", message)
            }
        })
    }

    private fun log(message: String) {
        logFile?.write("ENGINE", message)
    }

    /** For the Telecom and push code: one scrubbed line in the call log. */
    fun logLine(level: String, message: String) {
        logFile?.write(level, message)
    }

    // ---------------------------------------------------------------- service lifecycle

    private var appContext: Context? = null

    private val lifecycle = EngineLifecycle(
        startService = {
            val ctx = appContext ?: throw IllegalStateException("no context")
            ContextCompat.startForegroundService(ctx, Intent(ctx, EngineService::class.java))
        },
        stopService = {
            appContext?.let { it.stopService(Intent(it, EngineService::class.java)) }
        },
    )

    /** True when CallEngine.start() asked for the engine; a push wake alone leaves it false. */
    private val startedByApp: Boolean get() = lifecycle.startedByApp

    fun requestStart(context: Context, byApp: Boolean = true, done: (Throwable?) -> Unit) {
        appContext = context.applicationContext
        lifecycle.requestStart(byApp, done)
    }

    fun requestStop(context: Context, done: () -> Unit) {
        appContext = context.applicationContext
        lifecycle.requestStop(done)
    }

    /** Called by [EngineService] once it is in the foreground; throws if the Core can't start. */
    internal fun onServiceCreated(svc: EngineService) {
        service = svc
        if (!lifecycle.onServiceCreated()) {
            log("engine stop requested while starting: stopping")
            return
        }
        // A background registration's Core: the service owns it from now on.
        headless.onServiceTookOver()
        startCore(svc.applicationContext)
        lifecycle.onCoreStarted()
    }

    /** The service's start failed (foreground refused, or the Core); it stops itself next. */
    internal fun onServiceStartFailed(error: Throwable) {
        log("engine start failed: ${error.javaClass.simpleName}")
        lifecycle.onStartFailed(error)
        // A background registration's Core left for this service: nobody else will stop it.
        if (service == null && !headless.owned && core != null) {
            declineRinging()
            stopCore()
            log("core left for the service stopped: the service did not start")
        }
    }

    internal fun onServiceDestroyed() {
        // A service that never took the background registration's Core over
        // (call_cancelled while it started) leaves that Core to the job.
        if (headless.serviceMayStopCore()) {
            // Stopped with an account, or under an app that started it (the
            // system or the user, not a sign-out, which unregisters and asks
            // for the stop): the app hears `cleared`, so its next resume starts
            // and registers again ([EngineLifecycle.stoppedUnderTheApp]).
            val hadAccount = account != null
            stopCore()
            if (lifecycle.stoppedUnderTheApp(hadAccount)) emitRegistration(RegistrationMsg(RegStateMsg.CLEARED))
        } else {
            log("service stopped: background core kept")
        }
        service = null
        lifecycle.onServiceDestroyed()
    }

    /**
     * The bare UUID the current Core puts in `+sip.instance` (liblinphone reads
     * it from the config's `[misc] uuid` once, when the Core is created, and
     * sends `+sip.instance="<urn:uuid:...>"`). Null until register() names one.
     */
    private var coreInstance: String? = null
    private var lastInstance: String? = null

    private fun startCore(context: Context) {
        if (core != null) return
        initLogging(context)
        val factory = Factory.instance()
        // A config with no file: nothing (auth info included) is written to disk.
        val config = factory.createConfigFromString("")
        lastInstance?.let { config.setString("misc", "uuid", it) }
        // Telecom owns hold (VpConnection.onHold) and takes the audio focus just
        // after placeCall. Left at its default, liblinphone reads that as a loss
        // and pauses a call already answered, for good: *97 on a fresh start.
        config.setBool("audio", "android_pause_calls_when_audio_focus_lost", false)
        // A REFER from the far end never makes this device call anyone (default 1: liblinphone dials the Refer-To itself).
        config.setInt("sip", "auto_accept_refer", 0)
        // A second call from a number already on a call with this phone (the same
        // caller again, a queue or hunt group presenting the same number) must
        // ring as a waiting call. Left at its default (1), liblinphone answers it
        // 486 "Busy - duplicated call" itself, and the user never sees it.
        config.setInt("sip", "reject_duplicated_calls", 0)
        val c = factory.createCoreWithConfig(config, context)
        coreInstance = lastInstance
        try {
            configure(c, context)
            c.addListener(coreListener)
            check(c.start() == 0) { "Core.start failed" }
        } catch (t: Throwable) {
            c.removeListener(coreListener)
            c.stop()
            throw t
        }
        core = c
        log("core started ${c.version}")
        log("auto_accept_refer ${c.config.getInt("sip", "auto_accept_refer", 1)}")
        emitAudio()
    }

    private fun stopCore() {
        val c = core ?: return
        main.removeCallbacks(levelTick)
        c.removeListener(coreListener)
        refuseRinging(c)
        // Only what was answered is left, or is our own: BYE or CANCEL.
        c.terminateAllCalls()
        c.stop()
        // The listener is gone, so liblinphone sends no End: tell the app, Telecom
        // and the lock-screen flag that every call has ended (sign-out, revoked).
        // Forget waiting calls first, so ending the others doesn't make one ring.
        IncomingCallNotifier.reset()
        endTrackedCalls()
        core = null
        account = null
        authInfo = null
        running = null
        domain = null
        calls.clear()
        idByPointer.clear()
        copies.clear()
        refused.clear()
        scrubber.clearSecrets()
        // No call is left: the screen comes back on (once nothing is at the sensor).
        // After the secrets are cleared, so the lock can never stand in their way.
        updateProximity()
        log("core stopped")
    }

    /**
     * 480 before the Core stops, and up to [REFUSAL_FLUSH_MS] for it to leave:
     * the edge's ACK releases the call. A sign-out waits no longer than that.
     */
    private fun refuseRinging(c: Core) {
        declineRinging()
        // A second INVITE on its way out isn't tracked.
        copies.values.filter { isUnanswered(it) }.forEach { it.decline(Reason.Busy) }
        if (refused.isEmpty()) return
        val until = SystemClock.elapsedRealtime() + REFUSAL_FLUSH_MS
        while (refused.values.any { it.state != Call.State.Released } && SystemClock.elapsedRealtime() < until) {
            c.iterate()
            Thread.sleep(10)
        }
        log("ringing calls refused before the core stops")
    }


    /** Every call not yet ended, as ended by us (the engine stopped). */
    private fun endTrackedCalls() {
        for (t in calls.values.toList()) {
            if (t.state == CallStateMsg.ENDED) continue
            t.state = CallStateMsg.ENDED
            if (t.endReason == null) t.endReason = EndReasonMsg.LOCAL
            emitCall(t)
        }
    }

    /** What the incoming-call notification shows for [t]. */
    private fun incomingInfo(t: Tracked): TelecomBridge.CallInfo {
        val remote = t.call.remoteAddress
        return TelecomBridge.CallInfo(
            t.id,
            true,
            remote.username?.takeIf { it.isNotBlank() } ?: "anonymous",
            remote.displayName?.takeIf { it.isNotBlank() },
        )
    }

    private fun configure(c: Core, context: Context) {
        c.setUserAgent(USER_AGENT, VERSION)
        // Client TLS only: no UDP or TCP listener, a random local TLS port.
        val t = c.transports
        t.udpPort = 0
        t.tcpPort = 0
        t.tlsPort = -1
        c.setTransports(t)
        c.verifyServerCertificates(true)
        c.verifyServerCn(true)
        // G8: a debug build given the test stack's CA trusts it as well as the
        // bundled roots; release and profile builds never (TestCaTrust).
        TestCaTrust.forApp(context, c.rootCa)?.let {
            c.setRootCaData(it)
            log("debug build: test stack CA trusted for SIP TLS")
        }
        // APP13: SRTP (SDES) on every call, mandatory: RTP/SAVP only in the SDP,
        // and liblinphone answers 488 to an offer without crypto. No SRTP in
        // the build means no engine, never plain RTP.
        MediaSecurity.applyToCore(CoreEncryption(c))
        log("media encryption ${c.mediaEncryption}, mandatory ${c.isMediaEncryptionMandatory}")
        c.isVideoCaptureEnabled = false
        c.isVideoDisplayEnabled = false
        // RFC 4733 telephone-event, never SIP INFO.
        c.useRfc2833ForDtmf = true
        c.useInfoForDtmf = false
        // No liblinphone push handling: RFC 8599 params are set by us (updatePush).
        c.isPushNotificationEnabled = false
        c.disableChat(Reason.NotImplemented)
        // The platform's no-answer timer decides when ringing stops.
        c.incTimeout = 600
        // The incoming-call notification rings (ringtone channel), not liblinphone.
        c.disableCallRinging(true)
        c.isKeepAliveEnabled = true
        applyCodecOrder(c)
    }

    private class CoreEncryption(private val c: Core) : MediaSecurity.CoreSettings {
        override var encryption: MediaEncryption
            get() = c.mediaEncryption
            set(v) {
                check(c.setMediaEncryption(v) == 0) { "setMediaEncryption($v) failed" }
            }
        override var mandatory: Boolean
            get() = c.isMediaEncryptionMandatory
            set(v) = c.setMediaEncryptionMandatory(v)
        override var capabilityNegotiation: Boolean
            get() = c.isCapabilityNegociationEnabled
            set(v) {
                c.isCapabilityNegociationEnabled = v
            }
        override fun supports(encryption: MediaEncryption) = c.isMediaEncryptionSupported(encryption)
    }

    /** [AccountSetup.Params] on liblinphone's AccountParams. */
    private class LinphoneAccountParams(
        private val p: org.linphone.core.AccountParams,
        private val factory: Factory,
    ) : AccountSetup.Params {
        override fun setIdentity(uri: String, displayName: String) {
            val a = factory.createAddress(uri) ?: throw VpFlutterError("invalid_state", "Bad account identity")
            a.setDisplayName(displayName)
            check(p.setIdentityAddress(a) == 0) { "Identity refused" }
        }

        override fun setServer(uri: String) {
            val a = factory.createAddress(uri) ?: throw VpFlutterError("invalid_state", "Bad outbound proxy")
            check(p.setServerAddress(a) == 0) { "Outbound proxy refused" }
        }

        override var outboundProxyEnabled: Boolean
            get() = p.isOutboundProxyEnabled
            set(value) {
                p.isOutboundProxyEnabled = value
            }
    }

    private class CallEncryption(private val p: CallParams) : MediaSecurity.Settings {
        override var encryption: MediaEncryption
            get() = p.mediaEncryption
            set(v) {
                p.mediaEncryption = v
            }
        override var capabilityNegotiation: Boolean
            get() = p.isCapabilityNegotiationsEnabled
            set(v) {
                p.isCapabilityNegotiationsEnabled = v
            }
    }

    /** Refuses a call when the Core is not set up for SRTP only (it always is after [configure]). */
    private fun requireSrtpOnly(c: Core) {
        if (!MediaSecurity.coreCompliant(c.mediaEncryption, c.isMediaEncryptionMandatory)) {
            log("call refused: media encryption not mandatory SRTP (APP13)")
            throw VpFlutterError("invalid_state", "Media encryption is not mandatory SRTP")
        }
    }

    private fun applyCodecOrder(c: Core) {
        val types = c.audioPayloadTypes
        val plan = Mapping.codecPlan(types.map { it.mimeType })
        val ordered = plan.map { (index, enabled) -> types[index].also { it.enable(enabled) } }
        c.setAudioPayloadTypes(ordered.toTypedArray())
        log("audio codecs ${ordered.filter { it.enabled() }.joinToString(",") { it.mimeType + "/" + it.clockRate }}")
    }

    private fun requireCore(): Core = core ?: throw VpFlutterError("invalid_state", "Engine not started")

    // ---------------------------------------------------------------- registration

    /**
     * Every `POST /devices/me/sip-credentials` rotates the password (and the
     * API drops the device's contacts), so the account is kept for push
     * wakes and the background registration first, whatever the register
     * itself then does ([AccountSetup.keepThenRegister]).
     */
    fun register(
        authUsername: String,
        password: String,
        sipDomain: String,
        outboundProxy: String,
        displayName: String,
        expiresSeconds: Int,
        instanceId: String,
        pushProvider: String?,
        pushPrid: String?,
        pushParam: String?,
    ) = registerAndKeep(
        // The app calls this only with a password the API has just issued:
        // the 7 days (Q356-1) start now.
        AccountRecord(
            authUsername, password, sipDomain, outboundProxy, displayName, expiresSeconds, instanceId,
            pushProvider, pushPrid, pushParam, issuedAtMillis = System.currentTimeMillis(),
        ),
    )

    /**
     * The stored account again (a push wake, the background registration):
     * kept as it was, issue time included, so a wake never restarts the
     * 7-day count and the password still renews on time (Q356-1; iOS's #79
     * finding, 23 Dec). New push params in [r] are kept too.
     */
    private fun registerStored(r: AccountRecord) = registerAndKeep(r)

    private fun registerAndKeep(r: AccountRecord) = AccountSetup.keepThenRegister(
        keep = {
            // After a sign-out the log stays shut until an account registers.
            logFile?.open()
            appContext?.let { CredentialStore(it).save(r) }
        },
        onKeepFailed = { e -> log("account not kept for push wakes: ${e.javaClass.simpleName}") },
    ) {
        registerNow(
            r.authUsername, r.password, r.domain, r.outboundProxy, r.displayName, r.expiresSeconds, r.instanceId,
            r.pushProvider, r.pushPrid, r.pushParam,
        )
        running = r
    }

    /**
     * A normal app start registers with the account [CredentialStore] keeps
     * instead of a new POST, while the app judges it under 7 days old
     * (Q356-1). The password stays on this side; the issue time is kept as
     * it was, so the 7 days run from the POST. New push params replace the
     * kept ones when given. False when no account is kept (or it can't be
     * read), or the edge has refused it, also by a push with the app closed:
     * the app asks the API then.
     */
    fun registerKept(pushProvider: String?, pushPrid: String?, pushParam: String?): Boolean {
        val ctx = appContext ?: return false
        val store = CredentialStore(ctx)
        val kept = runCatching { store.load() }.getOrNull() ?: return false
        if (kept.refusedAtMillis != null) {
            log("the kept account was refused: not used")
            return false
        }
        val next = AccountSetup.withPush(kept, pushProvider, pushPrid, pushParam)
        if (next != kept) {
            runCatching { store.save(next) }.onFailure { e -> log("push params not kept: ${e.javaClass.simpleName}") }
        }
        // After a sign-out the log stays shut until an account registers.
        logFile?.open()
        val ago = registeredAtMs?.let { SystemClock.elapsedRealtime() - it }
        val ok = pendingUnregister == null && core?.isNetworkReachable == true && account?.state == RegistrationState.Ok
        if (AccountSetup.keepsRunning(running, next, ok, ago, hold.held)) {
            log("the kept account runs already: kept as it is")
            emitRegistration(currentRegistration())
            return true
        }
        registerNow(
            next.authUsername, next.password, next.domain, next.outboundProxy, next.displayName,
            next.expiresSeconds, next.instanceId, next.pushProvider, next.pushPrid, next.pushParam,
        )
        running = next
        log("registered with the kept account")
        return true
    }

    private fun registerNow(
        authUsername: String,
        password: String,
        sipDomain: String,
        outboundProxy: String,
        displayName: String,
        expiresSeconds: Int,
        instanceId: String,
        pushProvider: String?,
        pushPrid: String?,
        pushParam: String?,
    ) {
        requireCore()
        registeredAtMs = null
        registerSentAtMs = SystemClock.elapsedRealtime()
        val plan = AccountSetup.plan(authUsername, sipDomain, outboundProxy)
            ?: throw VpFlutterError("invalid_state", "Bad SIP account: identity or outbound proxy")
        val uuid = Rules.instanceUuid(instanceId)
            ?: throw VpFlutterError("invalid_state", "instanceId must be urn:uuid:<uuid>")
        lastInstance = uuid
        if (uuid != coreInstance) {
            // liblinphone takes the instance only when a Core is created, so a
            // new device id means a new Core (no call can be in progress).
            if (calls.values.any { it.state != CallStateMsg.ENDED }) {
                throw VpFlutterError("invalid_state", "Calls in progress")
            }
            val svc = service ?: throw VpFlutterError("invalid_state", "Engine not started")
            stopCore()
            startCore(svc.applicationContext)
            log("core restarted for a new instance id")
        }
        val c = requireCore()
        val binding = AccountSetup.Binding(plan, displayName)
        val old = account
        if (old != null && AccountSetup.updateInPlace(accountBinding, sentToRegistrar(old), binding)) {
            updateAccountInPlace(c, old, authUsername, password, sipDomain, expiresSeconds, pushProvider, pushPrid, pushParam)
            return
        }
        dropAccount(c)
        scrubber.clearSecrets()
        scrubber.addSecret(password)
        scrubber.addSecret(pushPrid)
        val factory = Factory.instance()
        // The identity is the tenant domain; REGISTER and every other request
        // go to the outbound proxy over TLS with plain sip: URIs (decision 70).
        val params = c.createAccountParams()
        AccountSetup.apply(plan, displayName, LinphoneAccountParams(params, factory))
        params.isRegisterEnabled = true
        params.expires = expiresSeconds
        params.isPublishEnabled = false
        params.pushNotificationAllowed = false
        params.remotePushNotificationAllowed = false
        // Stopping the engine after a push wake must keep the push contact.
        params.isUnregisterAtStopEnabled = false
        applyPush(params, pushProvider, pushPrid, pushParam)

        val auth = factory.createAuthInfo(authUsername, null, password, null, null, sipDomain)
        c.addAuthInfo(auth)
        val acc = c.createAccount(params)
        check(c.addAccount(acc) == 0) { "addAccount failed" }
        c.defaultAccount = acc
        account = acc
        accountBinding = binding
        authInfo = auth
        domain = sipDomain
        log("register ${if (pushPrid != null) "with" else "without"} push params, expires $expiresSeconds")
    }

    /** The account has gone to the registrar, so removing it would send an un-REGISTER. */
    private fun sentToRegistrar(acc: Account): Boolean = when (acc.state) {
        RegistrationState.None, RegistrationState.Cleared -> false
        else -> true
    }

    /**
     * Same instance and identity (3423 item 6a, [AccountSetup.updateInPlace]):
     * no removeAccount, so no un-REGISTER can land after the new REGISTER and
     * take the binding away. The order matters:
     * 1. The new AuthInfo replaces the old, so every challenge from here on
     *    is answered with the new password, and only for this account.
     * 2. The params the API can change on the same identity: expiry and push.
     * 3. One refresh: a REGISTER with the same Contact replaces the binding.
     * It starts by releasing [RegisterHold], as new credentials always do.
     */
    private fun updateAccountInPlace(
        c: Core,
        acc: Account,
        authUsername: String,
        password: String,
        sipDomain: String,
        expiresSeconds: Int,
        pushProvider: String?,
        pushPrid: String?,
        pushParam: String?,
    ) {
        // New credentials: a hold on the old password's refusal (#112's
        // RegisterHold) no longer applies. A replaced account is released
        // when it is dropped; this path keeps the account (3481).
        hold.onNewAccount()
        // The old password stays scrubbed too, until the account is dropped.
        scrubber.addSecret(password)
        scrubber.addSecret(pushPrid)
        authInfo?.let { c.removeAuthInfo(it) }
        c.clearAllAuthInfo()
        val auth = Factory.instance().createAuthInfo(authUsername, null, password, null, null, sipDomain)
        c.addAuthInfo(auth)
        authInfo = auth
        val params = acc.params.clone()
        params.isRegisterEnabled = true
        params.expires = expiresSeconds
        applyPush(params, pushProvider, pushPrid, pushParam)
        acc.setParams(params)
        acc.refreshRegister()
        c.defaultAccount = acc
        domain = sipDomain
        log("account updated in place, no un-REGISTER: ${if (pushPrid != null) "with" else "without"} push params, expires $expiresSeconds")
    }

    private fun applyPush(params: org.linphone.core.AccountParams, provider: String?, prid: String?, param: String?) {
        params.clearContactUriParameters()
        if (provider != null && prid != null && param != null) {
            // RFC 8599 contact URI parameters.
            params.addContactUriParameter("pn-provider", provider)
            params.addContactUriParameter("pn-prid", prid)
            params.addContactUriParameter("pn-param", param)
        }
    }

    /** New push params on the live account: a re-REGISTER, calls untouched. */
    fun updatePush(provider: String, prid: String, param: String) {
        val acc = account ?: throw VpFlutterError("not_registered", "No account")
        scrubber.addSecret(prid)
        running = running?.copy(pushProvider = provider, pushPrid = prid, pushParam = param)
        registeredAtMs = null
        // A held account isn't touched: new Contact params would send its
        // refused password again. The store keeps the new token either way.
        val refreshed = hold.refreshUnlessHeld {
            val params = acc.params.clone()
            applyPush(params, provider, prid, param)
            acc.setParams(params)
            acc.refreshRegister()
        }
        appContext?.let { ctx ->
            val store = CredentialStore(ctx)
            store.load()?.let { store.save(it.copy(pushProvider = provider, pushPrid = prid, pushParam = param)) }
        }
        log(if (refreshed) "push params updated" else "push params stored; the account is held (refused), not refreshed")
    }

    fun unregister(done: () -> Unit) {
        declineRinging(Mapping.LocalIntent.HANGUP)
        appContext?.let { forgetLocalData(it) }
        val c = core
        val acc = account
        if (c == null || acc == null) {
            // A Core with no account can still hold a password: registerNow
            // adds the AuthInfo before the account, so an account that
            // failed to go in leaves it behind (#102, iOS review).
            c?.clearAllAuthInfo()
            scrubber.clearSecrets()
            return done()
        }
        val registered = acc.state == RegistrationState.Ok ||
            acc.state == RegistrationState.Progress ||
            acc.state == RegistrationState.Refreshing
        if (!registered) {
            dropAccount(c)
            emitRegistration(RegistrationMsg(RegStateMsg.CLEARED))
            return done()
        }
        pendingUnregister = done
        val params = acc.params.clone()
        params.isRegisterEnabled = false
        acc.setParams(params)
        main.postDelayed(unregisterTimeout, UNREGISTER_TIMEOUT_MS)
    }

    /**
     * Every sign-out path (the app's unregister, the native `signed_out`): what
     * the engine keeps on the phone goes. The stored account, the call logs and
     * their lead-in, and the push prefs: late-wake times, pending pushes, the
     * unsent-token flag. The next account's register opens an empty log.
     */
    private fun forgetLocalData(context: Context) {
        CredentialStore(context).clear()
        VpPush.forget(context)
        logFile?.clear()
    }

    @VisibleForTesting
    internal fun resetLogForTest() {
        logFile = null
        appContext = null
    }

    private val unregisterTimeout = Runnable { finishUnregister() }

    private fun finishUnregister() {
        main.removeCallbacks(unregisterTimeout)
        core?.let { dropAccount(it) }
        val done = pendingUnregister
        pendingUnregister = null
        done?.invoke()
    }

    /** Forgets the account and its password (liblinphone's copy and ours). */
    private fun dropAccount(c: Core) {
        account?.let { c.removeAccount(it) }
        authInfo?.let { c.removeAuthInfo(it) }
        c.clearAllAuthInfo()
        account = null
        running = null
        authInfo = null
        hold.onNewAccount()
        scrubber.clearSecrets()
    }

    /**
     * [RegisterHold]'s pause: stops liblinphone's own re-REGISTERs of the
     * refused account (its refresher). Posted, so not from inside
     * liblinphone's registration callback; skipped if the account changed.
     */
    private fun pauseHeldAccount() {
        val acc = account ?: return
        main.post {
            if (acc == account && !hold.mayRefresh()) {
                acc.pauseRegister()
                log("registration paused until new credentials")
            }
        }
    }

    private fun emitRegistration(event: RegistrationMsg) = listeners.forEach { it.onRegistration(event) }

    /** With the stored account, if it is still the one that was refused or taken. */
    private fun keepRefusal(at: Long?) {
        val password = running?.password ?: return
        running = running?.copy(refusedAtMillis = at)
        val ctx = appContext ?: return
        runCatching {
            val store = CredentialStore(ctx)
            store.load()?.takeIf { it.password == password }?.let { store.save(it.copy(refusedAtMillis = at)) }
        }.onFailure { e -> log("time of the refusal not kept: ${e.javaClass.simpleName}") }
    }

    /**
     * A REGISTER of the last seconds has no answer yet. An older one doesn't
     * count: its connection may have died while the phone slept.
     */
    private fun registerIsOut(acc: Account): Boolean {
        if (acc.state != RegistrationState.Progress) return false
        val sent = registerSentAtMs ?: return false
        return SystemClock.elapsedRealtime() - sent < REGISTER_OUT_MS
    }

    private fun onRegistrationState(acc: Account, state: RegistrationState) {
        if (acc != account && pendingUnregister == null) return
        val event = when (state) {
            RegistrationState.None -> RegistrationMsg(RegStateMsg.NONE)
            RegistrationState.Progress -> RegistrationMsg(RegStateMsg.PROGRESS)
            RegistrationState.Ok -> {
                appContext?.let { VpPush.get(it).onRegistered() }
                if (acc == account) {
                    hold.onRegistered()
                    registeredAtMs = SystemClock.elapsedRealtime()
                    if (running?.refusedAtMillis != null) keepRefusal(null)
                }
                RegistrationMsg(RegStateMsg.OK, sipCode = 200)
            }
            RegistrationState.Cleared -> RegistrationMsg(RegStateMsg.CLEARED)
            RegistrationState.Failed -> {
                val ei = acc.errorInfo
                val code = ei.protocolCode
                val failure = Mapping.registrationFailure(code, acc.error, ei.phrase)
                val sipCode = if (code > 0) code.toLong() else null
                // 401, 407 or 403: liblinphone would send the same password
                // again every minute, and the edge bans the address (an
                // office's, shared) after repeated failed sign-ins. Held until
                // new credentials. Network, timeout and TLS failures are
                // retried as before.
                if (acc == account && pendingUnregister == null && hold.onFailed(failure, sipCode)) {
                    keepRefusal(System.currentTimeMillis())
                    log("registration refused ($code): held until new credentials")
                }
                RegistrationMsg(RegStateMsg.FAILED, failure, sipCode)
            }
            RegistrationState.Refreshing -> null // still registered
        }
        log("registration $state")
        event?.let { emitRegistration(it) }
        if (pendingUnregister != null && (state == RegistrationState.Cleared || state == RegistrationState.Failed)) {
            finishUnregister()
        }
        if (backgroundDone != null && acc == account) {
            val code = acc.errorInfo.protocolCode
            if (state == RegistrationState.Failed) {
                // A POST since the job began rotated the password: once more with the new one.
                val stored = appContext?.let { ctx -> runCatching { CredentialStore(ctx).load() }.getOrNull() }
                val retry = BackgroundRegistration.retryWithNewPassword(code, backgroundPassword, stored, backgroundRetried)
                if (retry != null) {
                    backgroundRetried = true
                    backgroundPassword = retry.password
                    log("background registration: $code, the stored password changed: once more")
                    main.post { registerForJob(retry) }
                    return
                }
            }
            val outcome = when (state) {
                RegistrationState.Ok -> BackgroundRegistration.Outcome.REGISTERED
                RegistrationState.Failed -> BackgroundRegistration.failure(code)
                else -> null
            }
            // Posted: the Core isn't stopped from inside its own callback.
            if (outcome != null) main.post { endBackgroundRefresh(outcome) }
        }
    }

    // ---------------------------------------------------------------- calls

    private fun micGranted(): Boolean {
        // The app context too: a call on the background Core has no service yet.
        val ctx = service ?: appContext ?: return false
        return ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun target(number: String): org.linphone.core.Address {
        // Backstop for transfers too: never a SIP request towards an emergency number.
        if (Rules.isEmergency(number)) {
            throw VpFlutterError("emergency_use_dialler", "Emergency numbers use the phone dialler")
        }
        val d = domain ?: throw VpFlutterError("not_registered", "No account")
        val dial = Rules.dialString(number)
        if (!Rules.isDialable(dial)) throw VpFlutterError("invalid_state", "Not a dialable number")
        return Factory.instance().createAddress("sip:$dial@$d")
            ?: throw VpFlutterError("invalid_state", "Not a dialable number")
    }

    fun call(number: String, callerId: String?): String {
        // First, before the core state or anything else: never an INVITE for
        // an emergency number (the Dart side refuses it already).
        if (Rules.isEmergency(number)) {
            log("emergency number refused: use the phone dialler")
            throw VpFlutterError("emergency_use_dialler", "Emergency numbers use the phone dialler")
        }
        val c = requireCore()
        val acc = account
        when (
            Rules.callGate(
                number,
                hasAccount = acc != null,
                registered = acc?.state == RegistrationState.Ok || acc?.state == RegistrationState.Refreshing,
                micGranted = micGranted(),
            )
        ) {
            "emergency_use_dialler" ->
                throw VpFlutterError("emergency_use_dialler", "Emergency numbers use the phone dialler")
            "not_registered" -> throw VpFlutterError("not_registered", "Not registered")
            "microphone_denied" -> throw VpFlutterError("microphone_denied", "Microphone permission not granted")
        }
        if (acc == null) throw VpFlutterError("not_registered", "Not registered")
        val address = target(number)
        requireSrtpOnly(c)
        val params = c.createCallParams(null) ?: throw VpFlutterError("invalid_state", "No call params")
        params.account = acc
        params.isVideoEnabled = false
        MediaSecurity.applyToCall(CallEncryption(params))
        if (callerId != null) params.addCustomHeader("X-VP-Caller-Id", callerId)
        val call = c.inviteAddressWithParams(address, params)
            ?: throw VpFlutterError("invalid_state", "Call could not be placed")
        val t = track(call)
        log("call ${t.id} outgoing")
        // B989: a call the user placed from the app never hands the phone back.
        AppFront.app.dialled()
        service?.let { TelecomBridge.placeOutgoing(it, TelecomBridge.CallInfo(t.id, false, Rules.dialString(number), null)) }
        emitCall(t)
        return t.id
    }

    private fun tracked(callId: String): Tracked =
        calls[callId] ?: throw VpFlutterError("no_such_call", "No call $callId")

    fun answer(callId: String) {
        val c = requireCore()
        val t = tracked(callId)
        if (t.state != CallStateMsg.INCOMING) throw VpFlutterError("invalid_state", "Call is not ringing")
        if (headless.owned) {
            // An answer on the background registration's Core: the service
            // (allowed now: the call screen is in the foreground) takes the Core
            // over. The 480 timer stops only once the answer went out, below.
            appContext?.let { ctx ->
                requestStart(ctx, byApp = false) { e ->
                    if (e != null) log("service start for the answered call failed: ${e.javaClass.simpleName}")
                }
            }
        }
        try {
            // Through [HeadlessCore.answer]: only an answer that went out stops
            // the 480 timer on the background registration's Core.
            headless.answer {
                if (!micGranted()) throw VpFlutterError("microphone_denied", "Microphone permission not granted")
                requireSrtpOnly(c)
                val params = c.createCallParams(t.call) ?: throw VpFlutterError("invalid_state", "No call params")
                params.isVideoEnabled = false
                MediaSecurity.applyToCall(CallEncryption(params))
                val rc = t.call.acceptWithParams(params)
                if (rc != 0) throw VpFlutterError("invalid_state", "Answer failed")
            }
        } catch (e: Throwable) {
            // Not answered after all (the microphone denied, say). The Answer tap
            // took the notification away, so show it again: the call still rings,
            // and the service shows it as ringing, not "Ready for calls".
            val reshow = ServiceNotice.reshowAfterFailedAnswer(t.answering, t.state)
            t.answering = false
            if (reshow) appContext?.let { IncomingCallNotifier.show(it, incomingInfo(t)) }
            updateService()
            throw e
        }
    }

    /** 486 Busy Here for this device only; the platform keeps the other branches ringing. */
    fun decline(callId: String) {
        val t = tracked(callId)
        if (t.state != CallStateMsg.INCOMING) throw VpFlutterError("invalid_state", "Call is not ringing")
        t.intent = Mapping.LocalIntent.DECLINE
        if (t.call.decline(Reason.Busy) != 0) throw VpFlutterError("invalid_state", "Decline failed")
    }

    /** 302 to the extension's voicemail; the platform treats it as "voicemail now" (A5). */
    fun toVoicemail(callId: String, voicemailUser: String) {
        val t = tracked(callId)
        if (t.state != CallStateMsg.INCOMING) throw VpFlutterError("invalid_state", "Call is not ringing")
        val d = domain ?: throw VpFlutterError("not_registered", "No account")
        val user = Rules.dialString(voicemailUser)
        if (!Rules.isDialable(user)) throw VpFlutterError("invalid_state", "Bad voicemail target")
        val vm = Factory.instance().createAddress("sip:$user@$d")
            ?: throw VpFlutterError("invalid_state", "Bad voicemail address")
        t.intent = Mapping.LocalIntent.TO_VOICEMAIL
        if (t.call.redirectTo(vm) != 0) throw VpFlutterError("invalid_state", "Redirect failed")
    }

    fun hangup(callId: String) {
        val t = tracked(callId)
        t.intent = Mapping.LocalIntent.HANGUP
        endByUser(t)
    }

    /**
     * BYE, or 486 for a call that isn't answered yet: liblinphone makes 603 of
     * a terminate then, and a 6xx has the edge cancel the user's other phones.
     * A 486 that fails is sent again; if it never can be, the edge's own timer
     * ends the branch.
     */
    private fun endByUser(t: Tracked) {
        if (t.state == CallStateMsg.ENDED) return
        if (!isUnanswered(t.call)) {
            t.call.terminate()
        } else if (t.call.decline(Reason.Busy) != 0) {
            main.postDelayed({ endByUser(t) }, 1_000)
        }
    }

    /** An incoming call without a 200, by liblinphone's own state. */
    private fun isUnanswered(call: Call): Boolean = call.dir == Call.Dir.Incoming && call.state in UNANSWERED

    fun hold(callId: String) {
        val t = tracked(callId)
        if (t.state == CallStateMsg.HELD_BY_ME) return
        if (t.state != CallStateMsg.CONNECTED && t.state != CallStateMsg.HELD_BY_REMOTE) {
            throw VpFlutterError("invalid_state", "Call is not connected")
        }
        // liblinphone refuses to pause a call in a conference: hold is leaving it, for
        // all of them.
        if (!emergencySeen && mergeOf(t.call) == MergeState.JOINED) {
            if (t.call.conference?.leave() != 0) throw VpFlutterError("invalid_state", "Hold failed")
            return emitMerges()
        }
        if (t.call.pause() != 0) throw VpFlutterError("invalid_state", "Hold failed")
    }

    fun resume(callId: String) {
        val t = tracked(callId)
        if (t.state != CallStateMsg.HELD_BY_ME) throw VpFlutterError("invalid_state", "Call is not on hold")
        if (t.mergeHold.isOn) return resumeMerge(t)
        if (t.call.resume() != 0) throw VpFlutterError("invalid_state", "Resume failed")
    }

    /** Out of a hold that liblinphone doesn't show: back in a merge with everybody, or this one alone. */
    private fun resumeMerge(t: Tracked) {
        if (mergeOf(t.call) == MergeState.LEFT) {
            if (t.call.conference?.enter() != 0) throw VpFlutterError("invalid_state", "Resume failed")
            // One that never came back for the merge: they are resumed together.
            calls.values.filter { isMerged(it.call) && it.call.state == Call.State.Paused }.forEach { it.call.resume() }
            // A conference forgets its device when we leave it.
            telecomAudio?.let { followTelecom(it.route) }
            othersGiveWay(t)
        } else {
            othersGiveWay(t)
            t.mergeHold.over()
        }
        emitMerges()
    }

    /**
     * [t] has the sound now. liblinphone asks the call that had it to pause, and goes on
     * when that is refused ([enter][Conference.enter]): a call that is still coming back
     * would then hear us as well.
     */
    private fun othersGiveWay(t: Tracked) {
        if (emergencySeen) return
        for (o in calls.values.toList()) {
            if (o === t || o.state != CallStateMsg.CONNECTED && o.state != CallStateMsg.HELD_BY_REMOTE) continue
            when (mergeOf(o.call)) {
                MergeState.JOINED -> if (!isMerged(t.call)) o.call.conference?.leave()
                MergeState.LEFT -> {}
                MergeState.NONE -> if (o.call.pause() != 0) holdLater(o)
            }
        }
    }

    private fun holdLater(t: Tracked) {
        log("call ${t.id} can't be held in ${t.call.state}: its microphone is off until it can")
        t.mergeHold.want()
    }

    fun setMuted(muted: Boolean) {
        val c = requireCore()
        c.isMicEnabled = !muted
        calls.values.filter { it.state != CallStateMsg.ENDED }.forEach { emitCall(it) }
    }

    fun sendDtmf(callId: String, digits: String) {
        val t = tracked(callId)
        if (t.state != CallStateMsg.CONNECTED) throw VpFlutterError("invalid_state", "Call is not connected")
        if (!Rules.isValidDtmf(digits)) throw VpFlutterError("invalid_state", "Not DTMF digits")
        // Queued, never liblinphone's timed sequence: that one refuses a key
        // within 200 ms and drops tones that come close together.
        tones.add(callId, digits.uppercase(), toneLine(t))
    }

    /** The call as the tone queue sees it; a call no longer tracked is gone. */
    private fun toneLine(t: Tracked) = object : EngineTones.Line {
        override fun state(): EngineTones.LineState =
            if (calls[t.id] !== t || t.state == CallStateMsg.ENDED) {
                EngineTones.LineState.DROP
            } else {
                EngineTones.lineState(t.call.state, t.transferring)
            }

        override fun packetsSent(): Long? =
            runCatching { t.call.audioStats }.getOrNull()?.let { it.rtpPacketSent.toLong() }

        override fun send(digit: Char): Int = t.call.sendDtmf(digit)
    }

    fun transferBlind(callId: String, targetNumber: String) {
        val t = tracked(callId)
        if (t.state == CallStateMsg.ENDED || t.state == CallStateMsg.INCOMING) {
            throw VpFlutterError("invalid_state", "Call is not connected")
        }
        val address = target(targetNumber)
        t.intent = Mapping.LocalIntent.HANGUP
        if (t.call.transferTo(address) != 0) {
            t.intent = null
            throw VpFlutterError("invalid_state", "Transfer failed")
        }
        log("call ${t.id} blind transfer")
    }

    /** REFER to [callId]'s party with Replaces naming [consultCallId]'s dialog. */
    fun transferAttended(callId: String, consultCallId: String) {
        val held = tracked(callId)
        val consult = tracked(consultCallId)
        if (callId == consultCallId) throw VpFlutterError("invalid_state", "Same call")
        if (held.state == CallStateMsg.ENDED || consult.state != CallStateMsg.CONNECTED &&
            consult.state != CallStateMsg.HELD_BY_ME
        ) {
            throw VpFlutterError("invalid_state", "Both calls must be up")
        }
        held.transferring = true
        held.intent = Mapping.LocalIntent.HANGUP
        if (held.call.transferToAnother(consult.call) != 0) {
            held.transferring = false
            held.intent = null
            throw VpFlutterError("invalid_state", "Transfer failed")
        }
        held.state = CallStateMsg.TRANSFERRING
        emitCall(held)
        log("call ${held.id} attended transfer via ${consult.id}")
    }

    /** Local 3-way: liblinphone mixes both calls on this device. */
    fun merge(callIdA: String, callIdB: String) {
        val c = requireCore()
        val a = tracked(callIdA)
        val b = tracked(callIdB)
        if (callIdA == callIdB) throw VpFlutterError("invalid_state", "Same call")
        val up = setOf(CallStateMsg.CONNECTED, CallStateMsg.HELD_BY_ME)
        if (a.state !in up || b.state !in up) throw VpFlutterError("invalid_state", "Both calls must be up")
        val existing = a.call.conference ?: b.call.conference
        // Before anything is touched: refused, both calls stay as they are.
        val plan = MergeRule.plan(leg(a), leg(b), calls.values.map { leg(it) })
        log("merge ${a.id} ${b.id} check: ${plan.log}")
        plan.refusal?.let {
            log("merge ${a.id} ${b.id} refused: $it")
            throw VpFlutterError("invalid_state", it)
        }
        val (first, second) = if (plan.reversed) b to a else a to b
        merging = true
        try {
            if (existing != null) {
                val other = if (a.call.conference == null) a.call else b.call
                if (existing.addParticipant(other) != 0) throw VpFlutterError("invalid_state", "Merge failed")
            } else {
                val params = c.createConferenceParams(null)
                params.isVideoEnabled = false
                params.isAudioEnabled = true
                params.isLocalParticipantEnabled = true
                val conference = c.createConferenceWithParams(params)
                    ?: throw VpFlutterError("invalid_state", "Merge failed")
                // One call at a time, each 0 on success, as above. The plural
                // addParticipants passes liblinphone's bool straight through (1 on
                // success), so `!= 0` threw on every merge that worked (3423 item 1).
                // liblinphone's plural adds the calls one by one too.
                for (call in arrayOf(first.call, second.call)) {
                    if (conference.addParticipant(call) != 0) throw VpFlutterError("invalid_state", "Merge failed")
                }
            }
            // Two that were both on hold: nobody has taken us in. As on the iPhone.
            if (!emergencySeen) first.call.conference?.let { if (!it.isIn) it.enter() }
        } finally {
            merging = false
        }
        log("merge ${a.id} ${b.id}")
        emitMerges()
    }

    /**
     * In the conference this phone mixes. The first test is liblinphone's own: a
     * call that has come out of a conference may still name it. As on the iPhone.
     */
    private fun isMerged(call: Call): Boolean =
        call.params.localConferenceMode && call.conference?.state == Conference.State.Created

    private fun mergeOf(call: Call): MergeState = when {
        !isMerged(call) -> MergeState.NONE
        merging || call.conference?.isIn == true -> MergeState.JOINED
        else -> MergeState.LEFT
    }

    private fun followMerge(t: Tracked) {
        val pause = t.mergeHold.follow(mergeOf(t.call), t.call.state, emergencySeen)
        // Apart from the user's own Mute, which is the Core's.
        if (t.isMuted != t.mergeHold.isMuted) {
            t.isMuted = t.mergeHold.isMuted
            t.call.microphoneMuted = t.isMuted
        }
        // Not from inside liblinphone's callback.
        if (pause) main.post { pauseHeld(t) }
    }

    private fun pauseHeld(t: Tracked) {
        if (stateIfUp(t) != Call.State.StreamsRunning || !t.mergeHold.isMuted || t.call.pause() == 0) return
        main.postDelayed({ pauseHeld(t) }, 1_000)
    }

    /**
     * What changes without a state of liblinphone's: who is in a merge, that we have left
     * it or are back, and a hold that waits. [but] is told by its own change. All of them
     * first, and then the news: Telecom hears of the whole.
     */
    private fun emitMerges(but: Tracked? = null) {
        val changed = calls.values.filter { t ->
            if (t === but || t.state == CallStateMsg.ENDED) return@filter false
            followMerge(t)
            val state = if (t.mergeHold.isOn == t.saidHold || t.transferring) t.state else Mapping.callState(t.call.state)?.let(t.mergeHold::shown) ?: t.state
            // Its own change to ended is still to come.
            if (state == CallStateMsg.ENDED || state == t.state && isMerged(t.call) == t.saidMerged) return@filter false
            t.state = state
            true
        }
        changed.forEach(::emitCall)
    }

    /** From a headset or a car: a merged call ends for everybody, as with the app's Hang up. */
    private fun hangupFromOutside(callId: String) {
        val merged = calls.values.filter { it.state != CallStateMsg.ENDED && isMerged(it.call) }.map { it.id }
        MergeRule.hangUp(callId, merged, emergencySeen).forEach { hangup(it) }
    }

    /**
     * From Telecom: a headset, a car, or a mobile call that is answered. It asks once, so
     * a call that can't be held at this moment is held as soon as it can.
     */
    private fun holdFromOutside(callId: String) {
        try {
            hold(callId)
        } catch (e: VpFlutterError) {
            val t = calls[callId]
            if (emergencySeen || t == null || t.state != CallStateMsg.CONNECTED && t.state != CallStateMsg.HELD_BY_REMOTE) throw e
            holdLater(t)
            emitMerges()
        }
    }

    private fun leg(t: Tracked) =
        MergeRule.Leg(t.id, party(t.call), t.call.conference != null, t.state == CallStateMsg.ENDED)

    /** The far end of [call], for [MergeRule]. */
    private fun party(call: Call): MergeRule.Party {
        val remote = call.remoteAddress
        return MergeRule.Party(
            user = remote.username,
            host = remote.domain,
            port = remote.port,
            displayName = remote.displayName,
            contact = call.remoteContactAddress?.let { "${it.username.orEmpty()}@${it.domain.orEmpty()}:${it.port}" },
        )
    }

    // ---------------------------------------------------------------- audio

    fun setAudioRoute(route: AudioRouteMsg) {
        // With a Telecom connection up, Telecom owns the route (Bluetooth, car).
        if (TelecomBridge.requestRoute(route)) return
        applyLinphoneRoute(route)
        emitAudio()
    }

    private fun applyLinphoneRoute(route: AudioRouteMsg) {
        val c = requireCore()
        val devices = c.audioDevices
        val out = Mapping.deviceTypes(route).firstNotNullOfOrNull { type ->
            devices.firstOrNull { it.type == type && it.hasCapability(AudioDevice.Capabilities.CapabilityPlay) }
        } ?: throw VpFlutterError("invalid_state", "Audio route not available")
        val input = when (route) {
            AudioRouteMsg.BLUETOOTH, AudioRouteMsg.WIRED_HEADSET ->
                devices.firstOrNull { it.id == out.id && it.hasCapability(AudioDevice.Capabilities.CapabilityRecord) }
            else -> null
        } ?: devices.firstOrNull {
            it.type == AudioDevice.Type.Microphone && it.hasCapability(AudioDevice.Capabilities.CapabilityRecord)
        }
        c.outputAudioDevice = out
        input?.let { c.inputAudioDevice = it }
        for (t in calls.values) {
            if (t.state == CallStateMsg.ENDED) continue
            t.call.outputAudioDevice = out
            input?.let { t.call.inputAudioDevice = it }
        }
    }

    private var telecomAudio: AudioMsg? = null

    /** The sound's route as last heard (liblinphone's device, or Telecom's): [updateProximity] reads it. */
    private var audioRoute: AudioRouteMsg = AudioRouteMsg.EARPIECE

    /** B993: the screen off at the cheek ([ProximityScreen]), made with the first context. */
    private var proximity: ProximityScreen? = null

    private fun updateProximity() {
        // Never in the way: a wake-lock throw (a SecurityException, an OEM PowerManager
        // error) is logged and goes no further, so the call event still reaches the app,
        // a waiting call still rings and stopCore still clears the secrets.
        ProximityScreen.guarded({ log(it) }) {
            val p = proximity ?: appContext?.let { ProximityScreen.forContext(it) }?.also { proximity = it } ?: return@guarded
            p.update(calls.values.map { it.state }, audioRoute)
        }
    }

    private fun followTelecom(route: AudioRouteMsg) {
        runCatching { applyLinphoneRoute(if (route == AudioRouteMsg.CAR) AudioRouteMsg.BLUETOOTH else route) }
    }

    private fun emitAudio() {
        if (TelecomBridge.hasConnections) telecomAudio?.let { msg -> listeners.forEach { it.onAudio(msg) }; return }
        val c = core ?: return
        val devices = c.audioDevices
        val available = devices
            .filter { it.hasCapability(AudioDevice.Capabilities.CapabilityPlay) }
            .mapNotNull { Mapping.route(it.type) }
            .distinct()
        val current = (c.currentCall?.outputAudioDevice ?: c.outputAudioDevice)?.let { Mapping.route(it.type) }
            ?: AudioRouteMsg.EARPIECE
        audioRoute = current
        updateProximity()
        val msg = AudioMsg(current, available)
        listeners.forEach { it.onAudio(msg) }
    }

    private var ticks = 0

    private val levelTick = object : Runnable {
        override fun run() {
            val c = core ?: return
            val call = c.currentCall
            if (call != null && call.state == Call.State.StreamsRunning) {
                val level = if (c.isMicEnabled) call.recordVolume.toDouble() else SILENCE_DBM0
                listeners.forEach { it.onInputLevel(level) }
            }
            if (++ticks % QUALITY_EVERY_TICKS == 0) emitQuality()
            main.postDelayed(this, LEVEL_INTERVAL_MS)
        }
    }

    // ---------------------------------------------------------------- Telecom and push

    val hasLiveCall: Boolean get() = calls.values.any { it.state != CallStateMsg.ENDED }

    /** A tracked call's state, or null if it isn't tracked (main thread). */
    fun callState(callId: String): CallStateMsg? = calls[callId]?.state

    /** Another call is ringing, being dialled or up (not ended). */
    fun hasOtherLiveCall(callId: String): Boolean = calls.values.any { it.id != callId && it.state != CallStateMsg.ENDED }

    /** Another call is connected, held or being transferred: [callId] would be a waiting call. */
    fun hasOtherCallUp(callId: String): Boolean = calls.values.any {
        it.id != callId && (it.state == CallStateMsg.CONNECTED || it.state == CallStateMsg.HELD_BY_ME ||
            it.state == CallStateMsg.HELD_BY_REMOTE || it.state == CallStateMsg.TRANSFERRING)
    }

    /**
     * Answer from the notification is on its way: the service keeps "Call in
     * progress" while the notification goes, rather than flashing "Ready".
     */
    fun markAnswering(callId: String) {
        val t = calls[callId] ?: return
        if (t.state != CallStateMsg.INCOMING) return
        t.answering = true
        updateService()
    }

    /** Engine commands from the system UI, headsets and cars, through Telecom. */
    private val telecomControl = object : TelecomBridge.Control {
        override fun execute(command: EngineCommand) {
            try {
                when (command) {
                    is EngineCommand.Answer -> answer(command.callId)
                    is EngineCommand.Decline -> decline(command.callId)
                    is EngineCommand.Hangup -> hangupFromOutside(command.callId)
                    is EngineCommand.Hold -> holdFromOutside(command.callId)
                    is EngineCommand.Resume -> resume(command.callId)
                    is EngineCommand.Dtmf -> sendDtmf(command.callId, command.digits)
                }
            } catch (e: VpFlutterError) {
                log("system command refused: ${e.code}")
            }
        }

        override fun onTelecomAudio(route: AudioRouteMsg, available: List<AudioRouteMsg>) {
            // Keep liblinphone's devices in step with Telecom's route.
            followTelecom(route)
            val msg = AudioMsg(route, available)
            telecomAudio = msg
            audioRoute = route
            updateProximity()
            listeners.forEach { it.onAudio(msg) }
        }

        override fun onTelecomRefused(callId: String, incoming: Boolean) {
            val t = calls[callId] ?: return
            log("call $callId refused by Telecom")
            runCatching { if (incoming) decline(callId) else hangup(callId) }
            if (!incoming) t.intent = Mapping.LocalIntent.HANGUP
        }
    }

    /**
     * An `incoming_call` push: start the service and Core if they aren't, then
     * register with the stored account (same pn-prid), or refresh the
     * registration that is already there, so the platform relays the INVITE.
     */
    fun wakeForPush(context: Context) {
        requestStart(context, byApp = false) { error ->
            if (error != null) {
                log("push wake failed: ${error.javaClass.simpleName}")
                return@requestStart
            }
            // call_cancelled may have come while the service was starting.
            if (!startedByApp && !VpPush.get(context).wakeInProgress) {
                log("push wake no longer wanted")
                return@requestStart
            }
            val now = System.currentTimeMillis()
            val acc = account
            if (acc != null) {
                if (registerIsOut(acc)) {
                    // Refused, it would be refused twice; taken, it brings the call.
                    log("push wake: a REGISTER is on its way")
                } else if (hold.refreshUnlessHeld { acc.refreshRegister() }) {
                    log("push wake: registration refreshed")
                } else if (RegisterHold.mayTryForPush(running?.refusedAtMillis, now)) {
                    // Still paused, so this one alone goes out.
                    acc.refreshRegister()
                    log("push wake: refused a while ago, tried once more")
                } else {
                    log("push wake: not refreshed, the edge refused this account's password a short time ago")
                }
                return@requestStart
            }
            val record = CredentialStore(context).load()
            if (record == null) {
                log("push wake: no stored account")
                return@requestStart
            }
            if (!RegisterHold.mayTryForPush(record.refusedAtMillis, now)) {
                log("push wake: the stored account was refused a short time ago")
                return@requestStart
            }
            try {
                registerStored(record)
                log("push wake: registering")
            } catch (e: VpFlutterError) {
                log("push wake: register refused ${e.code}")
            }
        }
    }

    // ---------------------------------------------------------------- background registration

    /** The Core a [refreshInBackground] created with no service, and who stops it ([HeadlessCore]). */
    private val headless = HeadlessCore(
        scheduler = { delay, task ->
            val r = Runnable { task() }
            main.postDelayed(r, delay)
            Cancellable { main.removeCallbacks(r) }
        },
        actions = object : HeadlessCore.Actions {
            override fun stopCore() = this@LinphoneEngine.stopCore()
            override fun declineCalls() {
                declineRinging()
            }
            override fun hasConnectedCall() = calls.values.any {
                it.state != CallStateMsg.ENDED && (it.connectedAt != null || it.answering || it.state == CallStateMsg.CONNECTED)
            }
            override fun log(message: String) = this@LinphoneEngine.log(message)
        },
    )
    private var backgroundDone: ((BackgroundRegistration.Outcome) -> Unit)? = null

    /** The password the job registered with, and whether it retried with a newer one. */
    private var backgroundPassword: String? = null
    private var backgroundRetried = false

    /**
     * 480 for every call nobody has answered on this device, before its Core
     * stops: a bare stop ends them with a 603, and a 6xx has the edge cancel
     * the user's other devices. This phone is going away, and 486 is the user's
     * own no; the platform treats both as busy today, so nothing depends on it.
     */
    private fun declineRinging(intent: Mapping.LocalIntent? = null) {
        for (t in calls.values.toList()) {
            val ptr = t.call.nativePointer
            if (t.state == CallStateMsg.ENDED || ptr in refused || !isUnanswered(t.call)) continue
            if (t.intent == null) t.intent = intent
            if (t.call.decline(Reason.TemporarilyUnavailable) == 0) {
                refused[ptr] = t.call
            } else {
                logLine("ERROR", "call ${t.id} could not be refused")
            }
        }
    }

    /** Refused by [declineRinging], by native pointer, until the Core stops or they are released. */
    private val refused = mutableMapOf<Long, Call>()

    /**
     * After a phone restart or an app update ([ReregisterWorker]): register
     * the stored account once, with [fcmToken] as its pn-prid when it
     * changed. With nothing running, the Core is created here without the
     * foreground service and stopped again once the edge has answered (the
     * binding stays: unregister-at-stop is off). A service that starts in
     * the meantime (a push, the app) takes that Core over ([HeadlessCore]).
     * A new pn-prid is noted as not yet sent to the API ([PushTokenFlag]).
     * [done] runs on the main thread, once.
     */
    fun refreshInBackground(context: Context, fcmToken: String?, done: (BackgroundRegistration.Outcome) -> Unit) {
        attach(context)
        if (backgroundDone != null) {
            done(BackgroundRegistration.Outcome.ENGINE_STARTING)
            return
        }
        val app = context.applicationContext
        val store = CredentialStore(app)
        val record = runCatching { store.load() }.getOrNull()
        val engine = BackgroundRegistration.EngineState(
            coreUp = core != null,
            accountUp = account != null,
            stopped = lifecycle.state == EngineLifecycle.State.STOPPED,
            running = lifecycle.state == EngineLifecycle.State.RUNNING && service != null,
        )
        if (account == null && record != null &&
            !RegisterHold.mayTryForPush(record.refusedAtMillis, System.currentTimeMillis())
        ) {
            log("background registration: the stored account was refused a short time ago")
            done(BackgroundRegistration.Outcome.REFUSED)
            return
        }
        when (val plan = BackgroundRegistration.plan(record, store.exists(), engine, fcmToken)) {
            BackgroundRegistration.Plan.NoAccount -> done(BackgroundRegistration.Outcome.NO_ACCOUNT)
            BackgroundRegistration.Plan.Unreadable -> {
                log("background registration: stored account unreadable")
                done(BackgroundRegistration.Outcome.FAILED)
            }
            BackgroundRegistration.Plan.LeaveToEngine -> {
                log("background registration: engine starting, checked again later")
                done(BackgroundRegistration.Outcome.ENGINE_STARTING)
            }
            is BackgroundRegistration.Plan.RegisterOnRunning -> {
                // The app's register failed after its POST: the stored account has
                // the rotated password. Registered on the service's Core, and the
                // job waits for the edge's answer like a Core of its own.
                val r = plan.record
                backgroundDone = done
                backgroundPassword = r.password
                backgroundRetried = false
                try {
                    registerStored(r)
                    if (r.pushPrid != record?.pushPrid) PushTokenFlag.setUnsent(app)
                    log("background registration: registering on the running engine")
                } catch (e: VpFlutterError) {
                    log("background registration: register refused ${e.code}")
                    endBackgroundRefresh(BackgroundRegistration.Outcome.REFUSED)
                } catch (t: Throwable) {
                    log("background registration failed: ${t.javaClass.simpleName}")
                    endBackgroundRefresh(BackgroundRegistration.Outcome.FAILED)
                }
            }
            is BackgroundRegistration.Plan.RefreshRunning -> {
                val r = record!!
                val prid = plan.newPrid
                if (prid != null && r.pushProvider != null && r.pushParam != null) {
                    updatePush(r.pushProvider, prid, r.pushParam)
                    PushTokenFlag.setUnsent(app)
                } else {
                    val acc = account?.takeUnless { registerIsOut(it) }
                    if (acc != null && !hold.refreshUnlessHeld { acc.refreshRegister() }) {
                        log("background registration: not refreshed, the account is held (refused)")
                    }
                }
                log("background registration: engine running, refreshed${if (prid != null) " with a new push token" else ""}")
                done(BackgroundRegistration.Outcome.ENGINE_RUNNING)
            }
            is BackgroundRegistration.Plan.Headless -> {
                val r = plan.record
                backgroundDone = done
                backgroundPassword = r.password
                backgroundRetried = false
                try {
                    // The stored device id, so the new Core sends the right +sip.instance.
                    lastInstance = Rules.instanceUuid(r.instanceId)
                    startCore(app)
                    headless.onCoreCreated()
                    registerStored(r)
                    if (r.pushPrid != record?.pushPrid) PushTokenFlag.setUnsent(app)
                    log("background registration: registering without the service")
                } catch (e: VpFlutterError) {
                    log("background registration: register refused ${e.code}")
                    endBackgroundRefresh(BackgroundRegistration.Outcome.REFUSED)
                } catch (t: Throwable) {
                    log("background registration failed: ${t.javaClass.simpleName}")
                    endBackgroundRefresh(BackgroundRegistration.Outcome.FAILED)
                }
            }
        }
    }

    /** The job's second try with the stored account's newer password; it waits for the edge as before. */
    private fun registerForJob(r: AccountRecord) {
        if (backgroundDone == null) return
        try {
            registerStored(r)
        } catch (e: VpFlutterError) {
            log("background registration: register refused ${e.code}")
            endBackgroundRefresh(BackgroundRegistration.Outcome.REFUSED)
        } catch (t: Throwable) {
            log("background registration failed: ${t.javaClass.simpleName}")
            endBackgroundRefresh(BackgroundRegistration.Outcome.FAILED)
        }
    }

    /**
     * Ends [refreshInBackground]. Its own Core stops only with the engine
     * stopped and no call on it; a service that is starting keeps it
     * ([HeadlessCore]). Main thread; once.
     */
    fun endBackgroundRefresh(outcome: BackgroundRegistration.Outcome) {
        val done = backgroundDone ?: return
        backgroundDone = null
        backgroundPassword = null
        backgroundRetried = false
        headless.onJobEnded(engineStopped = lifecycle.state == EngineLifecycle.State.STOPPED, liveCall = hasLiveCall)
        done(outcome)
    }

    /**
     * A `signed_out` push for this device (its `deviceId` is the stored
     * account's; [PushHandler] decides): forget the account and its stored
     * copy and stop, natively, whether or not Flutter is running. The app
     * still gets the push and shows AppSignedOut.
     */
    fun signOutFromPush(context: Context) {
        // A push may arrive with no Flutter running: nothing has attached the log yet.
        attach(context)
        // The engine stays for a call that is up, not for one that rings.
        val free = calls.values.none { it.state != CallStateMsg.ENDED && !isUnanswered(it.call) }
        declineRinging(Mapping.LocalIntent.HANGUP)
        forgetLocalData(context)
        core?.let { dropAccount(it) }
        account = null
        domain = null
        scrubber.clearSecrets()
        endBackgroundRefresh(BackgroundRegistration.Outcome.NO_ACCOUNT)
        log("signed out by push: account forgotten, engine stops")
        if (free) requestStop(context) {}
    }

    /** After a push wake that brought no call (or `call_cancelled`): stop unless the app started us. */
    fun sleepAfterPush(context: Context) {
        if (startedByApp || hasLiveCall) return
        log("push wake over: engine stops")
        requestStop(context) {}
    }

    /**
     * The account's state as the app sees it. With an account and no network it is a
     * network failure (FU47), also for a Flutter engine that attaches late while offline.
     */
    private fun currentRegistration(
        reachable: Boolean = core?.isNetworkReachable ?: true,
    ): RegistrationMsg = if (account != null && !reachable) {
        RegistrationMsg(RegStateMsg.FAILED, RegFailureMsg.NETWORK)
    } else if (account != null && hold.held) {
        // Held after a refusal: still refused, whatever liblinphone's state.
        RegistrationMsg(RegStateMsg.FAILED, hold.refusal, hold.refusedCode)
    } else when (account?.state) {
        RegistrationState.Ok, RegistrationState.Refreshing -> RegistrationMsg(RegStateMsg.OK, sipCode = 200)
        RegistrationState.Progress -> RegistrationMsg(RegStateMsg.PROGRESS)
        RegistrationState.Failed -> RegistrationMsg(RegStateMsg.FAILED, RegFailureMsg.UNKNOWN)
        RegistrationState.Cleared -> RegistrationMsg(RegStateMsg.CLEARED)
        else -> RegistrationMsg(RegStateMsg.NONE)
    }

    /** Re-sends everything to a Flutter engine that attaches late (after a push wake). */
    fun syncState() {
        emitRegistration(currentRegistration())
        calls.values.filter { it.state != CallStateMsg.ENDED }.forEach { emitCall(it) }
        emitAudio()
    }

    /**
     * MOS hooks (v1.x): liblinphone's RTCP statistics for each connected call.
     * Jitter is the far end's report (ms), loss rates in percent, round trip
     * from RTCP (ms), and liblinphone's 0..5 quality estimate. Not sent anywhere.
     */
    private fun emitQuality() {
        for (t in calls.values) {
            if (t.state != CallStateMsg.CONNECTED) continue
            val stats = runCatching { t.call.audioStats }.getOrNull() ?: continue
            val msg = QualityMsg(
                callId = t.id,
                // No estimate yet (liblinphone gives a negative value): null, never 0.
                quality = t.call.currentQuality.toDouble().takeIf { it >= 0 },
                jitterMs = stats.receiverInterarrivalJitter.toDouble(),
                localLossPercent = stats.localLossRate.toDouble(),
                remoteLossPercent = stats.receiverLossRate.toDouble(),
                roundTripMs = stats.roundTripDelay.toDouble() * 1000,
            )
            listeners.forEach { it.onCallQuality(msg) }
        }
    }

    // ---------------------------------------------------------------- log export

    fun exportLastCallLog(): ByteArray = logFile?.export() ?: ByteArray(0)

    // ---------------------------------------------------------------- call tracking

    private fun track(call: Call): Tracked {
        val ptr = call.nativePointer
        idByPointer[ptr]?.let { id -> calls[id]?.let { return it } }
        val id = CallActionGate.randomCallId()
        val t = Tracked(id, call, call.dir == Call.Dir.Incoming, System.currentTimeMillis())
        calls[id] = t
        idByPointer[ptr] = id
        return t
    }

    private fun readHeaders(t: Tracked) {
        if (!t.incoming || t.hdrCalled != null || t.hdrAlsoRinging != null ||
            t.hdrRepeat != null || t.hdrLastAnswered != null
        ) {
            return
        }
        val remote = t.call.remoteParams ?: return
        t.hdrCalled = remote.getCustomHeader("X-VP-Called")
        t.hdrAlsoRinging = remote.getCustomHeader("X-VP-Also-Ringing")
        t.hdrRepeat = remote.getCustomHeader("X-VP-Repeat")
        t.hdrLastAnswered = remote.getCustomHeader("X-VP-Last-Answered")
    }

    /**
     * Outgoing calls: the caller ID the platform presented, X-VP-Caller-Applied
     * on its 18x or 200 (follow-up 51), from the first reply that carries it.
     * Raw; the Dart side accepts only `withheld` or an E.164 number.
     */
    private fun readApplied(t: Tracked) {
        val value = t.call.remoteParams?.getCustomHeader("X-VP-Caller-Applied")
            ?: t.call.getToHeader("X-VP-Caller-Applied")
        if (!value.isNullOrBlank()) t.hdrCallerApplied = value.take(32)
    }

    private fun snapshot(t: Tracked): CallMsg {
        val c = core
        val call = t.call
        val remote = call.remoteAddress
        val number = remote.username?.takeIf { it.isNotBlank() } ?: "anonymous"
        val name = remote.displayName?.takeIf { it.isNotBlank() }
        val current = if (t.state == CallStateMsg.ENDED) null else call.currentParams
        val tls = account?.params?.transport == TransportType.Tls
        val srtp = current?.mediaEncryption == MediaSecurity.REQUIRED
        return CallMsg(
            id = t.id,
            incoming = t.incoming,
            state = t.state,
            remoteNumber = number,
            remoteName = name,
            startedAtMs = t.startedAt,
            connectedAtMs = t.connectedAt,
            muted = c?.isMicEnabled == false,
            encrypted = tls && srtp && t.connectedAt != null,
            hdAudio = Mapping.isHdCodec(current?.usedAudioPayloadType?.mimeType),
            endReason = t.endReason,
            headerCalled = t.hdrCalled,
            headerAlsoRinging = t.hdrAlsoRinging,
            headerRepeat = t.hdrRepeat,
            headerLastAnswered = t.hdrLastAnswered,
            headerCallerApplied = t.hdrCallerApplied,
            merged = t.state != CallStateMsg.ENDED && isMerged(call),
        )
    }

    /** The app came to the front: the service's notice, if notifications were off when it went up (FU81). */
    fun onAppResumed() {
        service?.repostIfNowAllowed()
    }

    /** The service's notification and types follow the calls ([ServiceNotice]). */
    private fun updateService() {
        service?.update(calls.values.map { ServiceNotice.Call(it.id, it.incoming, it.state, it.answering) }, micGranted())
        // Every call change comes here: the proximity lock follows the calls too.
        updateProximity()
    }

    /** [changed], and every call whose state is another for Telecom because of it ([OneActive]). */
    private fun tellTelecom(changed: Tracked) {
        val legs = calls.values.map { OneActive.Leg(it.id, it.state, isMerged(it.call)) }
        for ((id, state) in oneActive.of(legs, emergencySeen)) {
            val t = calls[id] ?: continue
            if (t.told == CallStateMsg.ENDED || t !== changed && (t.told == null || t.told == state)) continue
            t.told = state
            val msg = snapshot(t).copy(state = state)
            appContext?.let { TelecomBridge.onSnapshot(it, msg) }
            telecomTold?.invoke(msg)
        }
    }

    private fun emitCall(t: Tracked) {
        val msg = snapshot(t)
        t.saidMerged = msg.merged
        t.saidHold = t.mergeHold.isOn
        emergencySeen = calls.values.any { it.state != CallStateMsg.ENDED } &&
            (emergencySeen || Rules.isEmergency(msg.remoteNumber))
        tellTelecom(t)
        updateService()
        // A waiting call rings properly once no other call is up.
        if (msg.state == CallStateMsg.ENDED) appContext?.let { IncomingCallNotifier.ringWaitingCalls(it) }
        listeners.forEach { it.onCall(msg) }
    }

    /**
     * The edge holds a call for a phone it woke, and forks it again for each
     * REGISTER in that time. liblinphone answers no 482: it makes a new call of
     * an INVITE that differs only in its Via branch, and leaves it to the app
     * (call_get_or_create in callbacks.c). As on the iPhone.
     */
    private fun isSecondInvite(call: Call): Boolean {
        val sipId = call.callLog.callId?.takeIf { it.isNotEmpty() } ?: return false
        val now = System.nanoTime() / 1_000_000
        settled.values.removeAll { now - it > SETTLED_MS }
        return sipId in settled || calls.values.any {
            it.incoming && it.state != CallStateMsg.ENDED &&
                it.call.nativePointer != call.nativePointer && it.call.callLog.callId == sipId
        }
    }

    /** 486 on its own branch, so the first call goes on. Not from inside liblinphone's callback. */
    private fun endCopy(call: Call) {
        val ptr = call.nativePointer
        // Its earlier states may have tracked it; nobody has heard of it.
        idByPointer.remove(ptr)?.let { calls.remove(it) }
        copies[ptr] = call
        log("a second INVITE of a call that is here: ending it, the first goes on")
        declineCopy(ptr)
    }

    private fun declineCopy(ptr: Long, afterMs: Long = 0) {
        main.postDelayed({
            val copy = copies[ptr] ?: return@postDelayed
            if (copy.state != Call.State.IncomingReceived && copy.state != Call.State.IncomingEarlyMedia) return@postDelayed
            if (copy.decline(Reason.Busy) != 0) declineCopy(ptr, afterMs = 1_000)
        }, afterMs)
    }

    private fun onCallState(call: Call, state: Call.State) {
        if (call.nativePointer in copies) {
            if (state == Call.State.Released) copies.remove(call.nativePointer)
            return
        }
        if ((state == Call.State.IncomingReceived || state == Call.State.IncomingEarlyMedia) &&
            calls[idByPointer[call.nativePointer]]?.announced != true && isSecondInvite(call)
        ) {
            endCopy(call)
            return
        }
        val t = track(call)
        log("call ${t.id} $state")
        // On hold, in a transfer or ended: keys still waiting are dropped now.
        tones.onCallChanged(t.id)
        if (state == Call.State.Released) {
            refused.remove(call.nativePointer)
            calls.remove(t.id)
            idByPointer.remove(call.nativePointer)
            updateService()
            return
        }
        if (t.state == CallStateMsg.ENDED) return
        if (state == Call.State.IncomingReceived || state == Call.State.IncomingEarlyMedia) {
            readHeaders(t)
            if (!t.announced) {
                t.announced = true
                appContext?.let { ctx ->
                    VpPush.get(ctx).onCallArrived()
                    TelecomBridge.addIncoming(ctx, incomingInfo(t))
                }
                // On the background registration's Core with no service: wait for the push's.
                headless.onIncomingCall(serviceUp = service != null)
            }
        }
        if (!t.incoming && t.hdrCallerApplied == null && state in APPLIED_STATES) readApplied(t)
        // APP13: every checked state is judged, even after the engine has
        // asked for the call to end; early media only once its streams run.
        val endingNow = MediaSecurity.runCheck(
            state,
            post = { r -> main.post(r) },
            stateNow = { stateIfUp(t) },
            judge = { s -> endIfInsecure(t, s) },
        )
        if (endingNow) return
        // A far end's REFER (auto_accept_refer 0: nothing dialled) is an event, not a state: the call stays as it was.
        if (state == Call.State.Referred && !t.transferring) return
        var mapped = Mapping.callState(state) ?: return
        if (mapped == CallStateMsg.CONNECTED && t.connectedAt == null) t.connectedAt = System.currentTimeMillis()
        if (t.transferring && mapped != CallStateMsg.ENDED) mapped = CallStateMsg.TRANSFERRING
        followMerge(t)
        mapped = t.mergeHold.shown(mapped)
        t.state = mapped
        if (mapped == CallStateMsg.ENDED) {
            val ei = call.errorInfo
            t.endReason = Mapping.endReason(
                Mapping.EndFacts(
                    incoming = t.incoming,
                    wasConnected = t.connectedAt != null,
                    localIntent = t.intent,
                    finalState = state,
                    logStatus = call.callLog.status,
                    reason = call.reason,
                    protocol = ei.protocol,
                    protocolCode = ei.protocolCode,
                ),
            )
            log("call ${t.id} ended ${t.endReason}")
            if (t.incoming && (t.intent != null || t.connectedAt != null)) {
                call.callLog.callId?.takeIf { it.isNotEmpty() }?.let { settled[it] = System.nanoTime() / 1_000_000 }
            }
        }
        // First, or Telecom would hear of two active calls: this one may have taken the
        // sound from a merge.
        emitMerges(but = t)
        emitCall(t)
    }

    /** The call's liblinphone state while it is tracked and not ended, else null. */
    private fun stateIfUp(t: Tracked): Call.State? =
        if (calls[t.id] === t && t.state != CallStateMsg.ENDED) t.call.state else null

    /**
     * APP13: media without SRTP is never kept. True when [state] carries
     * media that is not SRTP; the call is then being ended (the End that
     * follows reports EndReason.failed) and [state] is not shown.
     */
    private fun endIfInsecure(t: Tracked, state: Call.State): Boolean {
        val encryption = t.call.currentParams?.mediaEncryption
        log("call ${t.id} $state media encryption $encryption")
        if (MediaSecurity.verdict(state, encryption) != MediaSecurity.Verdict.END) return false
        t.intent = Mapping.LocalIntent.INSECURE_MEDIA
        log("call ${t.id} ending: $state media encryption $encryption, not SRTP (APP13)")
        endInsecureCall(t)
        return true
    }

    /**
     * Ends [t], found with media that is not SRTP. If liblinphone refuses
     * and the call has not ended meanwhile, every call is ended (each marked
     * so its end reason is `failed`); if that is refused too, the error is
     * logged and one retry per call runs every [INSECURE_RETRY_MS] until the
     * call has ended.
     */
    private fun endInsecureCall(t: Tracked) {
        val call = t.call
        val ending = MediaSecurity.endInsecure(
            terminate = { if (isUnanswered(call)) call.decline(Reason.Busy) else call.terminate() },
            stateNow = { call.state },
            beforeTerminateAll = {
                declineRinging()
                calls.values.filter { it.state != CallStateMsg.ENDED }
                    .forEach { it.intent = Mapping.LocalIntent.INSECURE_MEDIA }
            },
            terminateAll = { core?.terminateAllCalls() ?: -1 },
        )
        when (ending) {
            MediaSecurity.Ending.TERMINATED -> {}
            MediaSecurity.Ending.ALREADY_ENDED ->
                log("call ${t.id} terminate refused; the call has already ended")
            MediaSecurity.Ending.ALL_TERMINATED ->
                logLine("ERROR", "call ${t.id} terminate refused; ended every call (APP13)")
            MediaSecurity.Ending.FAILED -> {
                val posted = t.retry.schedule({ r -> main.postDelayed(r, INSECURE_RETRY_MS) }) {
                    if (stateIfUp(t) != null) endInsecureCall(t)
                }
                if (posted) logLine("ERROR", "call ${t.id} terminate and terminateAllCalls refused; retrying (APP13)")
            }
        }
    }

    private val coreListener = object : CoreListenerStub() {
        override fun onAccountRegistrationStateChanged(
            core: Core,
            account: Account,
            state: RegistrationState?,
            message: String,
        ) {
            if (state != null) onRegistrationState(account, state)
        }

        override fun onCallStateChanged(core: Core, call: Call, state: Call.State?, message: String) {
            if (state != null) onCallState(call, state)
        }

        override fun onTransferStateChanged(core: Core, transferred: Call, callState: Call.State?) {
            val id = idByPointer[transferred.nativePointer] ?: return
            val t = calls[id] ?: return
            log("call ${t.id} transfer $callState")
            if (callState == Call.State.Error && t.transferring) {
                t.transferring = false
                t.intent = null
                t.state = Mapping.callState(transferred.state) ?: t.state
                emitCall(t)
            }
        }

        override fun onFirstCallStarted(core: Core) {
            logFile?.beginCall()
            // phoneCall while ringing or dialling; microphone is added once a
            // call is up (the app may be in the background until then).
            updateService()
            main.removeCallbacks(levelTick)
            main.post(levelTick)
        }

        override fun onLastCallEnded(core: Core) {
            main.removeCallbacks(levelTick)
            updateService()
            // A few seconds more so the call's teardown is in the log.
            main.postDelayed({ logFile?.endCall() }, 3000)
            // A background registration's Core no service took over stops now (posted: not in its own callback).
            main.post { headless.onLastCallEnded() }
        }

        override fun onAudioDevicesListUpdated(core: Core) = emitAudio()

        override fun onAudioDeviceChanged(core: Core, audioDevice: AudioDevice) = emitAudio()

        override fun onNetworkReachable(core: Core, reachable: Boolean) {
            log("network reachable $reachable")
            // FU47: liblinphone leaves the account Ok (or None) when the network goes,
            // so nothing told the app it was offline. Say so as a network failure, and
            // when the network is back, re-send the account's real state so the
            // banner clears even if no REGISTER follows.
            // With no account (signed out), NONE: a banner from before the sign-out goes.
            emitRegistration(currentRegistration(reachable))
        }
    }
}
