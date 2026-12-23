package au.com.voiceplatform.vp_linphone

import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test
import org.linphone.core.Call

/**
 * Keypad tones go one at a time, each once the far end has had its packets
 * (Android keypad tones, 23 Dec). A fake clock and a fake call: no phone.
 */
class EngineTonesTest {

    private var now = 0L
    private val timers = mutableListOf<Triple<Long, () -> Unit, BooleanArray>>()
    private val logs = mutableListOf<String>()

    private val scheduler = Scheduler { delay, task ->
        val cancelled = booleanArrayOf(false)
        timers += Triple(now + delay, task, cancelled)
        Cancellable { cancelled[0] = true }
    }

    /** Runs due timers in time order; a timer set by another runs from that one's time. */
    private fun advance(ms: Long) {
        val until = now + ms
        while (true) {
            val due = timers.filter { it.first <= until && !it.third[0] }.minByOrNull { it.first } ?: break
            timers.remove(due)
            now = due.first
            due.second()
        }
        now = until
    }

    /** A call whose RTP counter moves [packetsPerTick] every 20 ms of fake time while it runs. */
    private inner class FakeLine(var packetsPerTick: Long = 1) : EngineTones.Line {
        var state = EngineTones.LineState.READY
        var base = 1_000L
        var stats: Boolean = true
        var refuse = false
        val sent = mutableListOf<Pair<Char, Long>>()
        private var frozenAt: Long? = null

        fun freeze() {
            frozenAt = counter()
        }

        private fun counter(): Long = frozenAt ?: (base + (now / 20) * packetsPerTick)

        override fun state() = state
        override fun packetsSent(): Long? = if (stats) counter() else null
        override fun send(digit: Char): Int {
            if (refuse) return -2
            sent += digit to now
            return 0
        }
    }

    private val tones = EngineTones(scheduler, clock = { now }, log = { logs += it })

    private fun digits(line: FakeLine) = line.sent.joinToString("") { it.first.toString() }

    @Test
    fun keysPressedTogetherAllGoOutOneAtATime() {
        val line = FakeLine()
        tones.add("c1", "4", line)
        tones.add("c1", "4", line)
        tones.add("c1", "7", line)
        tones.add("c1", "#", line)
        assertEquals("4", digits(line), "only the first key goes at once")
        advance(5_000)
        assertEquals("447#", digits(line))
        assertEquals(0, tones.waiting("c1"))
        assertTrue(logs.isEmpty(), "nothing to report: $logs")
    }

    @Test
    fun theNextKeyWaitsForSevenPacketsThenTheGap() {
        val line = FakeLine()
        tones.add("c1", "12", line)
        advance(5_000)
        val (first, second) = line.sent
        val apart = second.second - first.second
        // 7 packets at 20 ms is 140 ms, first looked at after 160 ms, then the 60 ms gap.
        assertEquals(EngineTones.FIRST_CHECK_MS + EngineTones.GAP_MS, apart)
        assertTrue(apart >= 7 * 20)
    }

    @Test
    fun aSlowCounterIsWaitedFor() {
        val line = FakeLine()
        line.packetsPerTick = 0
        tones.add("c1", "12", line)
        advance(1_000)
        assertEquals("1", digits(line), "no packets yet: the second key waits")
        // Packets flow from now on, from where the counter stood.
        line.packetsPerTick = 1
        line.base = 1_000L - (now / 20)
        advance(5_000)
        assertEquals("12", digits(line))
        assertTrue(logs.isEmpty())
    }

    @Test
    fun aCounterThatStandsStillForTwoSecondsGoesOnAndIsLogged() {
        val line = FakeLine()
        line.freeze()
        tones.add("c1", "4321", line)
        advance(EngineTones.STILL_MS - 1)
        assertEquals("4", digits(line))
        advance(10_000)
        assertEquals("4321", digits(line))
        assertEquals(4, logs.count { "wasn't confirmed" in it })
    }

