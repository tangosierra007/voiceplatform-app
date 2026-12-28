package au.com.voiceplatform.vp_linphone

import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * liblinphone answers 603 when a call that nobody has answered is terminated,
 * and a 6xx on one branch has the edge cancel the user's other phones. Its Core
 * doesn't load in JVM unit tests, so this reads the engine; the iPhone's
 * EngineNo603Tests runs the same rules.
 */
class No603Test {
    private val engine =
        File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt").readText()

    private fun body(signature: String): String {
        val start = engine.indexOf(signature)
        assertTrue(start >= 0, "no $signature")
        return engine.substring(start, engine.indexOf("\n    }\n", start))
    }

    private fun inOrder(text: String, vararg steps: String) {
        var from = 0
        for (step in steps) {
            val at = text.indexOf(step, from)
            assertTrue(at >= 0, "missing or too early: $step")
            from = at + step.length
        }
    }

    @Test
    fun aTerminateIsOnlyForACallThatIsAnsweredOrOurs() {
        // endByUser and endInsecureCall, each behind the check.
        assertEquals(2, Regex("""call\.terminate\(\)""").findAll(engine).count())
        inOrder(body("    private fun endByUser("), "if (!isUnanswered(t.call))", "t.call.terminate()", "decline(Reason.Busy)")
        assertTrue("if (isUnanswered(call)) call.decline(Reason.Busy) else call.terminate()" in engine)
        assertTrue("terminate" !in body("    fun hangup("))
    }

    @Test
    fun ringingCallsAreRefusedBeforeEveryCallIsEnded() {
        assertEquals(2, Regex("""terminateAllCalls\(\)""").findAll(engine).count())
        inOrder(body("    private fun stopCore("), "refuseRinging(c)", "c.terminateAllCalls()", "c.stop()")
        inOrder(body("    private fun endInsecureCall("), "declineRinging()", "terminateAllCalls()")
    }

    @Test
    fun aSignOutRefusesThemFirst() {
        inOrder(body("    fun unregister("), "declineRinging(", "forgetLocalData(")
        inOrder(body("    fun signOutFromPush("), "declineRinging(", "dropAccount(", "if (free) requestStop(")
    }

    @Test
    fun aStopNeverHangs() {
        val wait = body("    private fun refuseRinging(")
        assertTrue("SystemClock.elapsedRealtime() < until" in wait)
        assertTrue("REFUSAL_FLUSH_MS = 500L" in engine)
    }

    @Test
    fun thePhoneThatGoesAwaySays480() {
        assertTrue("decline(Reason.TemporarilyUnavailable)" in body("    private fun declineRinging("))
    }
}
