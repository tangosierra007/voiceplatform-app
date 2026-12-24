import 'package:shared_preferences/shared_preferences.dart';

import '../diagnostics/refusal_diagnostic.dart' show RefusalDiagnosticStore;
import '../platform/device_keys.dart';
import 'session_store.dart';

/// Set on an iPhone once this install has started. It sits with the app's
/// settings, which go when the app is deleted.
const installedKey = 'vp.installed';

/// iPhone: deleting the app leaves its keychain items behind, so a new
/// install would open signed in as whoever had it before. On an install's
/// first start the stored session and the device key go. True when they did.
///
/// Only when there is no marker and no other setting either: signing in
/// leaves several, so an update from a build that had no marker never signs
/// anyone out. The caller has read the keychain first, which proves the phone
/// has been unlocked since it restarted: before that the settings can't be
/// read either, and would look like a new install's.
Future<bool> wipeIfNewInstall({
  required SharedPreferences prefs,
  required SessionStore store,
  required DeviceKeys keys,
}) async {
  if (prefs.containsKey(installedKey)) return false;
  // What was read at launch may be from before the first unlock.
  await prefs.reload();
  if (prefs.containsKey(installedKey)) return false;
  final fresh = prefs.getKeys().isEmpty;
  if (fresh) {
    // A failure leaves no marker, so the next start tries again.
    await store.clear();
    await keys.delete();
  }
  try {
    await prefs.setBool(installedKey, true);
  } catch (_) {
    // Nothing was wiped: a marker that won't write is no reason to lose the
    // session. The next start tries again.
    if (fresh) rethrow;
  }
  return fresh;
}

/// iPhone: restoring a backup to a new phone brings the settings but not the
/// keychain, so nobody is signed in and "microphone already asked", the
/// contacts flag and the rest are the old phone's. With no session every
/// setting goes, as at sign-out: what a normal sign-out leaves is kept (the
/// marker, and a licence refusal's note for support). True when any went.
///
/// The caller has found no session. [store] must prove the keychain is open:
/// one that isn't may only look empty.
Future<bool> clearRestoredSettings({
  required SharedPreferences prefs,
  required SessionStore store,
}) async {
  final left = prefs.getKeys().difference({
    installedKey,
    RefusalDiagnosticStore.key,
  });
  if (left.isEmpty) return false;
  await store.checkOpen();
  for (final key in left) {
    await prefs.remove(key);
  }
  return true;
}
