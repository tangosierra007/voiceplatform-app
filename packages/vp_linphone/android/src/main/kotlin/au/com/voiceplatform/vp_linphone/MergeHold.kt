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
 * A hold that liblinphone doesn't show, on one call:
 *
 * - We have left its merge. liblinphone leaves by itself when another call takes the
 *   sound, and reports no state for it: the calls in the merge stay StreamsRunning.
 * - It has to be on hold and can't be paused yet ([want]).
 *
 * As on the iPhone (EngineCalls.swift).
 */
class MergeHold {
    var isOn = false
        private set

    /** The microphone is off for this call: whoever is there must not hear us until it is paused. */
    var isMuted = false
        private set

    /** liblinphone refused to pause it now: as soon as it can. */
    fun want() {
        isOn = true
    }

    /**
     * On every change of any call. With an [emergency] number among the calls leaving a
     * merge begins no hold here: then everything is as it was. True when the call is
     * live by itself all the same, and has to be paused.
     */
    fun follow(merge: MergeState, state: Call.State, emergency: Boolean): Boolean {
        when (merge) {
            MergeState.JOINED -> isOn = false
            MergeState.LEFT -> if (!emergency) isOn = true
            // liblinphone pauses the last one left in a merge, but not while its far end
            // has us on hold.
            MergeState.NONE -> if (state in OVER) isOn = false
        }
        isMuted = isOn && merge == MergeState.NONE
        return isMuted && state == Call.State.StreamsRunning
    }

    fun over() {
        isOn = false
        isMuted = false
    }

    fun shown(state: CallStateMsg): CallStateMsg =
        if (isOn && (state == CallStateMsg.CONNECTED || state == CallStateMsg.HELD_BY_REMOTE)) CallStateMsg.HELD_BY_ME else state

    private companion object {
        /** On hold by liblinphone's own state, or gone. */
        val OVER = setOf(Call.State.Pausing, Call.State.Paused, Call.State.End, Call.State.Error, Call.State.Released)
    }
}

/**
 * The calls as Telecom hears of them. It lets one call be active. So of a live merge one
 * call is active there, and the others are on hold: then it never has a second active one
 * to put on hold by itself, and every hold that it sends is an order.
 */
class OneActive {
    data class Leg(val id: String, val state: CallStateMsg, val merged: Boolean)

    private var held = emptySet<String>()
    private var wasActive = emptySet<String>()

    /**
     * What to tell, in this order: who goes on hold and who has ended before who goes
     * active. With an [emergency] number among the calls no call is held here that
     * wasn't: then everything is as it was.
     */
    fun of(legs: List<Leg>, emergency: Boolean): List<Pair<String, CallStateMsg>> {
        val live = legs.filter { it.merged && it.state in LIVE }.map { it.id }
        // The one that had the sound, as long as it is there.
        val active = live.firstOrNull { it in wasActive } ?: live.firstOrNull()
        held = live.filterTo(HashSet()) { it != active && (!emergency || it in held) }
        val told = legs.map { it.id to if (it.id in held) CallStateMsg.HELD_BY_ME else it.state }
        wasActive = told.filter { it.second in LIVE }.mapTo(HashSet()) { it.first }
        return told.sortedBy { (_, state) ->
            when (state) {
                CallStateMsg.HELD_BY_ME -> 0
                CallStateMsg.ENDED -> 1
                else -> 2
            }
        }
    }

    private companion object {
        val LIVE = setOf(CallStateMsg.CONNECTED, CallStateMsg.HELD_BY_REMOTE)
    }
}
