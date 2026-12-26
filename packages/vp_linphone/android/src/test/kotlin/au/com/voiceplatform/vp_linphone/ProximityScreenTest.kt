package au.com.voiceplatform.vp_linphone

import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * B993 (S1 step 14, Sat 26): on the plain call screen the screen stayed on at
 * the cheek. The engine now holds a proximity wake lock while a call is
 * off-hook on the earpiece ([ProximityScreen]), and releases it otherwise.
 */
class ProximityScreenTest {

    private class FakeLock : ProximityScreen.Lock {
        override var isHeld = false
        var acquired = 0
        var released = 0
        override fun acquire() { acquired++; isHeld = true }
        override fun release() { released++; isHeld = false }
    }

    private val ear = AudioRouteMsg.EARPIECE

    @Test
    fun anOffHookCallOnTheEarpieceTurnsTheScreenOffAtTheCheek() {
        for (s in listOf(
            CallStateMsg.DIALLING, CallStateMsg.RINGING, CallStateMsg.CONNECTED,
            CallStateMsg.HELD_BY_ME, CallStateMsg.HELD_BY_REMOTE, CallStateMsg.TRANSFERRING,
        )) {
            assertTrue(ProximityScreen.wanted(listOf(s), ear), "$s")
        }
    }

    @Test
    fun speakerBluetoothCarAndHeadsetKeepTheScreenOn() {
        for (r in listOf(AudioRouteMsg.SPEAKER, AudioRouteMsg.BLUETOOTH, AudioRouteMsg.CAR, AudioRouteMsg.WIRED_HEADSET)) {
            assertFalse(ProximityScreen.wanted(listOf(CallStateMsg.CONNECTED), r), "$r")
        }
    }

    @Test
    fun aCallRingingInOrEndedOrNoCallKeepsTheScreenOn() {
        assertFalse(ProximityScreen.wanted(emptyList(), ear))
        assertFalse(ProximityScreen.wanted(listOf(CallStateMsg.INCOMING), ear), "Answer and Decline stay visible")
        assertFalse(ProximityScreen.wanted(listOf(CallStateMsg.ENDED), ear))
        assertFalse(ProximityScreen.wanted(listOf(CallStateMsg.ENDED, CallStateMsg.INCOMING), ear))
    }

    @Test
    fun aWaitingCallDuringACallKeepsTheLockSoTheCheekTouchesNothing() {
        assertTrue(ProximityScreen.wanted(listOf(CallStateMsg.CONNECTED, CallStateMsg.INCOMING), ear))
    }

    @Test
    fun aCallFollowsTheRouteAndEndsReleased() {
        val lock = FakeLock()
        val p = ProximityScreen(lock)
        p.update(listOf(CallStateMsg.DIALLING), ear)
        assertTrue(p.isHeld)
        p.update(listOf(CallStateMsg.CONNECTED), ear)
        assertEquals(1, lock.acquired, "acquired once, not on every update")
        p.update(listOf(CallStateMsg.CONNECTED), AudioRouteMsg.SPEAKER)
        assertFalse(p.isHeld, "speaker: screen on")
        p.update(listOf(CallStateMsg.CONNECTED), ear)
        assertTrue(p.isHeld, "back to the earpiece")
        p.update(listOf(CallStateMsg.ENDED), ear)
        assertFalse(p.isHeld)
        p.update(emptyList(), ear)
        assertEquals(2, lock.acquired)
        assertEquals(2, lock.released, "released once per acquire")
    }

    @Test
    fun aPhoneWithoutTheSensorChangesNothing() {
        val p = ProximityScreen(null)
        p.update(listOf(CallStateMsg.CONNECTED), ear)
        assertFalse(p.isHeld)
    }

    // ---- the engine's wiring (LinphoneEngine runs on liblinphone, so read its source)

    private fun src(name: String) = File("src/main/kotlin/au/com/voiceplatform/vp_linphone/$name").readText()

    private fun body(text: String, head: String) = text.substringAfter(head).substringBefore("\n    }\n")

    @Test
    fun everyCallChangeUpdatesTheLock() {
        val engine = src("LinphoneEngine.kt")
        // updateService runs on every call state change, the first and last call, and Released.
        assertTrue("updateProximity()" in body(engine, "private fun updateService() {"))
        val update = body(engine, "private fun updateProximity() {")
        assertTrue("calls.values.map { it.state }" in update)
        assertTrue("audioRoute" in update)
    }

    @Test
    fun everyRouteChangeUpdatesTheLock() {
        val engine = src("LinphoneEngine.kt")
        val emit = body(engine, "private fun emitAudio() {")
        assertTrue(emit.indexOf("audioRoute = current") in 0 until emit.indexOf("updateProximity()"))
        val telecom = engine.substringAfter("override fun onTelecomAudio(").substringBefore("\n        }\n")
        assertTrue(telecom.indexOf("audioRoute = route") in 0 until telecom.indexOf("updateProximity()"))
    }

    @Test
    fun aStoppedCoreReleasesTheLock() {
        val stop = body(src("LinphoneEngine.kt"), "private fun stopCore() {")
        assertTrue(stop.indexOf("calls.clear()") in 0 until stop.indexOf("updateProximity()"))
    }

    @Test
    fun theLockIsTheProximityOneAndItsReleaseWaitsForTheCheekToGo() {
        val p = src("ProximityScreen.kt")
        assertTrue("PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK" in p)
        assertTrue("isWakeLockLevelSupported" in p)
        assertTrue("wl.release(PowerManager.RELEASE_FLAG_WAIT_FOR_NO_PROXIMITY)" in p)
        assertTrue("setReferenceCounted(false)" in p)
    }
}
