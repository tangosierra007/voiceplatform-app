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
 * reads the engine: the config handed to createCoreWithConfig carries 0,
 * nothing sets the key again, the running Core's value is logged, and a far
 * end's REFER (still raised as `Referred`) leaves the call's state as it was.
 */
class NoAutoReferTest {

    private val src = File("src/main/kotlin/au/com/voiceplatform/vp_linphone")
    private val engine = File(src, "LinphoneEngine.kt").readText()
    private val startCore = engine.substringAfter("    private fun startCore(").substringBefore("    private fun stopCore(")
    private val onCallState = engine.substringAfter("    private fun onCallState(").substringBefore("    private fun stateIfUp(")
    private val setLine = "config.setInt(\"sip\", \"auto_accept_refer\", 0)"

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
        val set = startCore.indexOf(setLine)
        assertTrue(set > startCore.indexOf("createConfigFromString(\"\")"))
        assertTrue(set < startCore.indexOf("factory.createCoreWithConfig(config, context)"))
        assertTrue(set < startCore.indexOf("c.start()"))
        assertEquals(0, startupInts()["sip" to "auto_accept_refer"], "auto_accept_refer is 0 when the Core starts")
        assertEquals(0, startupInts()["sip" to "reject_duplicated_calls"], "reject_duplicated_calls is 0 when the Core starts (#105)")
    }

    @Test
    fun nothingElseInTheEngineTurnsItBackOn() {
        val write = Regex("""\.set\w*\(\s*"sip",\s*"auto_accept_refer"""")
        val writes = src.listFiles { f -> f.extension == "kt" }!!.sumOf { f -> write.findAll(f.readText()).count() }
        // The one setInt in startCore, and nowhere else (no c.config.setInt later).
        assertEquals(1, writes, "auto_accept_refer is set in startCore only")
    }

    @Test
    fun theRunningCoresValueIsLogged() {
        // The device log shows what the started Core reads, not what the code meant to set.
        val logged = "log(\"auto_accept_refer \${c.config.getInt(\"sip\", \"auto_accept_refer\", 1)}\")"
        assertTrue(logged in startCore, "the running value is logged")
        assertTrue(startCore.indexOf(logged) > startCore.indexOf("c.start()"))
    }

    @Test
    fun aFarEndReferLeavesTheCallAsItWas() {
        // Not shown as TRANSFERRING: Telecom hold, car DTMF and the app's own hold keep working.
        val guard = "if (state == Call.State.Referred && !t.transferring) return"
        val at = onCallState.indexOf(guard)
        assertTrue(at > onCallState.indexOf("val t = track(call)"), "the guard is in onCallState")
        assertTrue(at < onCallState.indexOf("Mapping.callState(state)"), "before the state is mapped")
        assertTrue(at < onCallState.indexOf("t.state = mapped"), "before the state is stored")
        assertTrue(at < onCallState.indexOf("emitCall(t)"), "before the state is sent to the app")
        // The app's own attended transfer is marked before its REFER goes, so it still shows TRANSFERRING.
        val attended = engine.substringAfter("    fun transferAttended(").substringBefore("    fun merge(")
        assertTrue(attended.indexOf("held.transferring = true") < attended.indexOf("transferToAnother("))
    }
}
