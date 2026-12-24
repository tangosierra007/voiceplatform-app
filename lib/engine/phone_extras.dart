import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vp_linphone/vp_linphone.dart'
    show VpBatteryStatus, VpLinphoneEngine, VpPushMessage;

import 'engine_provider.dart';

export 'package:vp_linphone/vp_linphone.dart'
    show VpBatteryStatus, VpPushMessage, VpPushType;

/// What the engine (WS3) tells the app beyond calls: data pushes for the app
/// and, on Android, the battery and lock screen facts. Nothing with the fake engine.
abstract interface class PhoneExtras {
  /// `voicemail`, `message`, `signed_out`, `config` while the app runs.
  Stream<VpPushMessage> get pushes;

  /// Those that arrived while it was not running, once.
  Future<List<VpPushMessage>> takePendingPushes();

  /// Null when not known (not Android, or the engine is not running).
  Future<VpBatteryStatus?> battery();

  Future<void> openBatterySettings();

  /// Whether an incoming call may show over the lock screen (full-screen
  /// notifications, Android 14 and later). True where it can't be told, so
  /// a failed check never nags.
  Future<bool> canUseFullScreen();

  /// Android's full-screen notifications page for this app.
  Future<void> openFullScreenSettings();

  /// The id of each call that rang while full-screen was denied, so it
  /// showed only as a notification.
  Stream<String> get fullScreenDeniedCalls;

  /// Whether the phone's lock screen is up, including while the call screen
  /// shows over it. Android's permission prompts can't show over the lock
  /// screen: one opened then takes the screen and the lock screen comes back
  /// over the call (FU69). False where it can't be told.
  Future<bool> isLocked();

  /// The last call ended with its screen showing. If that call rang while
  /// another app or the lock screen was in front, and the user opened it
  /// from its notification, the app goes behind that app or the lock screen
  /// again (B989); the engine decides. True if it did; false where it can't.
  Future<bool> moveToBackAfterCall();
}

class _LinphoneExtras implements PhoneExtras {
  const _LinphoneExtras(this.engine);
  final VpLinphoneEngine engine;

  @override
  Stream<VpPushMessage> get pushes => engine.pushMessages;

  @override
  Future<List<VpPushMessage>> takePendingPushes() async {
    try {
      return await engine.takePendingPushes();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<VpBatteryStatus?> battery() async {
    try {
      return await engine.batteryStatus();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> openBatterySettings() =>
      engine.openBatteryOptimizationSettings();

  @override
  Future<bool> canUseFullScreen() async {
    try {
      return await engine.canUseFullScreenIntent();
    } catch (_) {
      return true;
    }
  }

  @override
  Future<void> openFullScreenSettings() async {
    try {
      await engine.openFullScreenIntentSettings();
    } catch (_) {
      // No settings page to open: nothing more to do.
    }
  }

  @override
  Stream<String> get fullScreenDeniedCalls => engine.fullScreenIntentDenied;

  @override
  Future<bool> isLocked() async {
    try {
      return await engine.isKeyguardLocked();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> moveToBackAfterCall() async {
    try {
      return await engine.moveToBackAfterCall();
    } catch (_) {
      return false;
    }
  }
}

/// iPhone: the data pushes only. CallKit shows calls on the lock screen, iOS
/// has no battery exemption or full-screen setting, and no permission prompt
/// waits for an unlock, so nothing asks the engine about them and Me shows
/// no card.
class _IosExtras extends _NoExtras {
  const _IosExtras(this.engine);
  final VpLinphoneEngine engine;

  @override
  Stream<VpPushMessage> get pushes => engine.pushMessages;

  @override
  Future<List<VpPushMessage>> takePendingPushes() =>
      _LinphoneExtras(engine).takePendingPushes();
}

class _NoExtras implements PhoneExtras {
  const _NoExtras();

  @override
  Stream<VpPushMessage> get pushes => const Stream.empty();

  @override
  Future<List<VpPushMessage>> takePendingPushes() async => const [];

  @override
  Future<VpBatteryStatus?> battery() async => null;

  @override
  Future<void> openBatterySettings() async {}

  @override
  Future<bool> canUseFullScreen() async => true;

  @override
  Future<void> openFullScreenSettings() async {}

  @override
  Stream<String> get fullScreenDeniedCalls => const Stream.empty();

  @override
  Future<bool> isLocked() async => false;

  @override
  Future<bool> moveToBackAfterCall() async => false;
}

final phoneExtrasProvider = Provider<PhoneExtras>((ref) {
  final engine = ref.watch(callEngineProvider);
  if (engine is! VpLinphoneEngine) return const _NoExtras();
  return defaultTargetPlatform == TargetPlatform.iOS
      ? _IosExtras(engine)
      : _LinphoneExtras(engine);
});

/// Late push wakes in the last 7 days at which the Me battery card shows.
/// Decided (coordinator, 28 Oct): 2, so one slow wake does not nag.
const lateWakesForBatteryCard = 2;

/// The Me battery card: shown when Android delayed call pushes this week and
/// the app is not exempt from battery optimisation.
final batteryCardProvider = FutureProvider<VpBatteryStatus?>((ref) async {
  final b = await ref.watch(phoneExtrasProvider).battery();
  if (b == null ||
      b.ignoringOptimizations ||
      b.lateWakesLastWeek < lateWakesForBatteryCard) {
    return null;
  }
  return b;
});
