package au.com.voiceplatform.vp_linphone

import org.linphone.core.Call

/** A call and the conference this phone mixes for a merge. */
enum class MergeState {
    NONE,

    /** We are in it: the call is live. */
    JOINED,

    /** We have left it: the others still hear each other, and nobody hears us. */
    LEFT,
}

/**
 * Whether one call counts as on hold because we have left its merge. liblinphone
 * leaves by itself when another call takes the sound, and reports no state for it:
 * the calls in the merge stay StreamsRunning. As on the iPhone (EngineCalls.swift).
 */
class MergeHold {
    var isOn = false
        private set

    /**
     * On every change of any call. With an [emergency] number among the calls no new
     * hold begins here: then everything is as it was. True when the call has come out
     * of a merge that was on hold and is live by itself: it has to be paused.
     */
    fun follow(merge: MergeState, state: Call.State, emergency: Boolean): Boolean {
        when (merge) {
            MergeState.JOINED -> isOn = false
            MergeState.LEFT -> if (!emergency) isOn = true
            // liblinphone pauses the last one left, but not while its far end has us on hold.
            MergeState.NONE -> if (state == Call.State.Pausing || state == Call.State.Paused) isOn = false
        }
        return isOn && merge == MergeState.NONE && state == Call.State.StreamsRunning
    }

    fun over() {
        isOn = false
    }

    fun shown(state: CallStateMsg): CallStateMsg =
        if (isOn && (state == CallStateMsg.CONNECTED || state == CallStateMsg.HELD_BY_REMOTE)) CallStateMsg.HELD_BY_ME else state

    companion object {
        const val ECHO_MS = 2_000L

        /**
         * Telecom lets one call be active. When a merge makes a second one active, it asks
         * for a hold of the first: nobody's Hold, and it would end the merge at once.
         */
        fun isEcho(merge: MergeState, liveAtMs: Long, nowMs: Long): Boolean =
            merge == MergeState.JOINED && nowMs - liveAtMs < ECHO_MS
    }
}
