package au.com.voiceplatform.vp_linphone

import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * Task 3445: a refused SIP password is not sent again until new credentials.
 *
 * [Registrar] stands in for liblinphone's account as the planning note
 * describes it (inbox 2026-12-23-0950): after a failure its refresher sends
 * again every minute until the account is paused, and a refresh asked for
 * sends whether or not it is paused. The engine's side is the real
 * [RegisterHold], driven the way LinphoneEngine drives it: Failed goes to
 * `onFailed`, a 200 to `onRegistered`, new credentials to `onNewAccount`,
 * and every refresh of its own (push wakes, a new push token) through
 * `refreshUnlessHeld`.
 */
class RegisterHoldTest {

    private class Registrar(val hold: RegisterHold, var answer: RegFailureMsg?) {
        var paused = false
        var attempts = 0
        var registered = false
        private var retryAt: Long? = null

        /** One REGISTER attempt (the challenge and the answer to the credentials). */
        fun send(now: Long) {
            attempts++
            val failure = answer
            if (failure == null) {
                registered = true
                retryAt = null
                hold.onRegistered()
            } else {
                registered = false
                retryAt = now + MINUTE
                hold.onFailed(failure, codeOf(failure))
            }
        }

        /** liblinphone's refresher: a failed REGISTER is sent again a minute later, unless paused. */
        fun tick(now: Long) {
            val due = retryAt ?: return
            if (!paused && now >= due) send(now)
        }
    }

    /** The live account; new credentials replace it, as register() does. */
    private lateinit var account: Registrar
    private val hold = RegisterHold { account.pauseRegister() }

    private fun Registrar.pauseRegister() {
        paused = true
    }

    private fun newAccount(answer: RegFailureMsg?): Registrar {
        hold.onNewAccount()
        account = Registrar(hold, answer)
        return account
    }

    /**
     * [minutes] of a running engine from [from]: liblinphone's refresher every
     * second, the engine's own refreshes (a push wake every 2 minutes, a new
     * push token at 5) through the hold.
     */
    private fun run(from: Long, minutes: Int) {
        val end = from + minutes * MINUTE
        var t = from + SECOND
        while (t <= end) {
            account.tick(t)
            val since = t - from
            if (since % (2 * MINUTE) == 0L || since == 5 * MINUTE) {
                val now = t
                hold.refreshUnlessHeld { account.send(now) }
            }
            t += SECOND
        }
    }

    @Test
    fun aRefusedPasswordIsNotSentAgainForTenMinutes() {
        for (refusal in listOf(RegFailureMsg.BAD_CREDENTIALS, RegFailureMsg.FORBIDDEN)) {
            val acc = newAccount(refusal)
            acc.send(0)
            assertEquals(1, acc.attempts)
            assertTrue(hold.held)
            assertTrue(acc.paused, "$refusal pauses the account")
            assertEquals(refusal, hold.refusal)
            assertEquals(codeOf(refusal), hold.refusedCode)

            run(0, 10)
            assertEquals(1, acc.attempts, "$refusal: no REGISTER in the next 10 minutes")
            run(10 * MINUTE, 60)
            assertEquals(1, acc.attempts, "$refusal: nor while the app keeps running")
            assertFalse(acc.registered)
        }
    }

    @Test
    fun withoutThePauseTheRefresherWouldHaveSentItEveryMinute() {
        // The fault as it was: the same hold, but nothing pauses liblinphone.
        val bare = RegisterHold {}
        val acc = Registrar(bare, RegFailureMsg.BAD_CREDENTIALS)
        acc.send(0)
        var t = SECOND
        while (t <= 10 * MINUTE) {
            acc.tick(t)
            t += SECOND
        }
        assertEquals(11, acc.attempts, "one at 0, then one a minute: enough for the edge to ban the address")
    }

