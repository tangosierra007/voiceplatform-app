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
}