    @Test
    fun noStatsMeansTheTwoSecondWaitNotALostKey() {
        val line = FakeLine()
        line.stats = false
        tones.add("c1", "12", line)
        advance(10_000)
        assertEquals("12", digits(line))
        assertTrue(line.sent[1].second - line.sent[0].second >= EngineTones.STILL_MS)
    }

    @Test
    fun aCounterThatWentBackIsANewStreamAndGoesOn() {
        val line = FakeLine()
        line.packetsPerTick = 0
        tones.add("c1", "12", line)
        advance(100)
        line.base = 3 // a new stream after a re-INVITE
        advance(EngineTones.FIRST_CHECK_MS + EngineTones.GAP_MS)
        assertEquals("12", digits(line))
        assertTrue(logs.isEmpty())
    }

    /**
     * A call whose main thread is late (iOS review): the packets that piled up
     * meanwhile ([pile]) go out at once as a key is sent, its tone starts
     * [delayMs] later and takes 7 packets at 20 ms, and nothing else goes out
     * until it starts. A key sent while a tone is still going out is dropped,
     * as liblinphone's RTP sender does (a log line only).
     */
    private inner class PilingLine(val pile: Long, val delayMs: Long) : EngineTones.Line {
        val sent = mutableListOf<Char>()
        val dropped = mutableListOf<Char>()
        private var flushed = 0L
        private val stalls = mutableListOf<Pair<Long, Long>>()
        private var toneEnd = Long.MIN_VALUE

        private fun stalled(): Long = stalls.sumOf { (from, to) -> maxOf(0L, minOf(now, to) - from) }

        override fun state() = EngineTones.LineState.READY
        override fun packetsSent(): Long = 1_000L + flushed + (now - stalled()) / 20
        override fun send(digit: Char): Int {
            if (now < toneEnd) {
                dropped += digit
                return 0
            }
            flushed += pile
            stalls += now to now + delayMs
            toneEnd = now + delayMs + EngineTones.TONE_PACKETS * 20
            sent += digit
            return 0
        }
    }

    @Test
    fun aToneDelayed100msWithSevenPacketsPiledUpStillSendsEveryKey() {
        // iOS review: read before the send, the 7 piled-up packets looked like
        // the tone, and the next key went while it was still going out.
        val line = PilingLine(pile = 7, delayMs = 100)
        tones.add("c1", "447#", line)
        advance(10_000)
        assertEquals("447#", line.sent.joinToString(""))
        assertTrue(line.dropped.isEmpty(), "dropped: ${line.dropped}")
        assertTrue(logs.isEmpty(), "nothing to report: $logs")
    }

    @Test
    fun whileAnOfferIsOnItsWayNothingIsSent() {
        val line = FakeLine()
        line.state = EngineTones.LineState.WAIT
        tones.add("c1", "9", line)
        advance(3_000)
        assertTrue(line.sent.isEmpty())
        line.state = EngineTones.LineState.READY
        advance(EngineTones.POLL_MS)
        assertEquals("9", digits(line))
    }

    @Test
    fun onHoldTheRestIsDroppedAndOnlyTheCountIsLogged() {
        val line = FakeLine()
        tones.add("c1", "123456", line)
        advance(100)
        line.state = EngineTones.LineState.DROP
        tones.onCallChanged("c1")
        advance(10_000)
        assertEquals("1", digits(line))
        assertEquals(0, tones.waiting("c1"))
        assertEquals(listOf("call c1: 5 keys dropped (hold, transfer or end)"), logs)
    }

    @Test
    fun aDropSeenAtTheNextLookIsTheSame() {
        val line = FakeLine()
        tones.add("c1", "12", line)
        line.state = EngineTones.LineState.DROP
        advance(10_000)
        assertEquals("1", digits(line))
        assertEquals(1, logs.size)
    }

