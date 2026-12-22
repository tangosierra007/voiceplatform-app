package au.com.voiceplatform.vp_linphone

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** liblinphone's copy of the SIP password, on the stand-in Core of [SignOutAuthInfoTest]. */
class CoreAuthTest {

    @Test
    fun theCoreKeepsItsOwnCopyAndTheCallersLosesThePassword() {
        val core = FakeAuthCore(removeOnlyItsOwnObjects = true)
        val callers = fakeAuth("app-abcde12345", "tenant.example.test", "first-password")
        CoreAuth.add(core.core, callers)
        assertEquals(listOf<String?>("first-password"), core.held.map { it.password })
        assertNull(callers.password)
    }

    @Test
    fun forgetAllRemovesTheCoresOwnObjectsEvenIfClearDidNothing() {
        val core = FakeAuthCore(removeOnlyItsOwnObjects = true, clearDoesNothing = true)
        CoreAuth.add(core.core, fakeAuth("app-abcde12345", "tenant.example.test", "first-password"))
        CoreAuth.add(core.core, fakeAuth("app-fghij67890", "other.example.test", "second-password"))
        CoreAuth.forgetAll(core.core)
        assertEquals(emptyList(), core.held.map { it.username })
    }

    @Test
    fun forgetAllEmptiesTheListEvenIfRemoveKnewNothing() {
        val core = FakeAuthCore(removeOnlyItsOwnObjects = true, removeDoesNothing = true)
        CoreAuth.add(core.core, fakeAuth("app-abcde12345", "tenant.example.test", "first-password"))
        CoreAuth.forgetAll(core.core)
        assertEquals(emptyList(), core.held.map { it.username })
    }
}
