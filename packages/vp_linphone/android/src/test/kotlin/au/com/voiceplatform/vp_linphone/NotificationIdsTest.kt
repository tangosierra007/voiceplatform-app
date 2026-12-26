package au.com.voiceplatform.vp_linphone

import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

class NotificationIdsTest {
    @Test
    fun aCallKeepsItsIdUntilReleased() {
        val ids = NotificationIds()
        val a = ids.idFor("call-a")
        assertEquals(a, ids.idFor("call-a"))
        assertEquals(a, ids.release("call-a"))
        assertNull(ids.release("call-a"))
    }

    @Test
    fun callsWhoseHashesCollideGetDifferentIds() {
        // "Aa" and "BB" have the same hashCode, so the old low 8 bits were the same.
        assertEquals("Aa".hashCode(), "BB".hashCode())
        val ids = NotificationIds()
        assertNotEquals(ids.idFor("Aa"), ids.idFor("BB"))
    }

    @Test
    fun noTwoLiveCallsShareAnIdEvenPastTheSpan() {
        val ids = NotificationIds(base = 100, span = 8)
        val live = (0 until 8).map { ids.idFor("c$it") }
        assertEquals(8, live.toSet().size)
        ids.release("c3")
        val again = ids.idFor("c8")
        assertTrue(again !in live.filterIndexed { i, _ -> i != 3 })
    }
}