    @Test
    fun theLogNeverHoldsTheDigits() {
        val line = FakeLine()
        line.freeze()
        tones.add("c1", "975310", line)
        advance(2_500)
        line.refuse = true
        advance(2_000)
        line.state = EngineTones.LineState.DROP
        tones.onCallChanged("c1")
        assertTrue(logs.isNotEmpty())
        for (l in logs) {
            assertFalse(Regex("[0-9*#ABCD]{2,}").containsMatchIn(l.replace("c1", "")), "digits in: $l")
            assertFalse("975" in l || "310" in l, l)
        }
    }

    @Test
    fun aRefusedKeyIsLoggedAndTheNextOneStillGoes() {
        val line = FakeLine()
        line.refuse = true
        tones.add("c1", "12", line)
        line.refuse = false
        advance(5_000)
        assertEquals("2", digits(line))
        assertEquals(listOf("call c1: a key was refused (-2)"), logs)
    }

    @Test
    fun twoCallsHaveTheirOwnQueues() {
        val a = FakeLine()
        val b = FakeLine()
        tones.add("a", "11", a)
        tones.add("b", "22", b)
        assertEquals("1", digits(a))
        assertEquals("2", digits(b))
        b.state = EngineTones.LineState.DROP
        tones.onCallChanged("b")
        advance(5_000)
        assertEquals("11", digits(a))
        assertEquals("2", digits(b))
    }

    @Test
    fun theQueueIsBounded() {
        val line = FakeLine()
        line.state = EngineTones.LineState.WAIT
        tones.add("c1", "1".repeat(EngineTones.MAX_WAITING + 3), line)
        assertEquals(EngineTones.MAX_WAITING, tones.waiting("c1"))
        assertEquals(listOf("call c1: 3 keys not queued, ${EngineTones.MAX_WAITING} already waiting"), logs)
    }

    @Test
    fun keysGoOutOnlyWhileTheStreamsRun() {
        assertEquals(EngineTones.LineState.READY, EngineTones.lineState(Call.State.StreamsRunning, false))
        for (s in listOf(Call.State.Connected, Call.State.Updating, Call.State.UpdatedByRemote, Call.State.Resuming)) {
            assertEquals(EngineTones.LineState.WAIT, EngineTones.lineState(s, false), "$s")
        }
        for (s in listOf(
            Call.State.Pausing, Call.State.Paused, Call.State.PausedByRemote, Call.State.Referred,
            Call.State.End, Call.State.Error, Call.State.Released, null,
        )) {
            assertEquals(EngineTones.LineState.DROP, EngineTones.lineState(s, false), "$s")
        }
        assertEquals(EngineTones.LineState.DROP, EngineTones.lineState(Call.State.StreamsRunning, true), "transfer")
    }

    // ------------------------------------------------------------ the engine uses it

    private val engine = File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt").readText()

    private fun body(name: String): String {
        val start = engine.indexOf("fun $name(")
        assertTrue(start >= 0, "no fun $name")
        val next = engine.indexOf("\n    fun ", start + 1).let { if (it < 0) engine.length else it }
        return engine.substring(start, next)
    }

    @Test
    fun theEngineNeverUsesTheTimedSequence() {
        assertFalse("sendDtmfs(" in engine, "Call.sendDtmfs loses keys pressed close together")
        assertTrue("tones.add(" in body("sendDtmf"))
    }

    @Test
    fun systemKeysTakeTheSamePath() {
        assertTrue(Regex("""is EngineCommand\.Dtmf -> sendDtmf\(""").containsMatchIn(engine))
    }

    @Test
    fun everyCallStateChangeIsToldToTheQueue() {
        val onCallState = engine.substring(engine.indexOf("private fun onCallState("))
            .let { it.substring(0, it.indexOf("\n    private fun ", 1)) }
        assertTrue("tones.onCallChanged(t.id)" in onCallState)
        // Released too, before the call is forgotten.
        assertTrue(onCallState.indexOf("tones.onCallChanged(t.id)") < onCallState.indexOf("calls.remove(t.id)"))
    }
}
