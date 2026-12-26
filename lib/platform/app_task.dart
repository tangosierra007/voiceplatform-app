import 'package:flutter/services.dart';

/// The app's own Android activity (`MainActivity.kt`).
const appTaskChannel = MethodChannel('au.com.voiceplatform.app/task');

/// Puts the app behind, as Home does (FU485): Android's `moveTaskToBack`, so
/// the activity and every page open in it stay, and the person is back where
/// they were after unlocking. Where that can't be done (no such channel, or
/// Android refused), the app leaves as before ([SystemNavigator.pop]).
Future<void> moveAppToBack() async {
  try {
    if (await appTaskChannel.invokeMethod<bool>('moveTaskToBack') ?? false) {
      return;
    }
  } on MissingPluginException {
    // Not Android's activity (tests, another platform).
  } on PlatformException {
    // Android refused it.
  }
  await SystemNavigator.pop();
}
