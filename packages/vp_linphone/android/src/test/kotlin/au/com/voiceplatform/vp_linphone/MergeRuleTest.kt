package au.com.voiceplatform.vp_linphone

import au.com.voiceplatform.vp_linphone.MergeRule.HIDDEN_NUMBER
import au.com.voiceplatform.vp_linphone.MergeRule.Party
import au.com.voiceplatform.vp_linphone.MergeRule.SAME_NUMBER
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/** Which calls may be mixed. */
class MergeRuleTest {
    private fun party(
        user: String?,
        host: String = "democo.sip.example.com",
        port: Int = 0,
        name: String? = null,
        contact: String? = "mod_sofia@192.0.2.10:5061",
    ) = Party(user, host, port, name, contact)

    private val main = party("+61355501234")
    private val hidden = party("anonymous", host = "anonymous.invalid")

    private fun check(what: String, new: Party, members: List<Party>, expected: String?) =
        assertEquals(expected, MergeRule.refusal(new, members), what)

    @Test
    fun theTable() {
        val second = party("+61355501235")
        val own = "x@192.0.2.10:5061"
        val elsewhere = "mod_sofia@192.0.2.11:5061"
        check("two numbers", second, listOf(main), null)
        check("one number twice", main, listOf(main), SAME_NUMBER)
        check("whatever the names", party("+61355501234", name = "Mia Chen"), listOf(main), SAME_NUMBER)
        check("one number twice, each with its own Contact", party("+61355501234", contact = own), listOf(main), null)
        check("one number twice, through another server", party("+61355501234", contact = elsewhere), listOf(main), null)
        check("one number twice, Contact not known", party("+61355501234", contact = null), listOf(main), SAME_NUMBER)
        check(
            "one number twice, the other's Contact not known",
            main, listOf(party("+61355501234", contact = null)), SAME_NUMBER,
        )
        val escaped = "mod%5Fsofia@192.0.2.10:5061"
        check("one number twice, one Contact with an escape", party("+61355501234", contact = escaped), listOf(main), SAME_NUMBER)
        check("a hidden one, the other's Contact with an escape", hidden, listOf(party("+61355501234", contact = escaped)), HIDDEN_NUMBER)
        check("with and without the plus", party("61355501234"), listOf(main), null)
        check("written in capitals", party("RECEPTION"), listOf(party("reception")), SAME_NUMBER)
        check("another domain", party("+61355501234", host = "other.example.com"), listOf(main), null)
        check("another port", party("+61355501234", port = 5070), listOf(main), null)
        check("two hidden", hidden, listOf(hidden), HIDDEN_NUMBER)
        check("two hidden, each with its own Contact", party("anonymous", contact = own), listOf(hidden), null)
        check("a hidden one after another", hidden, listOf(main), HIDDEN_NUMBER)
        check("hidden by its name only", party("+61355501235", name = "Anonymous"), listOf(main), HIDDEN_NUMBER)
        check("a hidden one through another server", party("anonymous", contact = elsewhere), listOf(main), null)
        check("a hidden one, Contact not known", party("anonymous", contact = null), listOf(main), HIDDEN_NUMBER)
        check("another after a hidden one", main, listOf(hidden), null)
        check("a third call, a new number", party("+61355501236"), listOf(main, second), null)
        check("a third call, a number that is in it", second, listOf(main, second), SAME_NUMBER)
        check(
            "a third call, its number and its Contact from two others",
            second, listOf(main, party("+61355501235", contact = own)), null,
        )
        check("a third call that is hidden", hidden, listOf(main, second), HIDDEN_NUMBER)
    }

    @Test
    fun aHiddenNumberGoesInFirst() {
        assertTrue(MergeRule.isReversed(main, hidden))
        assertFalse(MergeRule.isReversed(hidden, main))
        assertFalse(MergeRule.isReversed(main, main))
    }

    private val other = party("+61355501235")

