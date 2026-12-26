package au.com.voiceplatform.vp_linphone

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The privacy policy: "When you sign out, or an administrator signs your
 * phone out, the app deletes everything it keeps on your phone." Both native
 * sign-out paths, on the real engine object with no Core: the app's
 * unregister and the `signed_out` push.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SignOutLocalDataTest {

    private lateinit var context: Context

    private val engineDir get() = File(context.noBackupFilesDir, "vp_linphone")
    private val account get() = File(engineDir, "account.bin")
    private val callLog get() = File(engineDir, "calls/0000000000001-0000.log")
    private val prefs get() = context.getSharedPreferences("vp_linphone_push", Context.MODE_PRIVATE)
    private val coreDb get() = CoreHistory.FILES.map { File(context.filesDir, it) }

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        LinphoneEngine.resetLogForTest()
        VpPush.resetForTest()
        callLog.parentFile!!.mkdirs()
        callLog.writeText("first user's call\n")
        account.writeBytes(byteArrayOf(1, 2, 3))
        prefs.edit()
            .putString("late", "1761534900123")
            .putString("pending", "VOICEMAIL|p1|")
            .apply()
        PushTokenFlag.setUnsent(context)
        // liblinphone's call history from the first user's calls (3423 item 3).
        coreDb.take(2).forEach { it.writeText("first user's calls") }
    }

    private fun assertForgotten() {
        assertFalse("account", account.exists())
        assertFalse("call log", callLog.exists())
        assertEquals(0, LinphoneEngine.exportLastCallLog().size)
        assertFalse("late-wake times", prefs.contains("late"))
        assertFalse("token flag", PushTokenFlag.isUnsent(context))
        for (f in coreDb) assertFalse(f.name, f.exists())
    }

    @Test
    fun onlyLiblinphonesOwnFilesGo() {
        val other = File(context.filesDir, "keep.txt").apply { writeText("not the engine's") }
        assertEquals(listOf("linphone.db", "linphone.db-journal"), CoreHistory.delete(context.filesDir))
        assertTrue(other.exists())
        assertEquals(emptyList<String>(), CoreHistory.delete(context.filesDir))
    }

    @Test
    fun aRunningCoreEmptiesItsCallLogInstead() {
        // The database stays open under a Core: never deleted from under it.
        val engine = File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt").readText()
        val forget = engine.substringAfter("private fun forgetCoreHistory(").substringBefore("    @VisibleForTesting")
        val running = forget.substringAfter("if (c != null) {").substringBefore("} else {")
        assertTrue("CoreHistory.clearRunning(CoreHistoryHolder(c))" in running)
        assertTrue("coreHistoryPending.mark(context.filesDir)" in running)
        assertFalse("CoreHistory.delete(" in running)
        assertTrue("if (c != null)" in forget)
        val local = engine.substringAfter("private fun forgetLocalData(").substringBefore("private fun forgetCoreHistory(")
        assertTrue("forgetCoreHistory(context)" in local)
        // The Core adapter: every part of the database liblinphone holds.
        val holder = engine.substringAfter("private class CoreHistoryHolder(").substringBefore("private class CoreEncryption(")
        assertTrue("c.clearCallLogs()" in holder)
        assertTrue("c.deleteConferenceInformation(it)" in holder)
        assertTrue("c.deleteChatRoom(it)" in holder)
    }

    @Test
    fun aStoppingCoreDeletesTheFilesAfterASignOut() {
        // A call up at the sign-out is logged when it ends, after the clear:
        // the files go once the Core has stopped, never before.
        val engine = File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt").readText()
        val stop = engine.substringAfter("private fun stopCore() {").substringBefore("        core = null")
        val stopped = stop.indexOf("c.stop()")
        assertTrue(stopped >= 0)
        assertTrue(stop.indexOf("coreHistoryPending.afterStop()") > stopped)
    }

    @Test
    fun theAppsUnregisterForgetsWhatThePhoneKeeps() {
        LinphoneEngine.attach(context)
        assertTrue(LinphoneEngine.exportLastCallLog().isNotEmpty())
        var done = false
        LinphoneEngine.unregister { done = true }
        assertTrue(done)
        assertForgotten()
        assertFalse("pending pushes", prefs.contains("pending"))
    }

    @Test
    fun aSignedOutPushForThisDeviceForgetsItWithNoFlutterRunning() {
        VpPush.ownDeviceIdForTest = { DEVICE }
        // Nothing attached: the process was started by the push alone.
        val handled = VpPush.get(context).onMessage(
            mapOf("type" to "signed_out", "pushId" to "p2", "sentAt" to null, "deviceId" to DEVICE),
        )
        assertTrue(handled)
        assertForgotten()
        // Only the signed_out itself waits, so the app can say why it was signed out.
        val pending = VpPush.takePending(context)
        assertEquals(listOf(PushTypeMsg.SIGNED_OUT), pending.map { it.type })
    }

    /** 3423 item 4: a late push for an earlier sign-in, or one with no device id. */
    @Test
    fun aSignedOutPushNotShownToBeThisDevicesForgetsNothingNatively() {
        VpPush.ownDeviceIdForTest = { DEVICE }
        val push = VpPush.get(context)
        assertTrue(push.onMessage(mapOf("type" to "signed_out", "pushId" to "p3", "sentAt" to null)))
        assertTrue(
            push.onMessage(
                mapOf("type" to "signed_out", "pushId" to "p4", "sentAt" to null, "deviceId" to "00000000-0000-4000-8000-000000000009"),
            ),
        )
        assertTrue("account kept", account.exists())
        assertTrue("token flag kept", PushTokenFlag.isUnsent(context))
        assertTrue("late-wake times kept", prefs.contains("late"))
        // Both wait for the app, whose server check decides.
        assertEquals(
            listOf(PushTypeMsg.VOICEMAIL, PushTypeMsg.SIGNED_OUT, PushTypeMsg.SIGNED_OUT),
            VpPush.takePending(context).map { it.type },
        )
    }

    @Test
    fun aNewSignInsLogStartsEmpty() {
        LinphoneEngine.attach(context)
        LinphoneEngine.unregister {}
        LinphoneEngine.logLine("ENGINE", "first user's teardown")
        // No Core: register() throws after opening the log for the new account.
        kotlin.runCatching {
            LinphoneEngine.register(
                "app-abcde12345", "new-password", "tenant.example.test", "sip:edge.example.test:5061;transport=tls",
                "Second User", 604_800, "urn:uuid:00000000-0000-4000-8000-000000000002", null, null, null,
            )
        }
        assertEquals(0, LinphoneEngine.exportLastCallLog().size)
        assertFalse(callLog.exists())
    }

    private companion object {
        const val DEVICE = "00000000-0000-4000-8000-000000000001"
    }
}
