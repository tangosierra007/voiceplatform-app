package au.com.voiceplatform.vp_linphone

/**
 * Stops the engine re-sending a SIP password the edge has refused.
 *
 * After a 401, 407 or 403 on REGISTER, liblinphone's refresher sends the
 * same credentials again about once a minute (up to twice each time) for as
 * long as the Core runs. The edge bans an address after repeated failed
 * sign-ins, and an office shares one public address, so one phone with a
 * stale password could get every phone in that office banned.
 *
 * So a refusal ([isRefusal]) pauses the account ([pause]: the engine's
 * `Account.pauseRegister()`), and the engine's own refreshes (a push wake, a
 * new push token, the re-registration job) go through [refreshUnlessHeld]
 * and leave it alone. It is released only by new credentials ([onNewAccount]:
 * the app's register() after its credentials POST, at sign-in, on a return
 * to the foreground or from the status chip's retry) or by a 200 ([onRegistered]).
 *
 * A push alone may try it once more after [REST_MS] ([mayTryForPush]), as on
 * the iPhone: a call is waiting, the edge also says 403 when its own lookup
 * fails, and a phone nobody opens has no other way back. The time is kept with
 * the account ([AccountRecord.refusedAtMillis]), for the next process.
 *
 * A network failure, a timeout, a TLS error and the rest are not refusals:
 * liblinphone keeps retrying them as before.
 *
 * Free of Android and liblinphone types, for JVM tests (task 3445).
 */
class RegisterHold(private val pause: () -> Unit) {

    /** The refusal holding the account, or null when it isn't held. */
    var refusal: RegFailureMsg? = null
        private set

    /** The refusal's SIP status code, when there was one. */
    var refusedCode: Long? = null
        private set

    val held: Boolean get() = refusal != null

    /**
     * A Failed registration of the live account. A refusal holds the account
     * and pauses it; returns true then. Anything else changes nothing, so a
     * network failure while held leaves it held.
     */
    fun onFailed(failure: RegFailureMsg, sipCode: Long?): Boolean {
        if (!isRefusal(failure)) return false
        refusal = failure
        refusedCode = sipCode
        pause()
        return true
    }

    /** The edge took the account (200): nothing is held. */
    fun onRegistered() = release()

    /** A new account (new credentials), or none: a hold belonged to the old one. */
    fun onNewAccount() = release()

    /** May the engine refresh the live account by itself? */
    fun mayRefresh(): Boolean = !held

    /** Runs [refresh] unless the account is held; returns whether it ran. */
    fun refreshUnlessHeld(refresh: () -> Unit): Boolean {
        if (held) return false
        refresh()
        return true
    }

    private fun release() {
        refusal = null
        refusedCode = null
    }

    companion object {
        /** Long enough that pushes alone never have an address banned. */
        const val REST_MS = 600_000L

        /** By the phone's clock. Less than nothing: it was put back. */
        fun mayTryForPush(refusedAtMillis: Long?, nowMillis: Long): Boolean =
            refusedAtMillis == null || nowMillis - refusedAtMillis !in 0 until REST_MS

        /** The edge refused the credentials themselves: sending them again can't help. */
        fun isRefusal(failure: RegFailureMsg): Boolean =
            failure == RegFailureMsg.BAD_CREDENTIALS || failure == RegFailureMsg.FORBIDDEN
    }
}
