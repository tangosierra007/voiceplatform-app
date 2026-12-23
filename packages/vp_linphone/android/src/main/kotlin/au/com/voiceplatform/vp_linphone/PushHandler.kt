package au.com.voiceplatform.vp_linphone

import java.time.Instant

fun interface Cancellable {
    fun cancel()
}

fun interface Scheduler {
    fun schedule(delayMs: Long, task: () -> Unit): Cancellable
}

/**
 * FCM data messages (the contract's PushMessage: `type`, `pushId`, `sentAt`;
 * nothing personal, APP5), free of Android types so the timing runs in JVM
 * tests with a fake clock.
 *
 * - `incoming_call`: wake the engine (foreground service, Core) and
 *   re-register with the same pn-prid, so the platform can relay the held
 *   INVITE. The 8 s budget runs from `sentAt` (from receipt when it is
 *   missing); a later registration is recorded in [WakeLog].
 * - `call_cancelled`: end the wake at once (well inside the 2 s budget)
 *   unless a call is up.
 * - No INVITE within [IDLE_WAKE_MS] of the wake: back to sleep.
 * - `signed_out`: only when its `deviceId` is this phone's own (the stored
 *   account's `+sip.instance`), forget the stored account and stop the engine
 *   natively. A push for another device, or one with no `deviceId` (a
 *   platform before the contract carried it), is never acted on here: a late
 *   push may belong to an earlier sign-in on this phone. Either way it is then
 *   handed to the app, whose `onSignedOutPush` asks the server, so a stale
 *   push changes nothing.
 * - `voicemail`, `message`, `signed_out`, `config`: handed to the app.
 * - Duplicates (same pushId) are dropped.
 */
