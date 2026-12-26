package au.com.voiceplatform.app.keys

import android.os.Build
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import java.io.File
import java.security.ProviderException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** 3887 FX2 (the key's level, logged on the phone only) and FX3 (StrongBox fallback). */
class KeySecurityTest {

    // FX2: the level.

    @Test
    fun securityLevelOnAndroid12AndLater() {
        assertEquals(KeyLevel.STRONGBOX, KeyLevel.fromSecurityLevel(KeyProperties.SECURITY_LEVEL_STRONGBOX))
        assertEquals(KeyLevel.TEE, KeyLevel.fromSecurityLevel(KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT))
        assertEquals(KeyLevel.SECURE_HARDWARE, KeyLevel.fromSecurityLevel(KeyProperties.SECURITY_LEVEL_UNKNOWN_SECURE))
        assertEquals(KeyLevel.SOFTWARE, KeyLevel.fromSecurityLevel(KeyProperties.SECURITY_LEVEL_SOFTWARE))
        assertEquals(KeyLevel.UNKNOWN, KeyLevel.fromSecurityLevel(KeyProperties.SECURITY_LEVEL_UNKNOWN))
        assertEquals(KeyLevel.UNKNOWN, KeyLevel.fromSecurityLevel(99))
    }

    @Test
    fun insideSecureHardwareOnAndroid10And11() {
        assertEquals(KeyLevel.SECURE_HARDWARE, KeyLevel.fromInsideSecureHardware(true))
        assertEquals(KeyLevel.SOFTWARE, KeyLevel.fromInsideSecureHardware(false))
    }

    @Test
    fun onlyASoftwareOnlyKeyIsLogged() {
        for (level in KeyLevel.values()) {
            val note = KeySecurity.noteFor(level)
            if (level == KeyLevel.SOFTWARE) {
                assertEquals(KeySecurity.SOFTWARE_ONLY_NOTE, note)
            } else {
                assertNull(level.name, note)
            }
        }
    }

    @Test
    fun theLogLineCarriesNoKeyMaterial() {
        val note = KeySecurity.SOFTWARE_ONLY_NOTE
        assertTrue("software-only" in note)
        assertFalse(DeviceKeyStore.ALIAS in note)
        assertFalse("voiceplatform" in note)
        // No base64 or hex run that could be a key, public key or signature.
        assertFalse(Regex("[A-Za-z0-9+/_=-]{16,}").containsMatchIn(note))
    }

    @Test
    fun theOnlyLogCallIsTheFixedNote() {
        // Read from android/app (Gradle runs unit tests in the module's folder).
        val dir = File("src/main/kotlin/au/com/voiceplatform/app/keys")
        val store = File(dir, "DeviceKeyStore.kt").readText()
        val rules = File(dir, "KeySecurity.kt").readText()
        val logCall = Regex("""\bLog\.(v|d|i|w|e|wtf)\(([^)]*)\)""")
        val calls = logCall.findAll(store).map { it.value }.toList()
        assertEquals(listOf("Log.w(KeySecurity.TAG, it)"), calls)
        assertTrue("KeySecurity.noteFor(level)?.let { Log.w(KeySecurity.TAG, it) }" in store)
        assertFalse(logCall.containsMatchIn(rules))
        for (src in listOf(store, rules)) {
            assertFalse(Regex("""\bprintln\(|printStackTrace\(""").containsMatchIn(src))
        }
    }

    @Test
    fun strongBoxFlagIsUnchanged() {
        val s = Build.VERSION_CODES.S
        // Android 12+: the key's own level only.
        assertTrue(KeySecurity.reportsStrongBox(s, KeyLevel.STRONGBOX, null))
        assertTrue(KeySecurity.reportsStrongBox(s, KeyLevel.STRONGBOX, false))
        assertFalse(KeySecurity.reportsStrongBox(s, KeyLevel.TEE, true))
        assertFalse(KeySecurity.reportsStrongBox(s, KeyLevel.SOFTWARE, true))
        assertFalse(KeySecurity.reportsStrongBox(s, KeyLevel.UNKNOWN, true))
        // Android 10-11: as generated this run, never for a software-only key.
        assertTrue(KeySecurity.reportsStrongBox(s - 1, KeyLevel.SECURE_HARDWARE, true))
        assertTrue(KeySecurity.reportsStrongBox(s - 1, KeyLevel.UNKNOWN, true))
        assertFalse(KeySecurity.reportsStrongBox(s - 1, KeyLevel.SECURE_HARDWARE, false))
        assertFalse(KeySecurity.reportsStrongBox(s - 1, KeyLevel.SECURE_HARDWARE, null))
        assertFalse(KeySecurity.reportsStrongBox(s - 1, KeyLevel.SOFTWARE, true))
    }

    // FX3: the StrongBox fallback.

    private class Calls {
        val made = mutableListOf<Boolean>()
        var cleared = 0
    }

    @Test
    fun strongBoxUnavailableIsStillAProviderException() {
        assertTrue(ProviderException::class.java.isAssignableFrom(StrongBoxUnavailableException::class.java))
    }

    @Test
    fun noStrongBoxGoesStraightToTheTee() {
        val c = Calls()
        val inStrongBox = KeySecurity.generateWithFallback(false, { c.made += it }, { c.cleared++ })
        assertFalse(inStrongBox)
        assertEquals(listOf(false), c.made)
        assertEquals(0, c.cleared)
    }

    @Test
    fun strongBoxThatWorksIsUsed() {
        val c = Calls()
        val inStrongBox = KeySecurity.generateWithFallback(true, { c.made += it }, { c.cleared++ })
        assertTrue(inStrongBox)
        assertEquals(listOf(true), c.made)
        assertEquals(0, c.cleared)
    }

    @Test
    fun strongBoxUnavailableFallsBackToTheTee() {
        // A ProviderException subclass stands in for StrongBoxUnavailableException,
        // whose constructor is an android.jar stub in plain unit tests.
        class Unavailable : ProviderException("unavailable")
        assertFallsBack(Unavailable())
    }

    @Test
    fun aPlainProviderExceptionFallsBackToTheTee() {
        assertFallsBack(ProviderException("Failed to generate key pair"))
    }

    private fun assertFallsBack(thrown: ProviderException) {
        val c = Calls()
        val inStrongBox = KeySecurity.generateWithFallback(
            true,
            { strongBox ->
                c.made += strongBox
                if (strongBox) throw thrown
            },
            { c.cleared++ },
        )
        assertFalse(inStrongBox)
        assertEquals(listOf(true, false), c.made)
        assertEquals(1, c.cleared)
    }

    @Test
    fun aFailedClearStillFallsBack() {
        val c = Calls()
        val inStrongBox = KeySecurity.generateWithFallback(
            true,
            { strongBox ->
                c.made += strongBox
                if (strongBox) throw ProviderException("strongbox")
            },
            { throw IllegalStateException("keystore busy") },
        )
        assertFalse(inStrongBox)
        assertEquals(listOf(true, false), c.made)
    }

    @Test
    fun aTeeFailureAfterStrongBoxIsThrown() {
        val tee = ProviderException("tee")
        val e = assertThrows(ProviderException::class.java) {
            KeySecurity.generateWithFallback(
                true,
                { strongBox -> throw if (strongBox) ProviderException("strongbox") else tee },
                {},
            )
        }
        assertSame(tee, e)
    }

    @Test
    fun aTeeFailureWithoutStrongBoxIsThrown() {
        val tee = ProviderException("tee")
        val e = assertThrows(ProviderException::class.java) {
            KeySecurity.generateWithFallback(false, { throw tee }, {})
        }
        assertSame(tee, e)
    }

    @Test
    fun anotherStrongBoxErrorFailsClosed() {
        val c = Calls()
        val other = IllegalStateException("not a provider error")
        val e = assertThrows(IllegalStateException::class.java) {
            KeySecurity.generateWithFallback(
                true,
                { strongBox ->
                    c.made += strongBox
                    throw other
                },
                { c.cleared++ },
            )
        }
        assertSame(other, e)
        assertEquals(listOf(true), c.made)
        assertEquals(0, c.cleared)
    }
}
