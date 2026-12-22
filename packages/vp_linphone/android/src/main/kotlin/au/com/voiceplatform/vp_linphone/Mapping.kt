package au.com.voiceplatform.vp_linphone

import org.linphone.core.AudioDevice
import org.linphone.core.Call
import org.linphone.core.Reason

/**
 * Pure mappings from liblinphone's types to the CallEngine contract, kept free
 * of any native call so they run in JVM unit tests.
 */
object Mapping {

    /** Null means "no change to the snapshot's state" (early updates). */
    fun callState(state: Call.State): CallStateMsg? = when (state) {
        Call.State.IncomingReceived,
        Call.State.PushIncomingReceived,
        Call.State.IncomingEarlyMedia -> CallStateMsg.INCOMING
        Call.State.OutgoingInit,
        Call.State.OutgoingProgress -> CallStateMsg.DIALLING
        Call.State.OutgoingRinging,
        Call.State.OutgoingEarlyMedia -> CallStateMsg.RINGING
        Call.State.Connected,
        Call.State.StreamsRunning,
        Call.State.Updating,
        Call.State.UpdatedByRemote,
        Call.State.Resuming -> CallStateMsg.CONNECTED
        Call.State.Pausing,
        Call.State.Paused -> CallStateMsg.HELD_BY_ME
        Call.State.PausedByRemote -> CallStateMsg.HELD_BY_REMOTE
        Call.State.Referred -> CallStateMsg.TRANSFERRING
        Call.State.Error,
        Call.State.End,
        Call.State.Released -> CallStateMsg.ENDED
        Call.State.Idle,
        Call.State.EarlyUpdating,
        Call.State.EarlyUpdatedByRemote -> null
    }

    /** What this device asked for, so the end reason says so. */
    enum class LocalIntent {
        HANGUP,
        DECLINE,
        TO_VOICEMAIL,

        /** Ended by the engine: its media was not SRTP (APP13). */
        INSECURE_MEDIA,
    }

    data class EndFacts(
        val incoming: Boolean,
        val wasConnected: Boolean,
        val localIntent: LocalIntent?,
        val finalState: Call.State,
        val logStatus: Call.Status?,
        val reason: Reason?,
        /** SIP status of the failure or the Reason header's cause. */
        val protocol: String?,
        val protocolCode: Int,
    )

    fun endReason(f: EndFacts): EndReasonMsg {
        when (f.localIntent) {
            LocalIntent.DECLINE -> return EndReasonMsg.DECLINED
            LocalIntent.TO_VOICEMAIL -> return EndReasonMsg.TO_VOICEMAIL
            LocalIntent.HANGUP -> return EndReasonMsg.LOCAL
            LocalIntent.INSECURE_MEDIA -> return EndReasonMsg.FAILED
            null -> {}
        }
        // 488 Not Acceptable Here: an offer without SRTP refused here, or our
        // SRTP-only offer refused by the far end (APP13). Never "remote".
        if (f.reason == Reason.NotAcceptable || f.protocolCode == MediaSecurity.NOT_ACCEPTABLE) {
            return EndReasonMsg.FAILED
        }
        // CANCEL with Reason: SIP;cause=200;text="Call completed elsewhere".
        if (f.incoming && !f.wasConnected &&
            (f.logStatus == Call.Status.AcceptedElsewhere ||
                (f.protocol.equals("SIP", ignoreCase = true) && f.protocolCode == 200))
        ) {
            return EndReasonMsg.ANSWERED_ELSEWHERE
        }
        if (f.logStatus == Call.Status.DeclinedElsewhere) return EndReasonMsg.DECLINED
        val code = f.protocolCode
        if (f.reason == Reason.Busy || code == 486 || code == 600) return EndReasonMsg.BUSY
        if (f.reason == Reason.Declined || code == 603) return EndReasonMsg.DECLINED
        if (!f.incoming && !f.wasConnected &&
            (f.reason == Reason.NotAnswered || code == 480 || code == 408)
        ) {
            return EndReasonMsg.NO_ANSWER
        }
        if (f.reason == Reason.IOError || f.reason == Reason.NoResponse || code == 503) {
            return if (f.wasConnected) EndReasonMsg.NETWORK_LOST else EndReasonMsg.FAILED
        }
        if (f.finalState == Call.State.Error) return EndReasonMsg.FAILED
        return EndReasonMsg.REMOTE
    }