class PushHandler(
    private val clock: () -> Long,
    private val wallClock: () -> Long,
    private val scheduler: Scheduler,
    private val actions: Actions,
    private val wakeLog: WakeLog,
) {
    interface Actions {
        /** Start the service and Core if needed, then register (or refresh) with the stored account. */
        fun wakeAndRegister()

        /** Stop the engine if nothing but a push wake keeps it running. */
        fun sleep()
        fun hasLiveCall(): Boolean

        /** `signed_out` for this device: forget the stored account and stop the engine. */
        fun signOut()
        fun deliver(push: PushData)

        /**
         * The device id of the stored account (the id in its `+sip.instance`,
         * `urn:uuid:<id>`), or null when nothing is stored.
         */
        fun ownDeviceId(): String? = null

        /** One line for the engine's call log. */
        fun note(message: String) {}
    }

    data class PushData(val type: PushTypeMsg, val pushId: String, val sentAt: String?)

    private class Wake(val pushId: String, val receivedAt: Long, val sentAtEpoch: Long?) {
        var registered = false
        var idle: Cancellable? = null
    }

    private val seen = ArrayDeque<String>()
    private var wake: Wake? = null

    val wakeInProgress: Boolean get() = wake != null

    /** Returns false when the message is not one of ours. */
    fun onMessage(data: Map<String, String?>): Boolean {
        val type = parseType(data["type"]) ?: return false
        val id = data["pushId"]?.takeIf { it.isNotBlank() } ?: return false
        if (id in seen) return true
        seen.addLast(id)
        while (seen.size > DEDUP_SIZE) seen.removeFirst()
        when (type) {
            PushTypeMsg.INCOMING_CALL -> onIncomingCall(id, data["sentAt"])
            PushTypeMsg.CALL_CANCELLED -> onCallCancelled()
            PushTypeMsg.SIGNED_OUT -> {
                when (signedOutFor(data["deviceId"], actions.ownDeviceId())) {
                    SignedOutFor.THIS_DEVICE -> {
                        // Natively first, so a revoked device stops even with no Flutter running.
                        wake?.idle?.cancel()
                        wake = null
                        actions.signOut()
                    }
                    // A late push for an earlier sign-in on this phone: the current
                    // session and its registration stay.
                    SignedOutFor.ANOTHER_DEVICE -> actions.note("signed_out for another device: kept the account")
                    // Nothing to compare: never wiped here. The app asks the server.
                    SignedOutFor.UNKNOWN -> actions.note("signed_out without a device id to compare: left to the app")
                }
                actions.deliver(PushData(type, id, data["sentAt"]))
            }
            else -> actions.deliver(PushData(type, id, data["sentAt"]))
        }
        return true
    }

    private fun onIncomingCall(pushId: String, sentAt: String?) {
        wake?.idle?.cancel()
        val w = Wake(pushId, clock(), parseInstant(sentAt))
        wake = w
        actions.wakeAndRegister()
        w.idle = scheduler.schedule(IDLE_WAKE_MS) {
            if (wake === w) {
                wake = null
                if (!actions.hasLiveCall()) actions.sleep()
            }
        }
    }

    private fun onCallCancelled() {
        wake?.idle?.cancel()
        wake = null
        if (!actions.hasLiveCall()) actions.sleep()
    }

    /** The engine's registration reached 200 OK. */
    fun onRegistered() {
        val w = wake ?: return
        if (w.registered) return
        w.registered = true
        val sinceReceipt = clock() - w.receivedAt
        val sinceSent = w.sentAtEpoch?.let { wallClock() - it }
        if ((sinceSent ?: sinceReceipt) > REGISTER_BUDGET_MS) {
            wakeLog.recordLate(wallClock(), sinceReceipt, sinceSent)
        }
    }

    /** The woken engine got its INVITE: the call's own lifecycle takes over. */
    fun onCallArrived() {
        wake?.idle?.cancel()
        wake = null
    }

    /** Whose `signed_out` push this is, as far as the phone can tell. */
    enum class SignedOutFor { THIS_DEVICE, ANOTHER_DEVICE, UNKNOWN }

    companion object {
        const val REGISTER_BUDGET_MS = 8_000L
        const val IDLE_WAKE_MS = 30_000L
        private const val DEDUP_SIZE = 64

        fun parseType(type: String?): PushTypeMsg? = when (type) {
            "incoming_call" -> PushTypeMsg.INCOMING_CALL
            "call_cancelled" -> PushTypeMsg.CALL_CANCELLED
            "voicemail" -> PushTypeMsg.VOICEMAIL
            "message" -> PushTypeMsg.MESSAGE
            "signed_out" -> PushTypeMsg.SIGNED_OUT
            "config" -> PushTypeMsg.CONFIG
            else -> null
        }

        /**
         * The push's `deviceId` against the stored account's. Either one
         * missing is [SignedOutFor.UNKNOWN]: the native side then leaves the
         * account alone.
         */
        fun signedOutFor(pushDeviceId: String?, ownDeviceId: String?): SignedOutFor {
            val pushed = pushDeviceId?.trim()?.takeIf { it.isNotEmpty() } ?: return SignedOutFor.UNKNOWN
            val own = ownDeviceId?.trim()?.takeIf { it.isNotEmpty() } ?: return SignedOutFor.UNKNOWN
            return if (pushed.equals(own, ignoreCase = true)) SignedOutFor.THIS_DEVICE else SignedOutFor.ANOTHER_DEVICE
        }

        /** The device id in a `+sip.instance` (`urn:uuid:<id>`), or null if it isn't one. */
        fun deviceIdOfInstance(instanceId: String?): String? {
            val s = instanceId?.trim() ?: return null
            if (!s.startsWith(INSTANCE_PREFIX, ignoreCase = true)) return null
            return s.substring(INSTANCE_PREFIX.length).takeIf { it.isNotEmpty() }
        }

        private const val INSTANCE_PREFIX = "urn:uuid:"

        fun parseInstant(s: String?): Long? =
            if (s.isNullOrBlank()) null else runCatching { Instant.parse(s).toEpochMilli() }.getOrNull()
    }
}

/**
 * Registrations that came later than the 8 s budget after a push, for the Me
 * card "Calls may be missed while this phone saves battery" (spec 22,
 * Battery optimisation; 4.4 decides when to show it).
 */
class WakeLog(private val store: Store) {
    interface Store {
        fun load(): List<Long>
        fun save(times: List<Long>)
    }

    fun recordLate(atEpochMs: Long, sinceReceiptMs: Long, sinceSentMs: Long?) {
        val times = (store.load() + atEpochMs).takeLast(MAX)
        store.save(times)
        lastLate = Late(atEpochMs, sinceReceiptMs, sinceSentMs)
    }

    fun lateInLastWeek(nowEpochMs: Long): Int = store.load().count { nowEpochMs - it in 0..WEEK_MS }

    data class Late(val atEpochMs: Long, val sinceReceiptMs: Long, val sinceSentMs: Long?)

    var lastLate: Late? = null
        private set

    /** Sign-out: the phone keeps no wake times. */
    fun forget() {
        store.save(emptyList())
        lastLate = null
    }

    companion object {
        const val WEEK_MS = 7L * 24 * 60 * 60 * 1000
        private const val MAX = 50
    }
}
