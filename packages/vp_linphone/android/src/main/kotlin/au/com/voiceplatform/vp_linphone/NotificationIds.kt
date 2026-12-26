package au.com.voiceplatform.vp_linphone

/**
 * Notification ids for ringing calls: one per call id, kept until the call's
 * notification is cancelled, and never shared by two live calls (a hash of the
 * call id into a small range collided in 1 of 256 cases). Free of Android
 * types so the JVM tests cover it.
 */
class NotificationIds(private val base: Int = 0x5700, private val span: Int = 0x1000) {
    private val ids = HashMap<String, Int>()
    private var next = 0

    /** The call's id: the same every time until [release]; a new one for a call not seen. */
    @Synchronized
    fun idFor(callId: String): Int = ids.getOrPut(callId) {
        var id: Int
        var tries = 0
        do {
            id = base + next
            next = (next + 1) % span
            tries++
        } while (ids.containsValue(id) && tries <= span)
        id
    }

    /** The call's notification is gone: its id is free again. Null when none was given. */
    @Synchronized
    fun release(callId: String): Int? = ids.remove(callId)
}
