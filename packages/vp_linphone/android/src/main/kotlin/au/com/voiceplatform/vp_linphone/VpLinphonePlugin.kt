package au.com.voiceplatform.vp_linphone

import android.app.Activity
import android.app.Application
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine

/**
 * Flutter side of the engine: the Pigeon host API delegates to
 * [LinphoneEngine]; engine events go back through [VpLinphoneEventsApi].
 * As [ActivityAware] it reads the incoming-call intents (full-screen intent,
 * notification tap, Answer button) and turns them into UI requests for WS4.
 */
class VpLinphonePlugin : FlutterPlugin, ActivityAware, VpLinphoneHostApi {

    private lateinit var context: Context
    private var events: VpLinphoneEventsApi? = null
    private var scope: CoroutineScope? = null
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null

    private val listener = object : LinphoneEngine.Listener {
        override fun onRegistration(event: RegistrationMsg) = send { it.onRegistration(event) }
        override fun onCall(call: CallMsg) {
            send { it.onCall(call) }
            if (call.state == CallStateMsg.ENDED && !LinphoneEngine.hasLiveCall) showOverLock(false)
            // B989: after the lock-screen flags; moveBackNow checks it was the last call.
            if (call.state == CallStateMsg.ENDED) moveToBackAfterLastCall()
        }
        override fun onAudio(audio: AudioMsg) = send { it.onAudio(audio) }
        override fun onInputLevel(dbm0: Double) = send { it.onInputLevel(dbm0) }
        override fun onCallQuality(quality: QualityMsg) = send { it.onCallQuality(quality) }
    }

    private val pushListener = object : VpPush.AppListener {
        override fun onPush(push: PushMsg) = send { it.onPush(push) }
    }

    private val uiListener = object : TelecomBridge.UiListener {
        override fun onFullScreenIntentDenied(callId: String) = send { it.onFullScreenIntentDenied(callId) }
    }

