package au.com.voiceplatform.vp_linphone

import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * Q356-1: the kept account stores its issue time, so the app can register
 * with it for up to 7 days and ask for a new one after. Example values only;
 * the password here is a fixture, not a real credential.
 */
class KeptAccountTest {

    private val issuedAt = 1_795_000_000_000L

    private val record = AccountRecord(
        authUsername = "app-abcde12345",
        password = "fixture-pw-not-real",
        domain = "democo.sip.example.com",
        outboundProxy = "sip:edge.example.com:5061;transport=tls",
        displayName = "Ava Nguyen",
        expiresSeconds = 604_800,
        instanceId = "urn:uuid:00000000-0000-4000-8000-000000000001",
        pushProvider = "fcm",
        pushPrid = "fcm-token-1",
        pushParam = "voiceplatform-app",
        issuedAtMillis = issuedAt,
    )

    @Test
    fun theIssueTimeIsStoredBesideTheAccount() {
        val back = assertNotNull(AccountRecord.decode(record.encode()))
        assertEquals(record, back)
        assertEquals(issuedAt, back.issuedAtMillis)
    }

    @Test
    fun aRecordWithNoIssueTimeReadsBackWithNone() {
        val back = assertNotNull(AccountRecord.decode(record.copy(issuedAtMillis = null).encode()))
        assertNull(back.issuedAtMillis)
    }

    @Test
    fun aRecordKeptBeforeTheTimeWasStoredStillReadsWithNoTime() {
        // The v1 layout: ten fields, no issue time. The app treats it as too
        // old and asks the API once; push wakes keep working meanwhile.
        val fields = listOf(
            record.authUsername, record.password, record.domain, record.outboundProxy, record.displayName,
            record.expiresSeconds.toString(), record.instanceId, record.pushProvider, record.pushPrid,
            record.pushParam,
        )
        val v1 = "v1|" + fields.joinToString("") { f -> "${f!!.length}:$f" }
        val back = assertNotNull(AccountRecord.decode(v1.toByteArray(Charsets.UTF_8)))
        assertEquals(record.copy(issuedAtMillis = null), back)
    }

    @Test
    fun aBadIssueTimeIsNotARecord() {
        val bad = String(record.encode(), Charsets.UTF_8).replace("13:$issuedAt", "13:abcdefghijklm")
        assertNull(AccountRecord.decode(bad.toByteArray(Charsets.UTF_8)))
    }

    @Test
    fun theRecordNeverPrintsItsPassword() {
        assertFalse(record.password in record.toString())
        assertEquals("AccountRecord(app-abcde12345@democo.sip.example.com)", record.toString())
    }

    @Test
    fun newPushParamsKeepThePasswordAndTheIssueTime() {
        val next = AccountSetup.withPush(record, "fcm", "fcm-token-2", "voiceplatform-app")
        assertEquals("fcm-token-2", next.pushPrid)
        assertEquals(record.password, next.password)
        assertEquals(issuedAt, next.issuedAtMillis)
    }

    @Test
    fun noPushParamsLeaveTheKeptOnes() {
        assertSame(record, AccountSetup.withPush(record, null, null, null))
        assertSame(record, AccountSetup.withPush(record, "fcm", null, "voiceplatform-app"))
    }

    // ------------------------------------------------------------ a wake keeps the issue time

    private val engine = File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt").readText()

    /** The function from [signature] to its closing brace at the object's indent. */
    private fun body(signature: String): String {
        val start = engine.indexOf(signature)
        assertTrue(start >= 0, "no $signature")
        return engine.substring(start, engine.indexOf("\n    }\n", start))
    }

    /** A call to the app's register(), which stamps a new issue time. */
    private val stampingRegister = Regex("""(?<![A-Za-z_.])register\(""")

    @Test
    fun onlyTheAppsRegisterAfterAPostStampsANewIssueTime() {
        assertEquals(1, Regex("""issuedAtMillis = System\.currentTimeMillis\(\)""").findAll(engine).count())
        assertTrue("issuedAtMillis = System.currentTimeMillis()" in body("    fun register("))
        assertTrue("CredentialStore(it).save(r)" in body("    private fun registerAndKeep("))
    }

    @Test
    fun aPushWakeRegistersWithTheStoredAccountAsItIs() {
        // iOS's #79 finding (23 Dec): register() on every wake restarted the 7 days.
        val wake = body("    fun wakeForPush(")
        assertTrue("registerStored(record)" in wake)
        assertTrue(stampingRegister.find(wake) == null, "a push wake must not stamp a new issue time")
    }

