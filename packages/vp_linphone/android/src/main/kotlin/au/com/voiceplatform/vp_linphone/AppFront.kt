package au.com.voiceplatform.vp_linphone

/**
 * B989: a call that rang while another app or the lock screen was in front,
 * and was then opened from its notification (Answer, a tap on it, or the
 * full-screen intent), hands the phone back there when the last call ends,
 * as the phone's own dialler does. Without it the app's tabs (the Keypad)
 * stayed in front after the hang-up.
 *
 * "In front" means the app's activity is started, or it stopped because the
 * screen went off: it is then still the top app under the lock screen, and
 * the user goes back to it after unlocking, as before. Calls the user opened
 * with the app already in front, or reached through the app itself (the
 * launcher, Recents), keep today's behaviour.
 *
 * Decided when the call first rings: once the notification is tapped, the
 * app's activity starts under [CallActionActivity] and can't tell any more
 * what was in front before. A process started by a push has no activity, so
 * a call ringing then rang outside the app.
 *
 * Only a user who never touched the app after the call was answered is sent
 * back (the lead, 22 Dec, review 3354 M1): a touch or key on the app's
 * activity once the call is up (Add call, a transfer, the tabs) means they
 * are working in the app, and it stays. The one exception is the tap on the
 * call screen's own Hang up, which ends the call as the phone's dialler does.
 *
 * Android only: [VpLinphonePlugin] takes the hand-back as the engine reports
 * the last call ended and moves the app's task to the back itself; the
 * shared Dart call flow is unchanged.
 */
class AppFront {
    private var started = false
    private var underLock = false
    private val rang = HashSet<String>()
    private val rangOutside = HashSet<String>()
    private var handBack = false
    private var up = false
    private var touches = 0
    private var lastTouchAt = 0L

    /** The app's activity started (it shows). */
    @Synchronized
    fun activityStarted() {
        started = true
        underLock = false
    }

    /** The app's activity stopped; [screenOn] false when the screen went off (it's the top app under the lock screen). */
    @Synchronized
    fun activityStopped(screenOn: Boolean) {
        started = false
        underLock = !screenOn
    }

    /** The app's activity is gone (destroyed, or the plugin let go of it). */
    @Synchronized
    fun activityGone() {
        started = false
        underLock = false
    }

    val inFront: Boolean
        @Synchronized get() = started || underLock

    /**
     * The engine tracks a new call (incoming or outgoing). With no other call
     * ringing or up, everything starts afresh: a hand-back that was never
     * taken (the last call ended while the plugin had no activity) can't move
     * the app at the end of a call that never reached its notification
     * (review 3354 L1).
     */
    @Synchronized
    fun tracked(othersLive: Boolean) {
        if (!othersLive) reset()
    }

    /**
     * [callId]'s incoming notification is shown. It is shown again when the
     * ringer is silenced or another call ends: only the first show counts.
     * The first ring with no other call ringing or up starts afresh too.
     */
    @Synchronized
    fun ringing(callId: String, othersLive: Boolean) {
        if (callId in rang) return
        if (!othersLive) reset()
        rang.add(callId)
        if (!inFront) rangOutside.add(callId)
    }

    /** The notification opened the app for [callId] (its token checked). */
    @Synchronized
    fun openedFromNotification(callId: String) {
        if (callId in rangOutside) handBack = true
    }

    /**
     * A call is connected. The first time while a hand-back is due, touches
     * start to count: those before (Answer or Decline on the Incoming
     * screen) are part of taking the call.
     */
    @Synchronized
    fun callUp() {
        if (handBack && !up) {
            up = true
            touches = 0
        }
    }

    /** A touch or key on the app's activity ([now] in uptime ms). */
    @Synchronized
    fun userInteracted(now: Long) {
        if (!handBack || !up) return
        touches++
        lastTouchAt = now
    }

    /**
     * The app hung up a call ([now] in uptime ms). The touch just before it
     * (within [HANG_UP_TAP_MS]) was the Hang up button, so it doesn't count.
     */
    @Synchronized
    fun hungUpFromApp(now: Long) {
        if (touches > 0 && now - lastTouchAt in 0..HANG_UP_TAP_MS) {
            touches--
            lastTouchAt = 0L
        }
    }

    /**
     * The user placed a call from the app (the keypad, Recents, Add call, a
     * transfer's consult call): they are using the app, so its end doesn't
     * hand the phone back. This also drops a hand-back that was never taken,
     * so it can't move the app when this outgoing call ends. A later incoming
     * call starts afresh in [ringing].
     */
    @Synchronized
    fun dialled() {
        handBack = false
        rangOutside.clear()
    }

    /** At the last call's end: true once if the app should go to the back (no touch counted). */
    @Synchronized
    fun takeHandBack(): Boolean {
        val h = handBack && touches == 0
        reset()
        return h
    }

    /**
     * The engine reported a call ended. True once, when it was the last call
     * ([liveCall] false), its hand-back is due, the user didn't touch the app
     * after the answer, and the app still shows (or is the top app under the
     * lock screen): the task should go to the back. A user who left the app
     * during the call stays where they went; the hand-back is spent all the
     * same. A call still ringing or up keeps it.
     */
    @Synchronized
    fun moveBackNow(liveCall: Boolean): Boolean {
        if (liveCall) return false
        return takeHandBack() && inFront
    }

    private fun reset() {
        rang.clear()
        rangOutside.clear()
        handBack = false
        up = false
        touches = 0
        lastTouchAt = 0L
    }

    companion object {
        /** The Hang up tap's ACTION_DOWN comes this close before the app's hang-up. */
        const val HANG_UP_TAP_MS = 2000L

        /** The process's one, fed by [VpLinphonePlugin], [IncomingCallNotifier], [CallActionActivity], [LinphoneEngine] and the app's MainActivity. */
        val app = AppFront()
    }
}
