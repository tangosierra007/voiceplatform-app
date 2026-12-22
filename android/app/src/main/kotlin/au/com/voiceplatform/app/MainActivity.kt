package au.com.voiceplatform.app

import android.os.SystemClock
import au.com.voiceplatform.app.keys.DeviceKeyStore
import au.com.voiceplatform.app.keys.DeviceKeysApi
import au.com.voiceplatform.vp_linphone.AppFront
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

// FlutterFragmentActivity: local_auth (biometric unlock) needs a FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        DeviceKeysApi.setUp(flutterEngine.dartExecutor.binaryMessenger, DeviceKeyStore(applicationContext))
    }

    // B989: a touch or key here after a call answered from its notification
    // means the user is working in the app, so the end of the call keeps it
    // in front (AppFront).
    override fun onUserInteraction() {
        super.onUserInteraction()
        AppFront.app.userInteracted(SystemClock.uptimeMillis())
    }
}
