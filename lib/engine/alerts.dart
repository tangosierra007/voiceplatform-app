import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../auth/auth.dart';
import '../calls/call_actions.dart';
import '../calls/dial_only.dart';
import '../net/api.dart';
import '../shell/shell_status.dart';
import '../shell/vp_tab_bar.dart';
import 'engine_provider.dart';
import 'push_token_input.dart';

export 'package:vp_linphone/vp_linphone.dart'
    show VpAlertMoment, VpAlertStatus, VpAlertStep, VpAlerts;

/// Ordinary notifications on an iPhone (docs/ios/NOTIFICATIONS.md). Null on
/// Android, which asks at sign-in and has FCM, and with the fake engine:
/// nothing in this file then does anything.
final alertsProvider = Provider<VpAlerts?>((ref) {
  if (defaultTargetPlatform != TargetPlatform.iOS) return null;
  if (ref.watch(callEngineProvider) is! VpLinphoneEngine) return null;
  // A lab session sends no push token.
  if (ref.watch(dialOnlyProvider) != null) return null;
  final alerts = VpAlerts();
  ref.onDispose(alerts.close);
  return alerts;
});

/// Keeps the platform's copy of the ordinary token and the number on the icon
/// up to date while the app runs. Watched by the app's root.
final alertLinkProvider = Provider<void>((ref) {
  final alerts = ref.watch(alertsProvider);
  if (alerts == null) return;

  // ------------------------------------------------------------- the token

  VpPushToken? latest;

  /// What the API took in this sign-in. A new sign-in is a new device there.
  String? sent;

  /// The one it refused as it is ([isRefusedPushToken]).
  String? refused;
  var session = 0;
  var sending = false;
  var again = false;

  bool canSend() =>
      ref.mounted &&
      ref.read(authProvider) is SignedIn &&
      ref.read(accessTokenProvider) != null;

  Future<void> sendOnce() async {
    if (!canSend()) return;
    if (latest == null) {
      final asked = await alerts.token();
      // One that came meanwhile is newer.
      latest ??= asked;
    }
    final t = latest;
    if (t == null || t.token == sent || t.token == refused || !canSend()) {
      return;
    }
    final mine = session;
    try {
      await ref
          .read(appApiProvider)
          .device
          .putDevicesMePushToken(body: pushTokenInput(t));
      if (mine == session) sent = t.token;
    } catch (e) {
      if (mine == session && isRefusedPushToken(e)) refused = t.token;
      // Sent again when the app next opens, or with the next access token.
    }
  }

  /// One at a time, so an older token never lands after a newer one.
  Future<void> send() async {
    again = true;
    if (sending) return;
    sending = true;
    try {
      while (again) {
        again = false;
        await sendOnce();
      }
    } finally {
      sending = false;
    }
  }

  // ------------------------------------------------------------- the badge

  void setBadge() {
    if (ref.read(authProvider) is! SignedIn) return;
    // Until the first counts are here the platform's number stays: an app
    // opened with no network must not wipe it.
    final known =
        ref.read(liveBadgesProvider) != null ||
        ref.read(meProvider).value != null ||
        ref.read(lastKnownShellProvider).badges != null;
    if (!known) return;
    final s = ref.read(shellStatusProvider);
    unawaited(
      alerts.setBadge(
        recents: s.recentsBadge,
        messages: s.messagesBadge,
        showsMessages: s.hasSmsLine,
      ),
    );
  }

  void apply(AuthState s) {
    if (s is AuthStarting) return;
    if (s is SignedIn) {
      setBadge();
      unawaited(send());
      return;
    }
    session++;
    sent = null;
    refused = null;
    unawaited(alerts.setBadge(recents: 0, messages: 0, showsMessages: false));
  }

  ref.listen(authProvider, (_, s) => apply(s));
  ref.listen(accessTokenProvider, (_, t) {
    if (t != null) unawaited(send());
  });
  ref.listen(shellStatusProvider, (_, _) => setBadge());
  // Also when the answer is the same as before: a push may have changed the
  // icon while the app was in the background.
  ref.listen(meProvider, (_, me) {
    if (me.hasValue && !me.isLoading) setBadge();
  });
  ref.listen(liveBadgesProvider, (_, b) {
    if (b != null) setBadge();
  });
  final subs = [
    alerts.tokens.listen((t) {
      latest = t;
      unawaited(send());
    }),
    ref.read(appResumesProvider).listen((_) => unawaited(send())),
  ];
  ref.onDispose(() {
    for (final s in subs) {
      s.cancel();
    }
  });
  apply(ref.read(authProvider));
});

