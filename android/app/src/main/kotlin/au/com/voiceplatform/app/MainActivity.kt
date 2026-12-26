package au.com.voiceplatform.app

import au.com.voiceplatform.app.keys.DeviceKeyStore
import au.com.voiceplatform.app.keys.DeviceKeysApi
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity: local_auth (biometric unlock) needs a FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        DeviceKeysApi.setUp(flutterEngine.dartExecutor.binaryMessenger, DeviceKeyStore(applicationContext))
        // FU485: Back on the Unlock screen puts the app behind, as Home does, so
        // the activity and its pages stay (lib/platform/app_task.dart).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TASK_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "moveTaskToBack" -> result.success(moveTaskToBack(true))
                else -> result.notImplemented()
            }
        }
    }

    private companion object {
        const val TASK_CHANNEL = "au.com.voiceplatform.app/task"
    }
}
