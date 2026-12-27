package au.com.voiceplatform.vp_linphone

import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * 3423 item 1: a merge that worked threw "Merge failed". The JVM tests
 * build no Core, so this checks the engine's source.
 */
class MergeTest {
    private val engine = File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt").readText()
    private val merge = engine.substringAfter("    fun merge(").substringBefore("    // ----")

    @Test
    fun theEngineNeverUsesThePluralAddWhoseSuccessIsOne() {
        assertFalse("addParticipants(" in engine)
    }

    @Test
    fun eachCallIsAddedWithTheSingularAddCheckedForZero() {
        assertTrue("for (call in arrayOf(first.call, second.call))" in merge)
        assertTrue("if (conference.addParticipant(call) != 0) throw VpFlutterError(\"invalid_state\", \"Merge failed\")" in merge)
        // The existing-conference path is unchanged.
        assertTrue("if (existing.addParticipant(other) != 0) throw" in merge)
        // Refused before the conference is made or anything is added to it.
        val plan = merge.indexOf("MergeRule.plan(leg(a), leg(b), ")
        val refusal = merge.indexOf("plan.refusal?.let {")
        assertTrue(plan >= 0 && plan < refusal)
        assertTrue(refusal < merge.indexOf("addParticipant("))
        assertTrue(refusal < merge.indexOf("createConferenceWithParams("))
        assertTrue("val (first, second) = if (plan.reversed) b to a else a to b" in merge)
        assertEquals(2, Regex("""addParticipant\((call|other)\) != 0""").findAll(merge).count())
    }

    /** The app ends a merged call for everybody, so it has to hear of the merge. */
    @Test
    fun theAppHearsOfAMergeAndOfItsEnd() {
        assertTrue(merge.indexOf("emitMerges()") > merge.lastIndexOf("addParticipant("))
        val changed = engine.substringAfter("    private fun onCallState(").substringBefore("    /** The call's liblinphone state")
        assertTrue(changed.indexOf("emitMerges()") > changed.lastIndexOf("emitCall(t)"))
        assertTrue("merged = t.state != CallStateMsg.ENDED && isMerged(call)" in engine)
        assertTrue("is EngineCommand.Hangup -> hangupFromOutside(command.callId)" in engine)
    }
}
