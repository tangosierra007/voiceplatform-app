package au.com.voiceplatform.app.keys

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.ProviderException
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/**
 * The device key that binds this phone's refresh token (spec 22, Sign-in
 * item 6): a P-256 signing key in Android Keystore, in StrongBox when the
 * phone has one. The private key never leaves the Keystore. The only log is
 * one fixed line on the phone when the key is software-only
 * ([KeySecurity.SOFTWARE_ONLY_NOTE]): no key material, alias or public key.
 */
class DeviceKeyStore(private val context: Context) : DeviceKeysApi {
    companion object {
        const val ALIAS = "voiceplatform.device.v1"
        private const val PROVIDER = "AndroidKeyStore"
        private const val B64 = Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING
    }

    private val keyStore: KeyStore = KeyStore.getInstance(PROVIDER).apply { load(null) }

    override fun ensureKey(): DeviceKeyInfo {
        if (!keyStore.containsAlias(ALIAS)) generate()
        val cert = keyStore.getCertificate(ALIAS)
        // 3887 FX2: a software-only key is logged here only. Sign-in goes on and
        // nothing about the level is sent to the server (no contract field yet).
        val level = keyLevel()
        KeySecurity.noteFor(level)?.let { Log.w(KeySecurity.TAG, it) }
        return DeviceKeyInfo(
            publicKeySpki = Base64.encodeToString(cert.publicKey.encoded, B64),
            strongBox = KeySecurity.reportsStrongBox(Build.VERSION.SDK_INT, level, generatedInStrongBox),
        )
    }

    override fun sign(message: String): String {
        if (!keyStore.containsAlias(ALIAS)) throw FlutterError("no_key", "No device key", null)
        val key = keyStore.getKey(ALIAS, null) as PrivateKey
        val sig = Signature.getInstance("SHA256withECDSA")
        sig.initSign(key)
        sig.update(message.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(sig.sign(), B64)
    }

    override fun deleteKey() {
        if (keyStore.containsAlias(ALIAS)) keyStore.deleteEntry(ALIAS)
    }

    private var generatedInStrongBox: Boolean? = null

    /**
     * The key's security level from its KeyInfo: securityLevel on Android 12+
     * (API 31), isInsideSecureHardware on Android 10-11 (API 29-30). A failed
     * read is UNKNOWN and never stops the sign-in.
     */
    private fun keyLevel(): KeyLevel =
        try {
            val key = keyStore.getKey(ALIAS, null) as PrivateKey
            val info = KeyFactory.getInstance(key.algorithm, PROVIDER).getKeySpec(key, KeyInfo::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                KeyLevel.fromSecurityLevel(info.securityLevel)
            } else {
                @Suppress("DEPRECATION")
                val inside = info.isInsideSecureHardware
                KeyLevel.fromInsideSecureHardware(inside)
            }
        } catch (e: GeneralSecurityException) {
            KeyLevel.UNKNOWN
        } catch (e: ProviderException) {
            KeyLevel.UNKNOWN
        }

    private fun generate() {
        val hasStrongBox = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)
        // 3887 FX3: any ProviderException from StrongBox (StrongBoxUnavailableException
        // is one) clears a half-made alias and falls back to the TEE Keystore.
        generatedInStrongBox = KeySecurity.generateWithFallback(
            hasStrongBox = hasStrongBox,
            make = { strongBox -> generate(strongBox) },
            clear = { if (keyStore.containsAlias(ALIAS)) keyStore.deleteEntry(ALIAS) },
        )
    }

    private fun generate(strongBox: Boolean) {
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .apply { if (strongBox) setIsStrongBoxBacked(true) }
            .build()
        KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, PROVIDER).run {
            initialize(spec)
            generateKeyPair()
        }
    }
}
