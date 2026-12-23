package au.com.voiceplatform.app.keys

import android.os.Build
import android.security.keystore.KeyProperties
import java.security.ProviderException

/**
 * Where the device key lives, as the phone reports it (3887 FX2). The phone
 * reports it, nobody verifies it: there is no attestation yet (FX1), so this
 * is for the phone's own log, never a trust decision.
 */
enum class KeyLevel {
    /** StrongBox (only Android 12+ can say so). */
    STRONGBOX,

    /** The TEE (only Android 12+ can say so). */
    TEE,

    /** Secure hardware of a kind not named: Android 10-11, or SECURITY_LEVEL_UNKNOWN_SECURE. */
    SECURE_HARDWARE,

    /** No secure hardware: an emulator, an uncertified phone or a custom ROM. */
    SOFTWARE,

    /** The phone didn't say, or the read failed. */
    UNKNOWN,
    ;

    companion object {
        /** Android 12+ (API 31): KeyInfo.getSecurityLevel(). */
        fun fromSecurityLevel(level: Int): KeyLevel =
            when (level) {
                KeyProperties.SECURITY_LEVEL_STRONGBOX -> STRONGBOX
                KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> TEE
                KeyProperties.SECURITY_LEVEL_UNKNOWN_SECURE -> SECURE_HARDWARE
                KeyProperties.SECURITY_LEVEL_SOFTWARE -> SOFTWARE
                else -> UNKNOWN
            }

        /** Android 10-11 (API 29-30): KeyInfo.isInsideSecureHardware() (TEE or StrongBox). */
        fun fromInsideSecureHardware(inside: Boolean): KeyLevel = if (inside) SECURE_HARDWARE else SOFTWARE
    }
}

/** The device key's pure rules, kept apart from Keystore so plain unit tests can pin them. */
object KeySecurity {
    const val TAG = "VPDeviceKey"

    /** The whole log line for a software-only key: fixed text, no key material, alias or public key. */
    const val SOFTWARE_ONLY_NOTE =
        "Device key is software-only (no secure hardware reported); sign-in continues"

    /** The line to log for [level], or null when there is nothing to log (3887 FX2). */
    fun noteFor(level: KeyLevel): String? = if (level == KeyLevel.SOFTWARE) SOFTWARE_ONLY_NOTE else null

    /**
     * DeviceKeyInfo.strongBox, as before: the key's own level on Android 12+;
     * on Android 10-11, as generated this run (only in memory), and never for a
     * key the phone says is software-only.
     */
    fun reportsStrongBox(sdkInt: Int, level: KeyLevel, generatedInStrongBox: Boolean?): Boolean =
        if (sdkInt >= Build.VERSION_CODES.S) {
            level == KeyLevel.STRONGBOX
        } else {
            generatedInStrongBox == true && level != KeyLevel.SOFTWARE
        }

    /**
     * Makes the key, in StrongBox first when the phone has one (3887 FX3).
     * Any ProviderException from the StrongBox attempt (StrongBoxUnavailableException
     * is one; some phones throw a plain ProviderException from a StrongBox they
     * advertise) clears a half-made alias and falls back to the TEE Keystore.
     * Anything else from StrongBox, and any failure in the TEE, is thrown: there
     * is no software fallback.
     *
     * @return true when the key was made in StrongBox.
     */
    fun generateWithFallback(
        hasStrongBox: Boolean,
        make: (strongBox: Boolean) -> Unit,
        clear: () -> Unit,
    ): Boolean {
        if (hasStrongBox) {
            try {
                make(true)
                return true
            } catch (e: ProviderException) {
                // Best effort: the TEE attempt below makes the alias again either way.
                try {
                    clear()
                } catch (ignored: Exception) {
                }
            }
        }
        make(false)
        return false
    }
}
