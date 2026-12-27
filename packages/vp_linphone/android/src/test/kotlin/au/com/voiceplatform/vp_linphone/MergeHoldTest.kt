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

    @Test
    fun telecomsOwnHoldAfterAMergeIsNobodysHold() {
        assertTrue(MergeHold.isEcho(MergeState.JOINED, liveAtMs = 1_000, nowMs = 1_050))
        assertFalse(MergeHold.isEcho(MergeState.JOINED, liveAtMs = 1_000, nowMs = 3_000))
        assertFalse(MergeHold.isEcho(MergeState.LEFT, liveAtMs = 1_000, nowMs = 1_050))
        assertFalse(MergeHold.isEcho(MergeState.NONE, liveAtMs = 1_000, nowMs = 1_050))
    }

    /** Telecom's side of the whole story, in the order the engine tells it. */
    @Test
    fun telecomAgrees() {
        val (a, b, c) = listOf("a", "b", "c").map { ConnectionMachine(it, incoming = true) }
        listOf(a, b).forEach { it.onEngine(CallStateMsg.CONNECTED, null) }
        c.onEngine(CallStateMsg.INCOMING, null)
        // The third is answered: the merge is on hold before it is active.
        listOf(a, b).forEach { assertEquals(TelecomAction.SetState(TelecomState.HOLDING), it.onEngine(CallStateMsg.HELD_BY_ME, null)) }
        assertEquals(TelecomAction.SetState(TelecomState.ACTIVE), c.onEngine(CallStateMsg.CONNECTED, null))
        // Telecom's own hold of what it had active finds it on hold.
        assertNull(a.onUser(UserEvent.Hold))
        c.onEngine(CallStateMsg.ENDED, EndReasonMsg.LOCAL)
        assertEquals(EngineCommand.Resume("a"), a.onUser(UserEvent.Unhold))
        listOf(a, b).forEach { assertEquals(TelecomAction.SetState(TelecomState.ACTIVE), it.onEngine(CallStateMsg.CONNECTED, null)) }
    }

    /**
     * Telecom as an A53 showed it (app 1.0.10, twice): a third call was answered during
     * a merge, all three were active, and when the third caller hung up the two others
     * got a hang up in the same second. One call on hold beside the active one stays.
     */
    private class Telecom(vararg ids: String) {
        val calls = ids.associateWith { ConnectionMachine(it, incoming = true) }
        val asked = mutableListOf<EngineCommand>()

        fun hears(id: String, state: CallStateMsg, reason: EndReasonMsg? = null) {
            calls.getValue(id).onEngine(state, reason)
            if (state != CallStateMsg.ENDED) return
            val others = calls.values.filter { it.state != TelecomState.DISCONNECTED }
            if (others.any { it.state == TelecomState.ACTIVE }) others.forEach { m -> m.onUser(UserEvent.Disconnect)?.let { asked += it } }
        }
    }

    @Test
    fun theThirdCallerHangsUpAndTheMergeIsStillThere() {
        val telecom = Telecom("a", "b", "c")
        val merge = mapOf("a" to MergeHold(), "b" to MergeHold())
        fun engine(where: MergeState) = merge.forEach { (id, h) ->
            h.follow(where, running, emergency = false)
            telecom.hears(id, h.shown(CallStateMsg.CONNECTED))
        }
        engine(MergeState.JOINED)
        telecom.hears("c", CallStateMsg.INCOMING)
        engine(MergeState.LEFT)
        telecom.hears("c", CallStateMsg.CONNECTED)
        assertEquals(listOf("c"), telecom.calls.filterValues { it.state == TelecomState.ACTIVE }.keys.toList())
        telecom.hears("c", CallStateMsg.ENDED, EndReasonMsg.REMOTE)
        assertEquals(emptyList(), telecom.asked)
        merge.values.forEach { assertEquals(CallStateMsg.HELD_BY_ME, it.shown(CallStateMsg.CONNECTED)) }
        // And the way back.
        engine(MergeState.JOINED)
        assertEquals(setOf("a", "b"), telecom.calls.filterValues { it.state == TelecomState.ACTIVE }.keys)
        assertEquals(emptyList(), telecom.asked)
    }
}
