package au.com.voiceplatform.vp_linphone

import java.io.File

/**
 * liblinphone's own database (3423 item 3). The Core's config has no
 * `[storage] uri`, so liblinphone opens SQLite at `<data path>/linphone.db`,
 * the app's `files/` directory on Android. It holds every call's log: the
 * other party's address, the user's own, direction, times, duration and
 * status, refused calls included. The app never reads it. On sign-out it
 * goes, so the next person to sign in on the phone doesn't inherit it.
 */
object CoreHistory {
    /** The database and SQLite's side files. */
    val FILES = listOf("linphone.db", "linphone.db-journal", "linphone.db-wal", "linphone.db-shm")

    /** With no Core running: deletes the files that are there and returns their names. */
    fun delete(dataDir: File): List<String> =
        FILES.filter { name -> File(dataDir, name).let { it.exists() && it.delete() } }
}