    /** Calls a, b and so on. Those in [members] are in the conference, those in [ended] are over. */
    private fun legs(vararg parties: Party, members: String = "", ended: String = "") = parties.mapIndexed { i, p ->
        val id = "abcd"[i].toString()
        MergeRule.Leg(id, p, inConference = id in members, ended = id in ended)
    }

    private fun check(what: String, all: List<MergeRule.Leg>, a: Int, b: Int, first: String, refusal: String?) {
        val plan = MergeRule.plan(all[a], all[b], all)
        assertEquals(first, all[if (plan.reversed) b else a].id, "$what: first")
        assertEquals(refusal, plan.refusal, "$what: refusal")
    }

    @Test
    fun whichCallGoesInFirst() {
        val hiddenOwn = party("anonymous", contact = "x@192.0.2.10:5061")
        check("two numbers, as tapped", legs(main, other), 0, 1, "a", null)
        check("the other way round", legs(main, other), 1, 0, "b", null)
        check("a hidden one tapped second", legs(main, hidden), 0, 1, "b", null)
        check("a hidden one tapped first", legs(hidden, main), 0, 1, "a", null)
        check("two hidden", legs(hidden, hidden), 0, 1, "a", HIDDEN_NUMBER)
        check("one number twice", legs(main, main), 0, 1, "a", SAME_NUMBER)
        check("a call that waits with the same number has no part in it", legs(main, other, main), 0, 1, "a", null)
        check("a third joins the first", legs(main, other, party("+61355501236"), members = "ab"), 0, 2, "a", null)
        check("the third tapped first", legs(main, other, party("+61355501236"), members = "ab"), 2, 0, "a", null)
        check("a third with the number of the one tapped", legs(main, other, main, members = "ab"), 0, 2, "a", SAME_NUMBER)
        check("a third with the number of the other one", legs(main, other, main, members = "ab"), 1, 2, "b", SAME_NUMBER)
        check("the same, tapped first", legs(main, other, main, members = "ab"), 2, 1, "b", SAME_NUMBER)
        check("a hidden third can't go in first any more", legs(main, other, hidden, members = "ab"), 2, 0, "a", HIDDEN_NUMBER)
        check("a hidden third with its own Contact", legs(main, other, hiddenOwn, members = "ab"), 0, 2, "a", null)
        check("a third beside a hidden one", legs(hidden, main, other, members = "ab"), 0, 2, "a", null)
        check("its number was in it and has ended", legs(main, other, main, members = "ab", ended = "a"), 1, 2, "b", null)
        check("both in it already", legs(main, main, members = "ab"), 0, 1, "b", null)
    }

    @Test
    fun theLogHasYesAndNoAndNothingOfTheCalls() {
        val two = legs(main, hidden)
        assertEquals(
            "adding a (hidden no) to b (hidden yes): same address no, same Contact yes",
            MergeRule.plan(two[0], two[1], two).log,
        )
        val three = legs(main, party("+61355501235", contact = "x@192.0.2.10:5061"), other, members = "ab")
        assertEquals(
            "adding c (hidden no) to a (hidden no): same address no, same Contact yes; " +
                "to b (hidden no): same address yes, same Contact no",
            MergeRule.plan(three[0], three[2], three).log,
        )
        assertEquals("both are in it already", MergeRule.plan(three[0], three[1], three).log)
    }

    @Test
    fun aHangUpFromAHeadsetEndsTheMergeForEverybody() {
        val two = listOf("a", "b")
        assertEquals(listOf("a", "b"), MergeRule.hangUp("a", two, emergency = false))
        assertEquals(listOf("b", "a"), MergeRule.hangUp("b", two, emergency = false))
        assertEquals(listOf("c", "a", "b"), MergeRule.hangUp("c", two + "c", emergency = false))
        // Beside the merge, or with none.
        assertEquals(listOf("c"), MergeRule.hangUp("c", two, emergency = false))
        assertEquals(listOf("a"), MergeRule.hangUp("a", emptyList(), emergency = false))
        // As before with an emergency number among the calls.
        assertEquals(listOf("a"), MergeRule.hangUp("a", two, emergency = true))
    }
}