    fun registrationFailure(code: Int, reason: Reason?, phrase: String?): RegFailureMsg {
        val p = phrase?.lowercase().orEmpty()
        return when {
            code == 401 || code == 407 || reason == Reason.Unauthorized -> RegFailureMsg.BAD_CREDENTIALS
            code == 403 || reason == Reason.Forbidden -> RegFailureMsg.FORBIDDEN
            "tls" in p || "certificate" in p || "handshake" in p -> RegFailureMsg.TLS
            code == 408 || code == 504 || reason == Reason.NoResponse || reason == Reason.ServerTimeout -> RegFailureMsg.TIMEOUT
            code == 503 || reason == Reason.IOError -> RegFailureMsg.NETWORK
            else -> RegFailureMsg.UNKNOWN
        }
    }

    /** Opus first, then G.722, PCMA, PCMU (decision 135); telephone-event for RFC 4733. */
    val PREFERRED_CODECS = listOf("opus", "G722", "PCMA", "PCMU")

    /**
     * Given the payload types' mime types in liblinphone's order, returns the
     * new order as indices into [mimeTypes], each with whether it is enabled.
     * Preferred codecs come first in [PREFERRED_CODECS] order, then
     * telephone-event (enabled), then everything else (disabled).
     */
    fun codecPlan(mimeTypes: List<String>): List<Pair<Int, Boolean>> {
        val plan = mutableListOf<Pair<Int, Boolean>>()
        val used = mutableSetOf<Int>()
        for (want in PREFERRED_CODECS) {
            mimeTypes.forEachIndexed { i, m ->
                if (i !in used && m.equals(want, ignoreCase = true)) {
                    plan += i to true
                    used += i
                }
            }
        }
        mimeTypes.forEachIndexed { i, m ->
            if (i !in used && m.equals("telephone-event", ignoreCase = true)) {
                plan += i to true
                used += i
            }
        }
        mimeTypes.indices.filter { it !in used }.forEach { plan += it to false }
        return plan
    }

    fun isHdCodec(mimeType: String?): Boolean =
        mimeType != null && (mimeType.equals("opus", true) || mimeType.equals("G722", true))

    fun route(type: AudioDevice.Type): AudioRouteMsg? = when (type) {
        AudioDevice.Type.Earpiece -> AudioRouteMsg.EARPIECE
        AudioDevice.Type.Speaker -> AudioRouteMsg.SPEAKER
        AudioDevice.Type.Bluetooth,
        AudioDevice.Type.BluetoothA2DP,
        AudioDevice.Type.HearingAid -> AudioRouteMsg.BLUETOOTH
        AudioDevice.Type.Headset,
        AudioDevice.Type.Headphones,
        AudioDevice.Type.GenericUsb -> AudioRouteMsg.WIRED_HEADSET
        else -> null
    }

    /** Device types to try for a route, best first. */
    fun deviceTypes(route: AudioRouteMsg): List<AudioDevice.Type> = when (route) {
        AudioRouteMsg.EARPIECE -> listOf(AudioDevice.Type.Earpiece)
        AudioRouteMsg.SPEAKER -> listOf(AudioDevice.Type.Speaker)
        AudioRouteMsg.BLUETOOTH -> listOf(
            AudioDevice.Type.Bluetooth, AudioDevice.Type.HearingAid, AudioDevice.Type.BluetoothA2DP,
        )
        AudioRouteMsg.WIRED_HEADSET -> listOf(
            AudioDevice.Type.Headset, AudioDevice.Type.Headphones, AudioDevice.Type.GenericUsb,
        )
        // Android Auto arrives with Telecom (3.2); liblinphone alone can't route to it.
        AudioRouteMsg.CAR -> emptyList()
    }
}

