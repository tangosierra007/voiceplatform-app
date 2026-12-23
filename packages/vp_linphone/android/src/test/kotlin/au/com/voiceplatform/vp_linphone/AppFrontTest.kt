package au.com.voiceplatform.vp_linphone

import java.io.File
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * B989: after a call opened from its notification while another app (or the
 * lock screen) was in front, the end of the call hands the phone back there;
 * a call the user took with the app in front stays in the app, as before.
 */
class AppFrontTest {

    private fun inApp() = AppFront().apply { activityStarted() }
    private fun inSettings() = AppFront().apply { activityStarted(); activityStopped(screenOn = true) }

    @Test
    fun answeredFromTheNotificationOverAnotherAppGoesBackThere() {
        val f = inSettings()
        assertFalse(f.inFront)
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        // Answer (or the tap) brings the app's activity up under the gate.
        f.activityStarted()
        assertTrue(f.takeHandBack())
        assertFalse(f.takeHandBack(), "once")
    }

    @Test
    fun answeredFromTheNotificationWithTheAppInFrontStaysInTheApp() {
        val f = inApp()
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        assertFalse(f.takeHandBack())
    }

    @Test
    fun aCallReachedThroughTheAppItselfStaysInTheApp() {
        // Rang over Settings, but the user opened the app from the launcher
        // or Recents and answered there: no notification, today's behaviour.
        val f = inSettings()
        f.ringing("c1", othersLive = false)
        f.activityStarted()
        assertFalse(f.takeHandBack())
    }

    @Test
    fun aColdStartFromAPushRangOutsideTheApp() {
        // No activity at all: the process was started by the push.
        val f = AppFront()
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        assertTrue(f.takeHandBack())
    }

    @Test
    fun theLockScreenOverAnotherAppGoesBackToTheLockScreen() {
        // Settings in front, then the phone locked: the app was already stopped.
        val f = inSettings()
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        assertTrue(f.takeHandBack())
    }

    @Test
    fun theLockScreenOverTheAppKeepsTheAppUnderIt() {
        // The app was in front when the screen went off: it is still the top
        // app under the lock screen, so the call doesn't move it.
        val f = inApp()
        f.activityStopped(screenOn = false)
        assertTrue(f.inFront)
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        assertFalse(f.takeHandBack())
    }

    @Test
    fun unlockedIntoTheAppThenLeftForAnotherAppCountsAsOutside() {
        val f = inApp()
        f.activityStopped(screenOn = false)
        f.activityStarted()
        f.activityStopped(screenOn = true)
        assertFalse(f.inFront)
    }

    @Test
    fun theActivityGoneMeansOutside() {
        val f = inApp()
        f.activityGone()
        assertFalse(f.inFront)
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        assertTrue(f.takeHandBack())
    }

    @Test
    fun onlyTheFirstShowOfTheNotificationCounts() {
        // Silenced (volume key) after the app came up: the same call re-shows.
        val f = inSettings()
        f.ringing("c1", othersLive = false)
        f.activityStarted()
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        assertTrue(f.takeHandBack())
    }

    @Test
    fun aWaitingCallKeepsTheFirstCallsHandBack() {
        val f = inSettings()
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        f.activityStarted()
        // A second call rings while the first is up, the app now in front.
        f.ringing("c2", othersLive = true)
        f.openedFromNotification("c2")
        assertTrue(f.takeHandBack())
    }

    @Test
    fun aHandBackNeverTakenDoesNotMoveALaterCall() {
        // Opened from the notification over Settings, but the call ended
        // away from its screen (the user was on the keypad): never taken.
        val f = inSettings()
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        f.activityStarted()
        // The next call rings with the app in front and no other call.
        f.ringing("c2", othersLive = false)
        f.openedFromNotification("c2")
        assertFalse(f.takeHandBack())
    }

    @Test
    fun aHandBackNeverTakenDoesNotMoveALaterOutgoingCall() {
        // Opened from the notification over Settings; the user went to Add
        // call (the keypad) and the caller hung up, so the hand-back was
        // never taken. Then the user calls out from the keypad: when that
        // call ends on its screen, the app stays in front.
        val f = inSettings()
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        f.activityStarted()
        f.dialled()
        assertFalse(f.takeHandBack())
    }

