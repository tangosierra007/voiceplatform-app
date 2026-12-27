package au.com.voiceplatform.vp_linphone

/**
 * Which calls liblinphone 5.5.49 can mix without ending one of them; free of any
 * native call, for JVM unit tests.
 *
 * Its conference takes a call with the address and the Contact of one that is in
 * it already for the same phone calling again, and ends the first
 * (ServerConference::addParticipant). While the platform gives every call to this
 * phone the same Contact, two callers from one main number are enough. For a
 * hidden caller it compares the Contact alone (Conference::findParticipantDevice),
 * so that one would end any other call.
 *
 * With a Contact of its own, the second call is one more device of the same
 * participant, and both stay.
 */
object MergeRule {
    /** The message of the `invalid_state` error; the app puts it in words. */
    const val SAME_NUMBER = "merge_same_number"
    const val HIDDEN_NUMBER = "merge_hidden_number"

    /** The far end of a call as the conference compares it. */
    data class Party(
        /** The remote address: From of a call in, To of a call out. */
        val user: String?,
        val host: String?,
        val port: Int = 0,
        val displayName: String? = null,
        /** `user@host:port` of the far end's Contact; null when it isn't known. */
        val contact: String? = null,
    ) {
        /** Conference::isAnonymousParticipant, word for word: a display name counts too. */
        val isHidden: Boolean
            get() = displayName?.contains("Anonymous") == true ||
                user?.contains("anonymous") == true ||
                host?.contains("anonymous") == true

        internal fun hasAddress(of: Party) =
            user.orEmpty().equals(of.user.orEmpty(), ignoreCase = true) &&
                host.orEmpty().equals(of.host.orEmpty(), ignoreCase = true) &&
                port == of.port

        /**
         * Not known counts as the same: a merge too few, never a call lost. So does
         * one with a "%", as liblinphone reads %41 and A alike there (uri_strcmp).
         */
        internal fun hasContact(of: Party) =
            contact == null || of.contact == null || contact.equals(of.contact, ignoreCase = true) ||
                '%' in contact || '%' in of.contact
    }

    /** Why [new] can't join [members]; null when it can. */
    fun refusal(new: Party, members: List<Party>): String? = when {
        members.none { (new.isHidden || it.hasAddress(new)) && it.hasContact(new) } -> null
        new.isHidden -> HIDDEN_NUMBER
        else -> SAME_NUMBER
    }

    /**
     * For a new conference: whether [b] has to go in before [a]. Only the call that
     * is added is asked whether it is hidden, so a hidden one goes in first.
     */
    fun isReversed(a: Party, b: Party): Boolean = b.isHidden && !a.isHidden

    /** A call on the engine as a merge sees it. [id] is the engine's own. */
    data class Leg(
        val id: String,
        val party: Party,
        val inConference: Boolean = false,
        val ended: Boolean = false,
    )

    data class Plan(
        /** The second of the two calls goes in before the first. */
        val reversed: Boolean,
        /** Null when the merge may go ahead. */
        val refusal: String?,
        /**
         * For the call log: which call is added to which, and yes or no for each
         * comparison. Never a number, a name, an address or a Contact. A Contact
         * that isn't known, or has a "%", counts as the same.
         */
        val log: String,
    )

    /** What a merge of [a] and [b] does, with [all] the calls there are, those two included. */
    fun plan(a: Leg, b: Leg, all: List<Leg>): Plan {
        val joining = a.inConference || b.inConference
        // A call that is in the conference already goes first, and the other joins it.
        val reversed = if (joining) b.inConference else isReversed(a.party, b.party)
        val first = if (reversed) b else a
        val new = if (reversed) a else b
        // A second tap: liblinphone refuses that itself.
        if (new.inConference) return Plan(reversed, null, "both are in it already")
        val members = if (joining) all.filter { it.inConference && !it.ended } else listOf(first)
        val compared = members.joinToString("; ") {
            "to ${named(it)}: same address ${yesNo(it.party.hasAddress(new.party))}, " +
                "same Contact ${yesNo(it.party.hasContact(new.party))}"
        }
        return Plan(reversed, refusal(new.party, members.map { it.party }), "adding ${named(new)} $compared")
    }

    /**
     * The calls that a hang up of [id] ends: all that are [merged], or [id] alone
     * when it isn't one of them. Alone as well with an [emergency] number among the
     * calls: then everything is as it was.
     */
    fun hangUp(id: String, merged: List<String>, emergency: Boolean): List<String> =
        if (emergency || id !in merged) listOf(id) else listOf(id) + (merged - id)

    private fun named(leg: Leg) = "${leg.id} (hidden ${yesNo(leg.party.isHidden)})"

    private fun yesNo(value: Boolean) = if (value) "yes" else "no"
}
