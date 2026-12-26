package au.com.voiceplatform.vp_linphone

import java.io.File
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * A second INVITE of a call that is here (another Via branch) is ended before
 * anybody hears of it. liblinphone's Core doesn't load in JVM unit tests, so
 * this reads the engine; the iPhone's EngineOneInviteTests runs the same rule.
 */
class OneInviteTest {
    private val engine =
        File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt").readText()
    private val onCallState =
        engine.substringAfter("    private fun onCallState(").substringBefore("    private fun stateIfUp(")
    private val endCopy = engine.substringAfter("    private fun endCopy(").substringBefore("    private fun onCallState(")

    @Test
    fun aCopyIsFoundBeforeTelecomAndTheAppHearOfIt() {
        val check = onCallState.indexOf("isSecondInvite(call)")
        assertTrue(check > 0)
        assertTrue(onCallState.indexOf("in copies") in 0 until check)
        for (later in listOf("track(call)", "onCallArrived()", "TelecomBridge.addIncoming(", "emitCall(t)")) {
            assertTrue(check < onCallState.indexOf(later), later)
        }
    }

    @Test
    fun onlyItsOwnBranchIsEnded() {
        assertTrue("copy.decline(Reason.Busy)" in endCopy)
        assertTrue("main.postDelayed" in endCopy, "not from inside liblinphone's callback")
        assertTrue("terminateAllCalls" !in endCopy)
    }
}