    @Test
    fun aNetworkFailureIsStillRetried() {
        for (failure in listOf(RegFailureMsg.NETWORK, RegFailureMsg.TIMEOUT, RegFailureMsg.TLS, RegFailureMsg.UNKNOWN)) {
            val acc = newAccount(failure)
            acc.send(0)
            assertFalse(hold.held, "$failure isn't a refusal")
            assertFalse(acc.paused)
            run(0, 10)
            assertTrue(acc.attempts >= 11, "$failure: retried every minute, got ${acc.attempts}")
            assertTrue(hold.mayRefresh())

            // The network is back: the next retry registers.
            acc.answer = null
            run(10 * MINUTE, 1)
            assertTrue(acc.registered, "$failure")
        }
    }

    @Test
    fun newCredentialsResume() {
        val stale = newAccount(RegFailureMsg.BAD_CREDENTIALS)
        stale.send(0)
        run(0, 10)
        assertEquals(1, stale.attempts)

        // The app's register() after its credentials POST: a new account.
        val fresh = newAccount(null)
        assertFalse(hold.held, "new credentials release the hold")
        assertNull(hold.refusal)
        assertNull(hold.refusedCode)
        fresh.send(10 * MINUTE)
        assertTrue(fresh.registered)

        // The engine's own refreshes run again.
        run(10 * MINUTE, 10)
        assertTrue(fresh.attempts > 1, "push wakes refresh it again")
        assertEquals(1, stale.attempts, "the old account sent nothing more")
    }

    @Test
    fun newCredentialsThatAreRefusedTooAreHeldAgain() {
        newAccount(RegFailureMsg.FORBIDDEN).send(0)
        val again = newAccount(RegFailureMsg.BAD_CREDENTIALS)
        again.send(MINUTE)
        assertTrue(hold.held)
        assertTrue(again.paused)
        run(MINUTE, 10)
        assertEquals(1, again.attempts)
    }

    @Test
    fun aLaterNetworkFailureLeavesTheHold() {
        newAccount(RegFailureMsg.BAD_CREDENTIALS).send(0)
        assertFalse(hold.onFailed(RegFailureMsg.NETWORK, 503L))
        assertTrue(hold.held)
        assertEquals(RegFailureMsg.BAD_CREDENTIALS, hold.refusal)
        assertFalse(hold.refreshUnlessHeld { error("must not refresh") })
    }

    @Test
    fun aTwoHundredReleasesTheHold() {
        // liblinphone may register by itself (a network change) and the edge may take it.
        newAccount(RegFailureMsg.BAD_CREDENTIALS).send(0)
        hold.onRegistered()
        assertFalse(hold.held)
        var ran = false
        assertTrue(hold.refreshUnlessHeld { ran = true })
        assertTrue(ran)
    }

    @Test
    fun onlyTheEdgesRefusalsOfTheCredentialsHold() {
        // As Mapping turns liblinphone's answers into failures.
        assertTrue(RegisterHold.isRefusal(Mapping.registrationFailure(401, null, "Unauthorized")))
        assertTrue(RegisterHold.isRefusal(Mapping.registrationFailure(407, null, null)))
        assertTrue(RegisterHold.isRefusal(Mapping.registrationFailure(403, null, "Forbidden")))
        assertFalse(RegisterHold.isRefusal(Mapping.registrationFailure(503, null, "io error")))
        assertFalse(RegisterHold.isRefusal(Mapping.registrationFailure(408, null, null)))
        assertFalse(RegisterHold.isRefusal(Mapping.registrationFailure(0, null, "TLS handshake failed")))
        assertFalse(RegisterHold.isRefusal(Mapping.registrationFailure(500, null, null)))
    }

    // ---------------------------------------------------------------- the engine's wiring

    private val engine = File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt")

    @Test
    fun everyRefreshTheEngineMakesGoesThroughTheHold() {
        val lines = engine.readLines()
        // New credentials updated in place (#107) are the app's register, not
        // one of the engine's own refreshes: that path releases the hold
        // first (newCredentialsUpdatedInPlaceReleaseTheHold).
        val inPlace = lines.indexOfFirst { "private fun updateAccountInPlace(" in it }
        assertTrue(inPlace >= 0, "updateAccountInPlace is in the engine")
        val inPlaceEnd = (inPlace until lines.size).first { lines[it] == "    }" }
        val refreshes = lines.indices.filter { i ->
            val s = lines[i].trim()
            "refreshRegister()" in s && !s.startsWith("*") && !s.startsWith("//") && i !in inPlace..inPlaceEnd
        }
        // updatePush, the push wake (and its one try after a rest), the
        // re-registration job's refresh.
        assertEquals(4, refreshes.size, "refreshRegister() calls: ${refreshes.map { it + 1 }}")
        for (i in refreshes) {
            assertTrue(
                lines.subList(maxOf(0, i - 6), i + 1).any { "hold.refreshUnlessHeld" in it },
                "LinphoneEngine.kt:${i + 1} refreshes outside the hold",
            )
        }
    }

