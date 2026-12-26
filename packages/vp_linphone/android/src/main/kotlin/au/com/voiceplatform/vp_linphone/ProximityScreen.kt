package au.com.voiceplatform.vp_linphone

import android.annotation.SuppressLint
import android.content.Context
import android.os.PowerManager

/**
 * B993: the screen goes off at the cheek during a call, as with the phone's
 * own dialler. A self-managed Telecom app gets no proximity handling from the
 * system, so the engine holds a PROXIMITY_SCREEN_OFF_WAKE_LOCK itself while a
 * call is off-hook (dialling, ringing out, up, on hold or in a transfer) and
 * the sound is on the earpiece. On the speaker, Bluetooth, a car or a wired
 * headset the phone is not at the ear, so the screen stays on. A call that is
 * only ringing in (nothing off-hook yet) leaves the screen on, so Answer and
 * Decline can be seen. Released when the last call ends or the sound leaves
 * the earpiece; the release waits until nothing is near the sensor, so the
 * screen never lights up against the cheek.
 *
 * Emergency numbers never reach the engine (decision 139), so this never
 * applies to one.
 */
internal class ProximityScreen(private val lock: Lock?) {

    /** The wake lock, behind an interface so the rule is tested without Android. */
    interface Lock {
        val isHeld: Boolean
        fun acquire()
        fun release()
    }

    /** Follows the calls and the route; acquires or releases only on a change. */
    fun update(states: Collection<CallStateMsg>, route: AudioRouteMsg) {
        val l = lock ?: return
        val want = wanted(states, route)
        if (want && !l.isHeld) l.acquire()
        else if (!want && l.isHeld) l.release()
    }

    val isHeld: Boolean get() = lock?.isHeld == true

    companion object {
        /** Off-hook: the phone is at the ear for these (INCOMING and ENDED are not). */
        private val OFF_HOOK = setOf(
            CallStateMsg.DIALLING,
            CallStateMsg.RINGING,
            CallStateMsg.CONNECTED,
            CallStateMsg.HELD_BY_ME,
            CallStateMsg.HELD_BY_REMOTE,
            CallStateMsg.TRANSFERRING,
        )

        fun wanted(states: Collection<CallStateMsg>, route: AudioRouteMsg): Boolean =
            route == AudioRouteMsg.EARPIECE && states.any { it in OFF_HOOK }

        /**
         * Runs [block] (the lock's update); a throw is logged by its class name
         * only and goes no further, so the caller's next steps always run.
         */
        fun guarded(log: (String) -> Unit, block: () -> Unit) {
            runCatching(block).onFailure { log("proximity ${it.javaClass.simpleName}") }
        }

        /** The real lock, or none on a phone without a proximity sensor (then nothing changes). */
        fun forContext(context: Context): ProximityScreen {
            val pm = context.getSystemService(PowerManager::class.java)
            val supported = pm?.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK) == true
            if (pm == null || !supported) return ProximityScreen(null)
            val wl = pm.newWakeLock(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK, "vp_linphone:proximity")
            wl.setReferenceCounted(false)
            return ProximityScreen(PowerLock(wl))
        }
    }

    private class PowerLock(private val wl: PowerManager.WakeLock) : Lock {
        override val isHeld: Boolean get() = wl.isHeld

        // No timeout: it is held exactly as long as an off-hook call on the
        // earpiece, and released by the engine at the call's end and at stop.
        @SuppressLint("WakelockTimeout")
        override fun acquire() = wl.acquire()

        override fun release() = wl.release(PowerManager.RELEASE_FLAG_WAIT_FOR_NO_PROXIMITY)
    }
}