/** Dial-string rules. */
object Rules {
    /**
     * A mirror of the contract's `isEmergencyNumber()` (packages/call_engine),
     * which stays the one rule. First only the ASCII digits and `+`, `*` and
     * `#` are kept (the same characters as the Dart rule). Then every leading
     * caller-ID prefix (1831, 1832, #31#, *31#; "1831 1831 000" too) is
     * dropped, and, each at most once: only the digits count; a 0011 or 00 in
     * front of 61, then 61
     * itself, are read past; after an international form (+61, 0061,
     * 0011 61) a leftover 00 is 000; a trunk 0 is dropped; and what is left
     * must be exactly 000, 112 or 106. The Dart engine refuses these before
     * anything reaches Kotlin; this copy is the native backstop so no INVITE
     * can ever be sent for one. Both are tested against the same table,
     * `test/fixtures/emergency_numbers.txt`.
     *
     * The rule reads the number as typed and also as [dialString] dials it;
     * either one being an emergency number is enough, so this only adds forms.
     * "18+31 000" dials 1831000, which the platform routes as 000 (CLAUDE.md
     * rule 8), so it is refused here too.
     */
    fun isEmergency(number: String): Boolean = ruleOn(number) || ruleOn(dialString(number))

    /** The emergency rule on one reading of the number (see [isEmergency]). */
    private fun ruleOn(number: String): Boolean {
        val kept = number.filter { it in '0'..'9' || it == '+' || it == '*' || it == '#' }
        var rest = kept
        while (CALLER_ID_PREFIX.containsMatchIn(rest)) {
            rest = rest.replaceFirst(CALLER_ID_PREFIX, "")
        }
        var d = rest.filter { it in '0'..'9' }
        var international = rest.startsWith("+")
        for (idd in listOf("0011", "00")) {
            if (d.startsWith("${idd}61")) {
                d = d.substring(idd.length)
                international = true
                break
            }
        }
        if (d.startsWith("61")) {
            d = d.substring(2)
            if (international && d == "00") d = "000"
        }
        if (d.length == 4 && d.startsWith("0")) d = d.substring(1)
        return d in EMERGENCY
    }

    private val CALLER_ID_PREFIX = Regex("^(?:[#*]31#|183[12])")

    private val EMERGENCY = setOf("000", "112", "106")

    /**
     * The checks call() makes, in order, as an error code or null to place the
     * call. An emergency number is refused first, before the account, the
     * registration and the microphone (decision 139 as amended): the app never
     * places one; the UI opens the phone's dialler.
     */
    fun callGate(number: String, hasAccount: Boolean, registered: Boolean, micGranted: Boolean): String? {
        if (isEmergency(number)) return "emergency_use_dialler"
        if (!hasAccount) return "not_registered"
        if (!registered) return "not_registered"
        if (!micGranted) return "microphone_denied"
        return null
    }
    /**
     * Keeps ASCII digits 0-9 (as the emergency rule does; other Unicode digits
     * are dropped), `+` (leading only), `*` and `#`; drops everything else.
     */
    fun dialString(number: String): String {
        val trimmed = number.trim()
        val sb = StringBuilder()
        trimmed.forEachIndexed { i, c ->
            when {
                c in '0'..'9' || c == '*' || c == '#' -> sb.append(c)
                c == '+' && sb.isEmpty() && i == trimmed.indexOfFirst { !it.isWhitespace() } -> sb.append(c)
            }
        }
        return sb.toString()
    }

    /** A user part we can put in a SIP URI: an extension, a number, or a feature code. */
    fun isDialable(dial: String): Boolean = dial.isNotEmpty() && dial.length <= 32 &&
        dial.trimStart('+').isNotEmpty() && dial.trimStart('+').all { it in '0'..'9' || it == '*' || it == '#' }

    private val UUID_RE = Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

    /**
     * `urn:uuid:<uuid>` (the contract's instanceId) to the bare lower-case UUID
     * liblinphone keeps in `[misc] uuid`; null if it isn't one.
     */
    fun instanceUuid(instanceId: String): String? {
        val v = instanceId.trim().lowercase()
        if (!v.startsWith("urn:uuid:")) return null
        val bare = v.removePrefix("urn:uuid:")
        return if (UUID_RE.matches(bare)) bare else null
    }

    fun isValidDtmf(digits: String): Boolean =
        digits.isNotEmpty() && digits.length <= 64 && digits.all { it in "0123456789*#ABCDabcd" }
}
