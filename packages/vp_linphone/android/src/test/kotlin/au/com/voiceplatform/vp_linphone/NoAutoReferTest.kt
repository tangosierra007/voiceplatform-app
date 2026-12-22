package au.com.voiceplatform.vp_linphone

import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * liblinphone's `[sip] auto_accept_refer` defaults to 1: a REFER from the far
 * end makes the device call the Refer-To address by itself, with no emergency
 * or toll check. The engine sets it to 0 on the config the Core is created
 * from. liblinphone's native Core doesn't load in JVM unit tests, so this
 * reads the start-up code: the config handed to createCoreWithConfig carries 0,
 * and nothing in the engine sets the key again.
 */
class NoAutoReferTest {

    private val src = File("src/main/kotlin/au/com/voiceplatform/vp_linphone")
    private val engine = File(src, "LinphoneEngine.kt").readText()
    private val startCore = engine.substringAfter("    private fun startCore(").substringBefore("    private fun stopCore(")

    /** Every `config.setInt(section, key, value)` before the Core is created, replayed in order. */
    private fun startupInts(): Map<Pair<String, String>, Int> {
        val beforeCore = startCore.substringBefore("factory.createCoreWithConfig(config, context)")
        val set = Regex("""config\.setInt\("([^"]+)",\s*"([^"]+)",\s*(-?\d+)\)""")
        val values = linkedMapOf<Pair<String, String>, Int>()
        for (m in set.findAll(beforeCore)) values[m.groupValues[1] to m.groupValues[2]] = m.groupValues[3].toInt()
        return values
    }

    @Test
    fun theCoreStartsWithAutoAcceptReferOff() {
        // The Core is made from a config with no file, so nothing on disk can set it back.
        assertTrue("val config = factory.createConfigFromString(\"\")" in startCore)
        assertTrue(startCore.indexOf("createConfigFromString(\"\")") < startCore.indexOf("auto_accept_refer"))
        assertTrue(startCore.indexOf("auto_accept_refer") < startCore.indexOf("factory.createCoreWithConfig(config, context)"))
        assertTrue(startCore.indexOf("auto_accept_refer") < startCore.indexOf("c.start()"))
        assertEquals(0, startupInts()["sip" to "auto_accept_refer"], "auto_accept_refer is 0 when the Core starts")
    }

    @Test
    fun nothingElseInTheEngineTurnsItBackOn() {
        val all = src.listFiles { f -> f.extension == "kt" }!!.sumOf { f ->
            Regex("auto_accept_refer").findAll(f.readText()).count()
        }
        // The one setInt in startCore, and nowhere else (no c.config.setInt later).
        assertEquals(1, all, "auto_accept_refer is set in startCore only")
    }
}