    @Test
    fun theBackgroundRegistrationKeepsTheIssueTimeToo() {
        val job = body("    fun refreshInBackground(")
        assertEquals(2, Regex("""registerStored\(r\)""").findAll(job).count())
        assertTrue(stampingRegister.find(job) == null)
        val retry = body("    private fun registerForJob(")
        assertTrue("registerStored(r)" in retry)
        assertTrue(stampingRegister.find(retry) == null)
    }

    @Test
    fun newPushParamsFromTheJobKeepTheIssueTime() {
        // The job's plan copies the stored record with the new token; the copy keeps the time.
        val withToken = record.copy(pushPrid = "fcm-token-3")
        assertEquals(issuedAt, withToken.issuedAtMillis)
        assertEquals(withToken, AccountRecord.decode(withToken.encode()))
    }

    // ------------------------------------------------------------ the kept account runs already

    @Test
    fun openedRightAfterAPushTheAccountIsLeftAsItIs() {
        assertTrue(AccountSetup.keepsRunning(record, record.copy(), ok = true, agoMs = 3_000, held = false))
    }

    @Test
    fun anythingInDoubtRegistersAgain() {
        val changed = record.copy(pushPrid = "fcm-token-2")
        assertFalse(AccountSetup.keepsRunning(record, changed, ok = true, agoMs = 3_000, held = false))
        assertFalse(AccountSetup.keepsRunning(record, record.copy(password = "x"), ok = true, agoMs = 3_000, held = false))
        assertFalse(AccountSetup.keepsRunning(null, record, ok = true, agoMs = 3_000, held = false))
        assertFalse(AccountSetup.keepsRunning(record, record, ok = false, agoMs = 3_000, held = false))
        assertFalse(AccountSetup.keepsRunning(record, record, ok = true, agoMs = 3_000, held = true))
        for (ago in listOf(null, -1L, 30_001L)) {
            assertFalse(AccountSetup.keepsRunning(record, record, ok = true, agoMs = ago, held = false))
        }
    }

    @Test
    fun onlyTheAppsStartMayKeepIt() {
        assertTrue("AccountSetup.keepsRunning(" in body("    fun registerKept("))
        assertTrue("emitRegistration(currentRegistration())" in body("    fun registerKept("))
        assertFalse("keepsRunning" in body("    private fun registerNow("))
        assertFalse("keepsRunning" in body("    private fun registerAndKeep("))
    }

    /** `System.nanoTime` stands still in deep sleep: hours later the last 200 would look seconds old. */
    @Test
    fun theTimeSinceTheLastRegistrationCountsSleep() {
        assertTrue("registeredAtMs?.let { SystemClock.elapsedRealtime() - it }" in body("    fun registerKept("))
        val set = Regex("""registeredAtMs = (.*)""").findAll(engine).map { it.groupValues[1] }.toSet()
        assertEquals(setOf("null", "SystemClock.elapsedRealtime()"), set)
    }

    // ------------------------------------------------------------ a refusal is kept with it

    @Test
    fun aRefusalOutlivesTheProcess() {
        val refused = record.copy(refusedAtMillis = 1_800_000_000_000)
        assertEquals(refused, AccountRecord.decode(refused.encode()))
        assertTrue(String(refused.encode(), Charsets.UTF_8).startsWith("v3|"))
        // An older app still reads any other.
        assertTrue(String(record.encode(), Charsets.UTF_8).startsWith("v2|"))
        assertNull(assertNotNull(AccountRecord.decode(record.encode())).refusedAtMillis)
    }

    @Test
    fun aTimeThatCannotBeReadDoesNotCostTheAccount() {
        val bad = String(record.copy(refusedAtMillis = 1_800_000_000_000).encode(), Charsets.UTF_8)
            .replace("13:1800000000000", "13:abcdefghijklm")
        val back = assertNotNull(AccountRecord.decode(bad.toByteArray(Charsets.UTF_8)))
        assertNull(back.refusedAtMillis)
        assertEquals(record.password, back.password)
    }

    @Test
    fun anAccountThatWasRefusedIsNotTheAppsToUse() {
        val registerKept = body("    fun registerKept(")
        val check = registerKept.indexOf("if (kept.refusedAtMillis != null)")
        assertTrue(check in 0 until registerKept.indexOf("registerNow("))
        assertTrue("return false" in registerKept.substring(check, registerKept.indexOf("AccountSetup.withPush(")))
        assertEquals(1, Regex("""keepRefusal\(System\.currentTimeMillis\(\)\)""").findAll(engine).count())
        assertEquals(1, Regex("""keepRefusal\(null\)""").findAll(engine).count())
        assertTrue("it.password == password" in body("    private fun keepRefusal("), "never on a newer password")
    }
}
