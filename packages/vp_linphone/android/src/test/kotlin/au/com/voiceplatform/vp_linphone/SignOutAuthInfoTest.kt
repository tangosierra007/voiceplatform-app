package au.com.voiceplatform.vp_linphone

import java.lang.reflect.Proxy
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.linphone.core.Account
import org.linphone.core.AuthInfo
import org.linphone.core.Core
import org.linphone.core.RegistrationState
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Sign-out takes the SIP password out of liblinphone: the Core's auth list
 * is empty afterwards (iOS review, 22 Dec). liblinphone's Core needs the
 * native library, so these run on a stand-in Core that behaves as liblinphone
 * 5.x does where it matters: `addAuthInfo` keeps a clone, not the caller's
 * object. With `removeOnlyItsOwnObjects` the stand-in also refuses to remove
 * by anything but the very object it holds (the iOS review's premise; the real
 * `linphone_core_remove_auth_info` finds by username and domain).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SignOutAuthInfoTest {

    @Before
    fun setUp() {
        LinphoneEngine.resetLogForTest()
    }

    @After
    fun tearDown() {
        LinphoneEngine.useCoreForTest(null, null)
    }

    @Test
    fun theAppsSignOutEmptiesTheCoresAuthList() {
        val core = FakeAuthCore(removeOnlyItsOwnObjects = true)
        core.core.addAuthInfo(fakeAuth("app-abcde12345", "tenant.example.test", "first-password"))
        LinphoneEngine.useCoreForTest(core.core, fakeAccount(RegistrationState.None))
        var done = false
        LinphoneEngine.unregister { done = true }
        assertTrue(done)
        assertEquals(emptyList<String?>(), core.held.map { it.username })
    }

    @Test
    fun aSignOutAfterARegisterThatFailedEmptiesTheCoresAuthList() {
        // registerNow adds the AuthInfo before the account; an account that
        // can't be added leaves the Core with the password and no account.
        val core = FakeAuthCore(removeOnlyItsOwnObjects = false)
        core.core.addAuthInfo(fakeAuth("app-abcde12345", "tenant.example.test", "first-password"))
        LinphoneEngine.useCoreForTest(core.core, null)
        var done = false
        LinphoneEngine.unregister { done = true }
        assertTrue(done)
        assertEquals(emptyList<String?>(), core.held.map { it.username })
    }

    @Test
    fun aRegisterWhoseAccountFailsForgetsTheAuthInfo() {
        // registerNow needs liblinphone's Factory, so this one reads the source.
        val src = java.io.File("src/main/kotlin/au/com/voiceplatform/vp_linphone/LinphoneEngine.kt").readText()
        val body = src.substringAfter("private fun registerNow(").substringBefore("private fun applyPush(")
        assertTrue("the Core gets the AuthInfo through CoreAuth.add", "CoreAuth.add(c, auth)" in body)
        val afterAdd = body.substringAfter("CoreAuth.add(c, auth)")
        assertTrue("a failure after the add forgets it", Regex("""catch \(t: Throwable\) \{\s*CoreAuth\.forgetAll\(c\)""").containsMatchIn(afterAdd))
        assertTrue("no addAuthInfo but CoreAuth's", "addAuthInfo" !in src.replace("CoreAuth.add", ""))
    }
}

/** liblinphone's auth list on the JVM: a clone on add, as `linphone_core_add_auth_info`. */
internal class FakeAuthCore(
    private val removeOnlyItsOwnObjects: Boolean,
    private val clearDoesNothing: Boolean = false,
    private val removeDoesNothing: Boolean = false,
) {
    val held = mutableListOf<AuthInfo>()

    val core: Core = fake(Core::class.java) { name, a ->
        when (name) {
            "addAuthInfo" -> {
                val info = a[0] as AuthInfo
                held += fakeAuth(info.username, info.domain, info.password, info.realm)
                null
            }
            "removeAuthInfo" -> {
                val info = a[0] as AuthInfo
                val match = if (removeOnlyItsOwnObjects) {
                    held.firstOrNull { it === info }
                } else {
                    held.firstOrNull { it.username == info.username && it.domain == info.domain }
                }
                if (!removeDoesNothing) match?.let { held.remove(it) }
                null
            }
            "clearAllAuthInfo" -> {
                if (!clearDoesNothing) held.clear()
                null
            }
            "getAuthInfoList" -> held.toTypedArray()
            "removeAccount" -> null
            else -> throw UnsupportedOperationException("Core.$name")
        }
    }
}

internal fun fakeAuth(username: String?, domain: String?, password: String?, realm: String? = null): AuthInfo {
    val f = mutableMapOf("Username" to username, "Domain" to domain, "Password" to password, "Realm" to realm)
    return fake(AuthInfo::class.java) { name, a ->
        val field = name.drop(3)
        when {
            name.startsWith("get") && field in f -> f[field]
            name.startsWith("set") && field in f -> { f[field] = a[0] as String?; null }
            else -> throw UnsupportedOperationException("AuthInfo.$name")
        }
    }
}

internal fun fakeAccount(state: RegistrationState): Account = fake(Account::class.java) { name, _ ->
    when (name) {
        "getState" -> state
        else -> throw UnsupportedOperationException("Account.$name")
    }
}

/** A liblinphone interface on the JVM: identity equality, the rest from [handle]. */
@Suppress("UNCHECKED_CAST")
internal fun <T> fake(type: Class<T>, handle: (String, Array<out Any?>) -> Any?): T =
    Proxy.newProxyInstance(type.classLoader, arrayOf(type)) { p, m, args ->
        val a = args ?: emptyArray()
        when (m.name) {
            "hashCode" -> System.identityHashCode(p)
            "equals" -> p === a[0]
            "toString" -> "fake ${type.simpleName}"
            else -> handle(m.name, a)
        }
    } as T
