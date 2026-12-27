package au.com.voiceplatform.vp_linphone

import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test
import org.linphone.core.Call

/** A third call answered during a merge, and the way back. */
class MergeHoldTest {
    private val running = Call.State.StreamsRunning

    @Test
    fun aMergeThatWeHaveLeftIsOnHoldAndBackInItIsLive() {
        val h = MergeHold()
        assertFalse(h.follow(MergeState.JOINED, running, emergency = false))
        assertEquals(CallStateMsg.CONNECTED, h.shown(CallStateMsg.CONNECTED))
        assertFalse(h.follow(MergeState.LEFT, running, emergency = false))
        assertEquals(CallStateMsg.HELD_BY_ME, h.shown(CallStateMsg.CONNECTED))
        assertEquals(CallStateMsg.HELD_BY_ME, h.shown(CallStateMsg.HELD_BY_REMOTE))
        for (s in listOf(CallStateMsg.ENDED, CallStateMsg.TRANSFERRING)) assertEquals(s, h.shown(s))
        h.follow(MergeState.JOINED, running, emergency = false)
        assertEquals(CallStateMsg.CONNECTED, h.shown(CallStateMsg.CONNECTED))
    }

    @Test
    fun theLastOneOfAHeldMergeStaysOnHold() {
        val h = MergeHold()
        h.follow(MergeState.LEFT, running, emergency = false)
        // The other one has gone. liblinphone hasn't paused this one yet, or can't.
        assertTrue(h.follow(MergeState.NONE, running, emergency = false))
        assertFalse(h.follow(MergeState.NONE, Call.State.PausedByRemote, emergency = false))
        assertEquals(CallStateMsg.HELD_BY_ME, h.shown(CallStateMsg.HELD_BY_REMOTE))
        assertFalse(h.follow(MergeState.NONE, Call.State.Pausing, emergency = false))
        // From here it is a hold of its own, and a resume of its own.
        assertFalse(h.isOn)
        assertFalse(h.follow(MergeState.NONE, running, emergency = false))
        assertEquals(CallStateMsg.CONNECTED, h.shown(CallStateMsg.CONNECTED))
    }

    @Test
    fun anOrdinaryCallIsNeverTouched() {
        val h = MergeHold()
        for (s in Call.State.values()) {
            assertFalse(h.follow(MergeState.NONE, s, emergency = false))
            assertFalse(h.isOn)
        }
    }

    @Test
    fun withAnEmergencyNumberAmongTheCallsNoHoldBeginsHere() {
        val h = MergeHold()
        h.follow(MergeState.LEFT, running, emergency = true)
        assertEquals(CallStateMsg.CONNECTED, h.shown(CallStateMsg.CONNECTED))
        // One that began before stays: the person can still take it off hold.
        h.follow(MergeState.LEFT, running, emergency = false)
        h.follow(MergeState.LEFT, running, emergency = true)
        assertTrue(h.isOn)
    }

    /** Its far end hasn't answered our resume yet, say, and the person has gone elsewhere. */
    @Test
    fun aHoldThatCantBeYetHasTheMicrophoneOffUntilItIs() {
        val h = MergeHold()
        h.want()
        for (s in listOf(Call.State.Resuming, Call.State.PausedByRemote, Call.State.UpdatedByRemote)) {
            assertFalse(h.follow(MergeState.NONE, s, emergency = false), "$s: not yet")
            assertTrue(h.isMuted)
            assertEquals(CallStateMsg.HELD_BY_ME, h.shown(CallStateMsg.CONNECTED))
        }
        assertTrue(h.follow(MergeState.NONE, running, emergency = false), "now")
        assertTrue(h.isMuted)
        // The next resume, or a merge, must find the microphone on.
        assertFalse(h.follow(MergeState.NONE, Call.State.Pausing, emergency = false))
        assertFalse(h.isMuted)
        h.want()
        h.follow(MergeState.JOINED, running, emergency = false)
        assertFalse(h.isMuted || h.isOn)
    }

    @Test
    fun aMergeOnHoldIsNotMuted() {
        // In it the callers hear each other through these streams.
        val h = MergeHold()
        h.follow(MergeState.LEFT, running, emergency = false)
        assertFalse(h.isMuted)
        h.follow(MergeState.NONE, Call.State.PausedByRemote, emergency = false)
        assertTrue(h.isMuted)
    }

    /**
     * Telecom, told as the engine tells it. It lets one call be active, and holds that one
     * itself when a second goes active (CallsManager.holdActiveCallForNewCall). And as an
     * A53 showed it (app 1.0.10, twice): with several active, the end of one ended them all.
     */
    private class Telecom {
        val calls = LinkedHashMap<String, ConnectionMachine>()
        val asked = mutableListOf<EngineCommand>()
        private val engine = LinkedHashMap<String, OneActive.Leg>()
        private val oneActive = OneActive()
        val active get() = calls.filterValues { it.state == TelecomState.ACTIVE }.keys.toList()

