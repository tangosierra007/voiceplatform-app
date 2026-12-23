package au.com.voiceplatform.vp_linphone

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * Sign-out with a Core running (task 3492, on top of 3423 item 3): what
 * liblinphone keeps in linphone.db is emptied through the Core, and the files
 * go when that Core stops.
 */
class CoreHistoryTest {

    @get:Rule
    val tmp = TemporaryFolder()

    /** A running Core's database, as liblinphone would hold it. */
    private class FakeCore(
        var callLogs: Int = 3,
        val conferenceInfos: MutableList<String> = mutableListOf("merge-1", "merge-2"),
        val chatRooms: MutableList<String> = mutableListOf("room-1"),
    ) : CoreHistory.Holder {
        override fun clearCallLogs() {
            callLogs = 0
        }

        override fun deleteConferenceInfos(): Int = conferenceInfos.size.also { conferenceInfos.clear() }

        override fun deleteChatRooms(): Int = chatRooms.size.also { chatRooms.clear() }
    }

    @Test
    fun aRunningCoreClearsItsCallLog() {
        val core = FakeCore()
        CoreHistory.clearRunning(core)
        assertEquals(0, core.callLogs)
    }

    @Test
    fun aRunningCoreDeletesConferenceInformationAndChatRooms() {
        val core = FakeCore()
        CoreHistory.clearRunning(core)
        assertEquals(emptyList<String>(), core.conferenceInfos)
        assertEquals(emptyList<String>(), core.chatRooms)
    }

    @Test
    fun anEmptyCoreIsFine() {
        val core = FakeCore(callLogs = 0, conferenceInfos = mutableListOf(), chatRooms = mutableListOf())
        CoreHistory.clearRunning(core)
        assertEquals(0, core.callLogs)
    }

    @Test
    fun theFilesGoWhenTheCoreStopsAfterASignOut() {
        val dir = tmp.newFolder("files")
        // A call that ended after the clear was logged again before the stop.
        val db = File(dir, "linphone.db").apply { writeText("a call that ended after the clear") }
        val wal = File(dir, "linphone.db-wal").apply { writeText("wal") }
        val other = File(dir, "keep.txt").apply { writeText("not the engine's") }
        val pending = CoreHistory.Pending()
        pending.mark(dir)
        assertTrue(pending.due)
        assertTrue("still open under the Core: nothing goes before the stop", db.exists())
        assertEquals(listOf("linphone.db", "linphone.db-wal"), pending.afterStop())
        assertFalse(db.exists())
        assertFalse(wal.exists())
        assertTrue(other.exists())
        // Once: the next Core's database is the next user's.
        assertFalse(pending.due)
        File(dir, "linphone.db").writeText("the next user's calls")
        assertEquals(emptyList<String>(), pending.afterStop())
        assertTrue(File(dir, "linphone.db").exists())
    }

    @Test
    fun aStopWithNoSignOutKeepsTheFiles() {
        val dir = tmp.newFolder("files")
        val db = File(dir, "linphone.db").apply { writeText("this user's calls") }
        val pending = CoreHistory.Pending()
        assertFalse(pending.due)
        assertEquals(emptyList<String>(), pending.afterStop())
        assertTrue(db.exists())
    }
}
