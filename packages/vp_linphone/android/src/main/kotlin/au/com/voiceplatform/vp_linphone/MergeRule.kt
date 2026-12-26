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

        /** Not known counts as the same: a merge too few, never a call lost. */
        internal fun hasContact(of: Party) =
            contact == null || of.contact == null || contact.equals(of.contact, ignoreCase = true)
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
}