    /**
     * The app's activity resumed: back from the notifications prompt or from
     * Settings, so the service's notice can show if it was put up while
     * notifications were off (FU81).
     */
    private val resumeCallbacks = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityResumed(a: Activity) {
            if (a === activity) LinphoneEngine.onAppResumed()
        }
        override fun onActivityCreated(a: Activity, state: Bundle?) {}
        // B989: whether the app is in front when a call rings ([AppFront]).
        override fun onActivityStarted(a: Activity) {
            if (a === activity) AppFront.app.activityStarted()
        }
        override fun onActivityPaused(a: Activity) {}
        override fun onActivityStopped(a: Activity) {
            if (a === activity) AppFront.app.activityStopped(screenOn = screenOn())
        }
        override fun onActivitySaveInstanceState(a: Activity, state: Bundle) {}
        override fun onActivityDestroyed(a: Activity) {}
    }

    private val newIntentListener = PluginRegistry.NewIntentListener { intent ->
        handleIntent(intent)
        false
    }

    private fun send(block: suspend (VpLinphoneEventsApi) -> Unit) {
        val api = events ?: return
        // Main.immediate keeps events in order: each send starts in place.
        scope?.launch {
            try {
                block(api)
            } catch (_: VpFlutterError) {
                // No Dart listener (engine detached); nothing to do.
            }
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        events = VpLinphoneEventsApi(binding.binaryMessenger)
        VpLinphoneHostApi.setUp(binding.binaryMessenger, this)
        LinphoneEngine.attach(context)
        LinphoneEngine.addListener(listener)
        VpPush.addAppListener(pushListener)
        TelecomBridge.uiListener = uiListener
        PendingUiRequest.listener = { request ->
            // The app's activity may already exist (backgrounded, then locked):
            // it gets no new intent, so decide the lock screen here too.
            handleIntent(null)
            send {
                it.onUiRequest(request)
                PendingUiRequest.delivered(request)
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        LinphoneEngine.removeListener(listener)
        VpPush.removeAppListener(pushListener)
        if (TelecomBridge.uiListener === uiListener) TelecomBridge.uiListener = null
        PendingUiRequest.listener = null
        VpLinphoneHostApi.setUp(binding.binaryMessenger, null)
        events = null
        scope?.cancel()
        scope = null
    }

    // ---- activity: incoming-call intents

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addOnNewIntentListener(newIntentListener)
        binding.activity.application.registerActivityLifecycleCallbacks(resumeCallbacks)
        handleIntent(binding.activity.intent)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activityBinding?.removeOnNewIntentListener(newIntentListener)
        activity?.application?.unregisterActivityLifecycleCallbacks(resumeCallbacks)
        activityBinding = null
        activity = null
        AppFront.app.activityGone()
    }

    /** False once the screen has gone off (PowerManager.isInteractive); true where it can't be told. */
    private fun screenOn(): Boolean =
        context.getSystemService(PowerManager::class.java)?.isInteractive != false

    /**
     * The launcher activity is exported, so its intent extras are never
     * trusted: the only input is the request [CallActionActivity] (not
     * exported, token-checked) left in process memory. Over the lock screen
     * only as [LockScreenPolicy] allows: the incoming screen while that call
     * rings, the call screen while that call is live.
     */
    @Suppress("UNUSED_PARAMETER")
    private fun handleIntent(intent: Intent?) {
        val request = PendingUiRequest.peek() ?: return
        if (LockScreenPolicy.showOverLock(request.kind, LinphoneEngine.callState(request.callId))) showOverLock(true)
    }

    /** The incoming screen over the lock screen, and the screen on, while a call rings. */
    private fun showOverLock(on: Boolean) {
        val a = activity ?: return
        a.setShowWhenLocked(on)
        a.setTurnScreenOn(on)
    }

    /**
     * B989: the last call ended. If it rang while another app or the lock
     * screen was in front and the user opened it from its notification, the
     * app's task goes to the back, so that app (or the lock screen) shows
     * again, as the phone's own dialler does. The activity isn't finished:
     * the app stays warm, and its tabs are where the app's call flow left
     * them. Only the plugin with the app's activity takes the hand-back (a
     * plugin on another Flutter engine has none); [AppFront.moveBackNow]
     * decides the rest.
     */
    private fun moveToBackAfterLastCall() {
        val a = activity ?: return
        if (!AppFront.app.moveBackNow(liveCall = LinphoneEngine.hasLiveCall)) return
        LinphoneEngine.logLine("TELECOM", "last call ended: back to the app or lock screen in front when it rang")
        a.moveTaskToBack(true)
    }

    // ---- host API

    override suspend fun start() = suspendCancellableCoroutine { cont ->
        LinphoneEngine.requestStart(context, byApp = true) { error ->
            if (error == null) {
                cont.resume(Unit)
            } else {
                cont.resumeWithException(VpFlutterError("invalid_state", "Engine could not start: ${error.javaClass.simpleName}"))
            }
        }
    }

    // Stopping (sign-out, a revocation) ends every call: the app no longer
    // shows over the lock screen.
    override suspend fun stop() = suspendCancellableCoroutine { cont ->
        showOverLock(false)
        LinphoneEngine.requestStop(context) { cont.resume(Unit) }
    }

    override fun register(
        authUsername: String,
        password: String,
        domain: String,
        outboundProxy: String,
        displayName: String,
        expiresSeconds: Long,
        instanceId: String,
        pushProvider: String?,
        pushPrid: String?,
        pushParam: String?,
    ) = ReregisterWork.registerOrQueue(context) {
        LinphoneEngine.register(
            authUsername, password, domain, outboundProxy, displayName,
            AccountSetup.expires(expiresSeconds), instanceId, pushProvider, pushPrid, pushParam,
        )
    }

    override suspend fun unregister() = suspendCancellableCoroutine { cont ->
        // Unregistering alone ends no call: only with none live.
        if (!LinphoneEngine.hasLiveCall) showOverLock(false)
        LinphoneEngine.unregister { cont.resume(Unit) }
    }

    override fun updatePush(provider: String, prid: String, param: String) =
        LinphoneEngine.updatePush(provider, prid, param)

    override fun call(number: String, callerId: String?): String = LinphoneEngine.call(number, callerId)
    override fun answer(callId: String) {
        IncomingCallNotifier.cancel(context, callId)
        LinphoneEngine.answer(callId)
    }
    override fun decline(callId: String) = LinphoneEngine.decline(callId)
    override fun toVoicemail(callId: String, voicemailUser: String) = LinphoneEngine.toVoicemail(callId, voicemailUser)
    override fun hangup(callId: String) {
        // B989: the Hang up tap isn't "working in the app".
        AppFront.app.hungUpFromApp(SystemClock.uptimeMillis())
        LinphoneEngine.hangup(callId)
    }
    override fun hold(callId: String) = LinphoneEngine.hold(callId)
    override fun resume(callId: String) = LinphoneEngine.resume(callId)
    override fun setMuted(muted: Boolean) = LinphoneEngine.setMuted(muted)
    override fun sendDtmf(callId: String, digits: String) = LinphoneEngine.sendDtmf(callId, digits)
    override fun transferBlind(callId: String, target: String) = LinphoneEngine.transferBlind(callId, target)
    override fun transferAttended(callId: String, consultCallId: String) =
        LinphoneEngine.transferAttended(callId, consultCallId)
    override fun merge(callIdA: String, callIdB: String) = LinphoneEngine.merge(callIdA, callIdB)
    override fun setAudioRoute(route: AudioRouteMsg) = LinphoneEngine.setAudioRoute(route)
    override suspend fun exportLastCallLog(): ByteArray = LinphoneEngine.exportLastCallLog()

    override fun syncState() = LinphoneEngine.syncState()
    override fun takePendingPushes(): List<PushMsg> = VpPush.takePending(context)
    override fun takeUiRequest(): UiRequestMsg? = PendingUiRequest.take()
    override fun batteryStatus(): BatteryMsg = VpPush.battery(context)
    override fun openBatteryOptimizationSettings() = VpPush.openBatterySettings(context)
    override fun canUseFullScreenIntent(): Boolean = IncomingCallNotifier.canUseFullScreenIntent(context)
    override fun openFullScreenIntentSettings() = VpPush.openFullScreenIntentSettings(context)

    // True while the lock screen is up, also when the call screen covers it
    // (FU69: a permission prompt then opens behind it).
    override fun isKeyguardLocked(): Boolean =
        context.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
    override fun pushTokenUnsent(): Boolean = PushTokenFlag.isUnsent(context)
    override fun markPushTokenSent() = PushTokenFlag.markSent(context)
}