    @Test
    fun aCallPlacedDuringTheCallKeepsTheUserInTheApp() {
        // Answered from the notification over Settings, then Add call and a
        // second call dialled: the user is using the app, so no hand-back.
        val f = inSettings()
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c1")
        f.activityStarted()
        f.dialled()
        // A late re-show of the first call's notification changes nothing.
        f.ringing("c1", othersLive = true)
        f.openedFromNotification("c1")
        assertFalse(f.takeHandBack())
    }

    @Test
    fun anIncomingCallAfterAnOutgoingOneStillHandsBack() {
        // dialled() only drops what came before: a later call that rings
        // over Settings and is opened from its notification hands back.
        val f = inSettings()
        f.dialled()
        f.ringing("c2", othersLive = false)
        f.openedFromNotification("c2")
        assertTrue(f.takeHandBack())
    }

    @Test
    fun aTokenForAnotherCallChangesNothing() {
        val f = inSettings()
        f.ringing("c1", othersLive = false)
        f.openedFromNotification("c9")
        assertFalse(f.takeHandBack())
    }

    // ---- wiring (the Android parts have no unit test harness here)

    private fun src(name: String) = File("src/main/kotlin/au/com/voiceplatform/vp_linphone/$name").readText()

    @Test
    fun theNotificationRecordsTheRingBeforeAnythingElse() {
        val show = src("IncomingCallNotifier.kt").substringAfter("fun show(").substringBefore("fun silence(")
        val ring = show.indexOf("AppFront.app.ringing(info.callId, othersLive = LinphoneEngine.hasOtherLiveCall(info.callId))")
        assertTrue(ring >= 0)
        assertTrue(ring < show.indexOf("val token = gate.issue("))
    }

    @Test
    fun onlyATokenCheckedTapMarksTheCallOpenedFromTheNotification() {
        val gate = src("CallActionActivity.kt")
        val opened = gate.indexOf("AppFront.app.openedFromNotification(callId)")
        assertTrue(opened > gate.indexOf("IncomingCallNotifier.gate.authorise(action, callId, token)"))
        assertTrue(opened < gate.indexOf("PendingUiRequest.post(request)"))
    }

    @Test
    fun thePluginFollowsOnlyTheAppsOwnActivity() {
        val plugin = src("VpLinphonePlugin.kt")
        assertTrue("if (a === activity) AppFront.app.activityStarted()" in plugin)
        assertTrue("if (a === activity) AppFront.app.activityStopped(screenOn = screenOn())" in plugin)
        val detach = plugin.substringAfter("override fun onDetachedFromActivity() {").substringBefore("\n    }\n")
        assertTrue("AppFront.app.activityGone()" in detach)
    }

    @Test
    fun aPlacedCallDropsTheHandBack() {
        val call = src("LinphoneEngine.kt").substringAfter("fun call(number: String, callerId: String?): String {")
            .substringBefore("\n    }\n")
        val dialled = call.indexOf("AppFront.app.dialled()")
        // Once the INVITE exists (a refused or failed call changes nothing),
        // and before the Dart side hears of the call.
        assertTrue(dialled > call.indexOf("val t = track(call)"))
        assertTrue(dialled < call.indexOf("emitCall(t)"))
    }

    @Test
    fun theTaskGoesBackOnlyWithNoCallLeft() {
        val plugin = src("VpLinphonePlugin.kt")
        val body = plugin.substringAfter("override fun moveToBackAfterCall(): Boolean {").substringBefore("\n    }\n")
        // The live-call check comes first, so a ringing call keeps the hand-back.
        assertTrue("if (LinphoneEngine.hasLiveCall || !AppFront.app.takeHandBack()) return false" in body)
        assertTrue("a.moveTaskToBack(true)" in body)
        assertFalse("finish" in body, "the activity stays: only its task moves back")
    }
}
