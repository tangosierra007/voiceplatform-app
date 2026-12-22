package au.com.voiceplatform.vp_linphone

import org.linphone.core.AuthInfo
import org.linphone.core.Core

/**
 * liblinphone's copy of the SIP password.
 *
 * `Core.addAuthInfo` keeps a clone of the AuthInfo it's given
 * (`linphone_core_add_auth_info`), so the caller's object is never the Core's.
 * The caller's copy loses its password as soon as the Core has its own, and
 * removing goes through the Core's own objects, then the whole list (the app
 * has one account). Clearing also cleans the `auth_info_N` sections of the
 * Core's config, which has no file (see [LinphoneEngine]).
 */
internal object CoreAuth {

    /** Hands [auth] to [c]; [auth] itself keeps no password afterwards. */
    fun add(c: Core, auth: AuthInfo) {
        try {
            c.addAuthInfo(auth)
        } finally {
            auth.password = null
        }
    }

    /** Every AuthInfo [c] holds goes: its own objects first, then the list. */
    fun forgetAll(c: Core) {
        for (info in c.authInfoList) c.removeAuthInfo(info)
        c.clearAllAuthInfo()
    }
}
