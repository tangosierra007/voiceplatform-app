package au.com.voiceplatform.vp_linphone

import org.linphone.core.Call

/**
 * Keypad tones, one key at a time, so none is lost (Android keypad tones,
 * 23 Dec; the same fix as the iPhone app's `EngineTones.swift`).
 *
 * `Call.sendDtmfs` waits 200 ms before each tone and refuses (-2) a second
 * sequence while one is waiting; its timer makes up for lost time, so tones
 * after a late main thread go out close together, and the RTP sender drops a
 * tone that comes while one is going out. Any state but StreamsRunning
 * cancels what is left. Here each call has its own queue and each key goes
 * out with `Call.sendDtmf(char)`, which has no timer:
 * 1. [Line.packetsSent] is read just after a key is sent, so packets that
 *    piled up behind a late main thread don't count as its tone. A tone is
 *    [TONE_PACKETS] RTP packets, and no sound goes out meanwhile.
 * 2. It is read again after [FIRST_CHECK_MS], then every [POLL_MS]. Once
 *    [TONE_PACKETS] more have gone, the next key goes [GAP_MS] later.
 * 3. A counter that stands still for [STILL_MS] (or can't be read): go on,
 *    and log that a tone wasn't confirmed. A counter that went back is a new
 *    stream: go on.
 * 4. While an offer is on its way ([LineState.WAIT]) nothing is sent. On
 *    hold, in a transfer or at the end ([LineState.DROP]) the rest is
 *    dropped and the count logged.
 *
 * The digits are never logged: they can be a PIN. Free of Android types for
 * JVM tests: the timing is a [Scheduler] and the clock a function.
 */
class EngineTones(
    private val scheduler: Scheduler,
    private val clock: () -> Long,
    private val log: (String) -> Unit,
) {
    enum class LineState { READY, WAIT, DROP }

    /** One call as the queue sees it. */
    interface Line {
        fun state(): LineState

        /** RTP packets sent on the call's audio stream; null when unknown. */
        fun packetsSent(): Long?

        /** liblinphone's `Call.sendDtmf`: 0 when the tone is going out. */
        fun send(digit: Char): Int
    }

    private class Queue(val callId: String, var line: Line) {
        val keys = ArrayDeque<Char>()
        var timer: Cancellable? = null
        var busy = false
        var before = 0L
        var last = 0L
        var lastMovedAt = 0L
        var counted = false
    }

    private val queues = HashMap<String, Queue>()

    /** Keys for [callId], after any still waiting. The newest [line] is used from now on. */
    fun add(callId: String, digits: String, line: Line) {
        val q = queues.getOrPut(callId) { Queue(callId, line) }
        q.line = line
        var refused = 0
        for (d in digits) {
            if (q.keys.size < MAX_WAITING) q.keys.addLast(d) else refused++
        }
        if (refused > 0) log("call $callId: $refused keys not queued, $MAX_WAITING already waiting")
        if (!q.busy && q.timer == null) pump(q)
    }

    /** The call changed state: on hold, in a transfer or ended, what is left goes now. */
    fun onCallChanged(callId: String) {
        val q = queues[callId] ?: return
        if (q.line.state() == LineState.DROP) drop(q)
    }

    /** Keys still waiting for [callId] (for tests and the log). */
    fun waiting(callId: String): Int = queues[callId]?.keys?.size ?: 0

    private fun pump(q: Queue) {
        q.timer = null
        if (queues[q.callId] !== q) return
        when (q.line.state()) {
            LineState.DROP -> {
                drop(q)
                return
            }
            LineState.WAIT -> {
                q.timer = scheduler.schedule(POLL_MS) { pump(q) }
                return
            }
            LineState.READY -> Unit
        }
        val key = q.keys.removeFirstOrNull()
        if (key == null) {
            queues.remove(q.callId)
            return
        }
        val rc = runCatching { q.line.send(key) }.getOrElse { -1 }
        if (rc != 0) {
            log("call ${q.callId}: a key was refused ($rc)")
            q.timer = scheduler.schedule(GAP_MS) { pump(q) }
            return
        }
        // Read after the send (iOS review): packets that piled up behind a late
        // main thread go out as the key is sent, and must not count as its tone.
        val before = runCatching { q.line.packetsSent() }.getOrNull()
        q.busy = true
        q.counted = before != null
        q.before = before ?: 0L
        q.last = q.before
        q.lastMovedAt = clock()
        q.timer = scheduler.schedule(FIRST_CHECK_MS) { check(q) }
    }

    private fun check(q: Queue) {
        q.timer = null
        if (queues[q.callId] !== q) return
        if (q.line.state() == LineState.DROP) {
            drop(q)
            return
        }
        val now = if (q.counted) runCatching { q.line.packetsSent() }.getOrNull() else null
        val t = clock()
        when {
            now != null && now < q.before -> next(q) // a new stream: its counter started again
            now != null && now - q.before >= TONE_PACKETS -> next(q)
            else -> {
                if (now != null && now != q.last) {
                    q.last = now
                    q.lastMovedAt = t
                }
                if (t - q.lastMovedAt >= STILL_MS) {
                    log("call ${q.callId}: a tone wasn't confirmed, the next key goes anyway")
                    next(q)
                } else {
                    q.timer = scheduler.schedule(POLL_MS) { check(q) }
                }
            }
        }
    }

    private fun next(q: Queue) {
        q.busy = false
        q.timer = scheduler.schedule(GAP_MS) { pump(q) }
    }

    private fun drop(q: Queue) {
        q.timer?.cancel()
        q.timer = null
        q.busy = false
        val n = q.keys.size
        q.keys.clear()
        queues.remove(q.callId)
        if (n > 0) log("call ${q.callId}: $n keys dropped (hold, transfer or end)")
    }

    companion object {
        const val TONE_PACKETS = 7L
        const val FIRST_CHECK_MS = 160L
        const val POLL_MS = 40L
        const val GAP_MS = 60L
        const val STILL_MS = 2000L
        const val MAX_WAITING = 64

        /**
         * The queue's view of a liblinphone call state: keys go out only
         * while the streams run; while an offer is on its way they wait; on
         * hold (either side), in a transfer or at the end they are dropped.
         */
        fun lineState(state: Call.State?, transferring: Boolean): LineState = when {
            transferring -> LineState.DROP
            state == Call.State.StreamsRunning -> LineState.READY
            state == Call.State.Connected ||
                state == Call.State.Updating ||
                state == Call.State.UpdatedByRemote ||
                state == Call.State.Resuming -> LineState.WAIT
            else -> LineState.DROP
        }
    }
}