        fun hears(vararg changes: Pair<String, CallStateMsg>, merged: Set<String> = emptySet(), emergency: Boolean = false) {
            for ((id, state) in changes) engine[id] = OneActive.Leg(id, state, id in merged)
            for ((id, state) in oneActive.of(engine.values.toList(), emergency)) {
                val before = active
                val m = calls.getOrPut(id) { ConnectionMachine(id, incoming = true) }
                val action = m.onEngine(state, if (state == CallStateMsg.ENDED) EndReasonMsg.REMOTE else null)
                if (action == TelecomAction.SetState(TelecomState.ACTIVE)) before.forEach { order(it, UserEvent.Hold) }
                if (action is TelecomAction.Disconnect && before.size > 1) (before - id).forEach { order(it, UserEvent.Disconnect) }
            }
            engine.values.removeAll { it.state == CallStateMsg.ENDED }
        }

        fun order(id: String, event: UserEvent) {
            calls.getValue(id).onUser(event)?.let { asked += it }
        }
    }

    private val on = CallStateMsg.CONNECTED
    private val held = CallStateMsg.HELD_BY_ME

    private fun merged(): Telecom {
        val telecom = Telecom()
        telecom.hears("a" to on)
        telecom.hears("a" to held)
        telecom.hears("b" to on)
        telecom.hears("a" to on, "b" to on, merged = setOf("a", "b"))
        return telecom
    }

    @Test
    fun aMergeHasOneActiveCallThere() {
        val telecom = merged()
        assertEquals(listOf("b"), telecom.active, "the one that had the sound")
        assertEquals(emptyList(), telecom.asked, "nothing to hold")
        // So a hold is an order, and it reaches the engine.
        telecom.order("b", UserEvent.Hold)
        assertEquals(listOf<EngineCommand>(EngineCommand.Hold("b")), telecom.asked)
    }

    @Test
    fun theThirdCallAndTheWayBack() {
        val telecom = merged()
        val two = setOf("a", "b")
        telecom.hears("c" to CallStateMsg.INCOMING)
        telecom.hears("a" to held, "b" to held, "c" to on, merged = two)
        assertEquals(listOf("c"), telecom.active)
        // On an A53 that cut the two others off.
        telecom.hears("c" to CallStateMsg.ENDED)
        assertEquals(emptyList(), telecom.active)
        telecom.hears("a" to on, "b" to on, merged = two)
        assertEquals(1, telecom.active.size)
        assertEquals(emptyList(), telecom.asked)
    }

    @Test
    fun theThirdIsDeclined() {
        val telecom = merged()
        telecom.hears("c" to CallStateMsg.INCOMING)
        telecom.hears("c" to CallStateMsg.ENDED)
        assertEquals(listOf("b"), telecom.active)
        assertEquals(emptyList(), telecom.asked)
    }

    @Test
    fun theActiveOneGoesAndTheOtherTakesItsPlace() {
        for (gone in listOf("a", "b")) {
            val telecom = merged()
            val stays = if (gone == "a") "b" else "a"
            telecom.hears(gone to CallStateMsg.ENDED, stays to on)
            assertEquals(listOf(stays), telecom.active)
            assertEquals(emptyList(), telecom.asked)
        }
    }

    @Test
    fun aThirdInTheMergeAndOneThatHoldsUs() {
        val telecom = merged()
        val all = setOf("a", "b", "c")
        telecom.hears("c" to CallStateMsg.INCOMING)
        telecom.hears("a" to held, "b" to held, "c" to on, merged = setOf("a", "b"))
        telecom.hears("a" to on, "b" to on, "c" to on, merged = all)
        assertEquals(listOf("c"), telecom.active)
        telecom.hears("c" to CallStateMsg.HELD_BY_REMOTE, merged = all)
        telecom.hears("c" to on, merged = all)
        assertEquals(listOf("c"), telecom.active)
        assertEquals(emptyList(), telecom.asked)
    }

    @Test
    fun withAnEmergencyNumberAmongTheCallsTelecomHearsWhatItDid() {
        val two = setOf("a", "b")
        val telecom = Telecom()
        telecom.hears("a" to on)
        telecom.hears("a" to held)
        telecom.hears("b" to on, emergency = true)
        telecom.hears("a" to on, "b" to on, merged = two, emergency = true)
        assertEquals(listOf("a", "b"), telecom.active)
        // It comes during a merge: nothing changes for the merge there.
        val before = merged()
        before.hears("c" to CallStateMsg.INCOMING, emergency = true)
        assertEquals(listOf("b"), before.active)
        assertEquals(emptyList(), before.asked)
    }
}
