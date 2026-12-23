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
        assertTrue("for (call in arrayOf(a.call, b.call))" in merge)
        assertTrue("if (conference.addParticipant(call) != 0) throw VpFlutterError(\"invalid_state\", \"Merge failed\")" in merge)
        // The existing-conference path is unchanged.
        assertTrue("if (existing.addParticipant(other) != 0) throw" in merge)
        assertEquals(2, Regex("""addParticipant\((call|other)\) != 0""").findAll(merge).count())
    }
}