/// Whether notifications are on, for Me's row. Null where there is nothing to
/// say. Read again each time the app comes to the front, perhaps from Settings.
final alertStatusProvider =
    NotifierProvider<AlertStatusNotifier, VpAlertStatus?>(
      AlertStatusNotifier.new,
    );

class AlertStatusNotifier extends Notifier<VpAlertStatus?> {
  @override
  VpAlertStatus? build() {
    if (ref.watch(alertsProvider) == null) return null;
    final sub = ref.watch(appResumesProvider).listen((_) => check());
    ref.onDispose(sub.cancel);
    scheduleMicrotask(check);
    return null;
  }

  Future<void> check() async {
    if (!ref.mounted) return;
    final now = await ref.read(alertsProvider)?.status();
    if (ref.mounted) state = now;
  }

  /// "Turn on", in our sheet or on Me: iOS's prompt, or Settings once it has
  /// been refused.
  Future<void> turnOn() async {
    final alerts = ref.read(alertsProvider);
    if (alerts == null) return;
    final step = await alerts.step(
      VpAlertMoment.turnOn,
      callUp: callUp(ref.read(callEngineProvider)),
    );
    switch (step) {
      case VpAlertStep.systemPrompt:
        await alerts.ask();
      case VpAlertStep.openSettings:
        await alerts.openSettings();
      case VpAlertStep.nothing || VpAlertStep.explain:
        break;
    }
    await check();
  }
}

/// iPhone: the microphone has been refused, so no call can be answered here.
/// False on Android, where the call screens ask again.
final microphoneRefusedProvider =
    NotifierProvider<MicrophoneRefusedNotifier, bool>(
      MicrophoneRefusedNotifier.new,
    );

class MicrophoneRefusedNotifier extends Notifier<bool> {
  @override
  bool build() {
    if (defaultTargetPlatform != TargetPlatform.iOS) return false;
    final mic = ref.watch(micPermissionProvider);
    Future<void> check() async {
      if (!ref.mounted) return;
      final refused = await mic.isRefused();
      if (ref.mounted) state = refused;
    }

    final sub = ref.watch(appResumesProvider).listen((_) => check());
    ref.onDispose(sub.cancel);
    scheduleMicrotask(check);
    return false;
  }
}

bool callUp(CallEngine engine) =>
    engine.activeCalls.any((c) => c.state != CallState.ended);

/// A sheet the tabs should show now.
enum PhonePrompt {
  /// A call answered on the lock screen was lost: the microphone is off.
  microphone,

  /// The offer to turn on notifications.
  alerts,
}

/// Which sheet the tabs show on an iPhone, if any. Never one during a call: a
/// sheet that is due then waits here, as Swift hands each out only once.
final phonePromptsProvider = Provider<PhonePrompts>((ref) {
  // What waits belongs to this sign-in.
  ref.watch(authProvider.select((s) => s is SignedIn));
  return PhonePrompts(ref.watch(alertsProvider), ref.watch(callEngineProvider));
});

class PhonePrompts {
  PhonePrompts(this._alerts, this._engine);
  final VpAlerts? _alerts;
  final CallEngine _engine;
  var _microphoneDue = false;
  var _alertsDue = false;

  /// The app has opened, or [tab] has.
  Future<PhonePrompt?> next(AppTab tab) async {
    final alerts = _alerts;
    if (alerts == null || callUp(_engine)) return null;
    if (await alerts.takeMicrophoneRequest()) _microphoneDue = true;
    if (_microphoneDue) {
      if (callUp(_engine)) return null;
      _microphoneDue = false;
      return PhonePrompt.microphone;
    }
    final moment = switch (tab) {
      AppTab.recents => VpAlertMoment.recents,
      AppTab.messages => VpAlertMoment.messages,
      _ => null,
    };
    if (moment == null) return null;
    if (_alertsDue) {
      // Turned on or refused from Me meanwhile.
      _alertsDue = await alerts.status() == VpAlertStatus.notAsked;
    } else {
      final up = callUp(_engine);
      _alertsDue = await alerts.step(moment, callUp: up) == VpAlertStep.explain;
    }
    if (!_alertsDue || callUp(_engine)) return null;
    _alertsDue = false;
    return PhonePrompt.alerts;
  }
}