    @Test
    fun theEngineHoldsOnARefusalAndReleasesOnNewCredentials() {
        val src = engine.readText()
        assertTrue(src.contains("hold.onFailed(failure, sipCode)"), "Failed goes to the hold")
        assertTrue(src.contains("acc.pauseRegister()"), "the hold pauses liblinphone's account")
        assertTrue(src.contains("hold.onRegistered()"), "a 200 releases it")
        val drop = src.substringAfter("private fun dropAccount(c: Core) {").substringBefore("\n    }\n")
        assertTrue(drop.contains("hold.onNewAccount()"), "every new account (register) and sign-out releases it")
        assertTrue(
            src.contains("RegistrationMsg(RegStateMsg.FAILED, hold.refusal, hold.refusedCode)"),
            "a late Flutter engine or a network change still sees the refusal",
        )
    }

    @Test
    fun newCredentialsUpdatedInPlaceReleaseTheHold() {
        // #107's same-instance path never reaches dropAccount, so it releases
        // the hold itself, before the new password and its REGISTER (3481).
        val src = engine.readText()
        val inPlace = src.substringAfter("    private fun updateAccountInPlace(").substringBefore("\n    }\n")
        val release = inPlace.indexOf("hold.onNewAccount()")
        val auth = inPlace.indexOf("c.addAuthInfo(auth)")
        val refresh = inPlace.indexOf("acc.refreshRegister()")
        assertTrue(release >= 0, "updateAccountInPlace releases the hold")
        assertTrue(release < auth, "released before the new AuthInfo")
        assertTrue(auth < refresh, "the REGISTER comes last")
    }

    private companion object {
        const val SECOND = 1_000L
        const val MINUTE = 60 * SECOND

        fun codeOf(failure: RegFailureMsg): Long? = when (failure) {
            RegFailureMsg.BAD_CREDENTIALS -> 401L
            RegFailureMsg.FORBIDDEN -> 403L
            RegFailureMsg.NETWORK -> 503L
            RegFailureMsg.TIMEOUT -> 408L
            else -> null
        }
    }

    // ------------------------------------------------------------ a push, after a rest

    @Test
    fun aPushTriesARefusedPasswordOnceInTenMinutes() {
        val at = 1_800_000_000_000
        assertTrue(RegisterHold.mayTryForPush(null, at))
        for (ms in listOf(0L, 1_000L, RegisterHold.REST_MS - 1)) assertFalse(RegisterHold.mayTryForPush(at, at + ms))
        assertTrue(RegisterHold.mayTryForPush(at, at + RegisterHold.REST_MS))
        assertTrue(RegisterHold.mayTryForPush(at, at - 1), "the clock was put back")
        assertEquals(600_000L, RegisterHold.REST_MS, "as EngineLink.refusalRest on the iPhone")
    }

    @Test
    fun aPushToAClosedAppAsksTheStoredRefusal() {
        val engine = File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt").readText()
        val wake = engine.substringAfter("    fun wakeForPush(").substringBefore("\n    }\n")
        val rest = wake.indexOf("mayTryForPush(record.refusedAtMillis, now)")
        assertTrue(rest in 0 until wake.indexOf("registerStored(record)"))
        assertTrue(wake.indexOf("registerIsOut(acc)") in 0 until wake.indexOf("acc.refreshRegister()"))
        val job = engine.substringAfter("    fun refreshInBackground(").substringBefore("\n    }\n")
        assertTrue(job.indexOf("mayTryForPush(record.refusedAtMillis") in 0 until job.indexOf("registerStored(r)"))
    }
}
