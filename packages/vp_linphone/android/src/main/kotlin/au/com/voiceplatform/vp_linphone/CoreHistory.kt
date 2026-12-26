package au.com.voiceplatform.vp_linphone

import java.io.File

/**
 * liblinphone's own database (3423 item 3). The Core's config has no
 * `[storage] uri`, so liblinphone opens SQLite at `<data path>/linphone.db`,
 * the app's `files/` directory on Android. It holds every call's log: the
 * other party's address, the user's own, direction, times, duration and
 * status, refused calls included. A merge's conference can leave conference
 * information there too, and chat rooms would live there (chat is off). The
 * app never reads it. On sign-out it goes, so the next person to sign in on
 * the phone doesn't inherit it.
 */
object CoreHistory {
    /** The database and SQLite's side files. */
    val FILES = listOf("linphone.db", "linphone.db-journal", "linphone.db-wal", "linphone.db-shm")

    /** With no Core running: deletes the files that are there and returns their names. */
    fun delete(dataDir: File): List<String> =
        FILES.filter { name -> File(dataDir, name).let { it.exists() && it.delete() } }

    /** What a running Core keeps in that database, emptied through liblinphone's own calls. */
    interface Holder {
        fun clearCallLogs()

        /** Deletes every conference information entry; returns how many there were. */
        fun deleteConferenceInfos(): Int

        /** Deletes every chat room; returns how many there were (chat is off, so normally none). */
        fun deleteChatRooms(): Int
    }

    /**
     * A running Core: its database stays open, so it's never deleted from under
     * it. liblinphone empties it instead: the call log, any conference
     * information, any chat room. The files themselves go when that Core stops
     * ([Pending]).
     */
    fun clearRunning(core: Holder) {
        core.clearCallLogs()
        core.deleteConferenceInfos()
        core.deleteChatRooms()
    }

    /**
     * Set by a sign-out while a Core runs. A call still up at the sign-out is
     * logged when it ends, after the clear, so when that Core stops the
     * database files go as well.
     */
    class Pending {
        private var dataDir: File? = null

        val due: Boolean get() = dataDir != null

        fun mark(dir: File) {
            dataDir = dir
        }

        /** After the Core has stopped: deletes the files if a sign-out asked for it, once. */
        fun afterStop(): List<String> {
            val dir = dataDir ?: return emptyList()
            dataDir = null
            return delete(dir)
        }
    }
}
