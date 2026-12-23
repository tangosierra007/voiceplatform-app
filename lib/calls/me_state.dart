import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth.dart';
import '../engine/engine_provider.dart';
import '../net/api.dart';
import 'numbers.dart';

/// The numbers this user may show, the default first (`GET /me/caller-ids`).
final callerIdsProvider = FutureProvider<List<CallerId>>((ref) async {
  if (ref.watch(accessTokenProvider) == null) return const [];
  return ref.watch(appApiProvider).calls.getMeCallerIds();
});

/// The caller ID picked on the keypad; null is the extension default.
final selectedCallerIdProvider =
    NotifierProvider<SelectedCallerIdNotifier, CallerId?>(
      SelectedCallerIdNotifier.new,
    );

class SelectedCallerIdNotifier extends Notifier<CallerId?> {
  @override
  CallerId? build() {
    final ids = ref.watch(callerIdsProvider).value ?? const [];
    return ids.where((c) => c.isDefault).firstOrNull ?? ids.firstOrNull;
  }

  void pick(CallerId id) => state = id;
}

/// "Calls show 03 5550 1200", or "Calls show Withheld".
String callsShow(CallerId? id) {
  if (id == null) return 'Calls show your number';
  if (id.value == 'withheld') return 'Calls show Withheld';
  return 'Calls show ${formatAuNumber(id.value)}';
}

/// [callsShow] without "Calls show", for a chip too narrow for the whole
/// line (200 % text): "03 5550 1200", "Withheld", "Your number".
String callsShowShort(CallerId? id) {
  if (id == null) return 'Your number';
  if (id.value == 'withheld') return 'Withheld';
  return formatAuNumber(id.value);
}

/// My status for the keypad chip: Available, Do not disturb, Away.
final myStatusProvider = NotifierProvider<MyStatusNotifier, StatusStatus?>(
  MyStatusNotifier.new,
);

class MyStatusNotifier extends Notifier<StatusStatus?> {
  Timer? _end;

  @override
  StatusStatus? build() {
    ref.onDispose(() => _end?.cancel());
    // Each answer, and only answers: `/me` is asked again after calls and
    // wakes, and while it loads or if it fails it still holds the status from
    // before a change made here.
    ref.listen(meProvider, (_, me) {
      if (me.isLoading || _setting) return;
      final old = _asked;
      _asked = false;
      if (old || me.hasError) return;
      _end?.cancel();
      state = me.value?.status.status;
    });
    // The next person never sees this one's, whatever was on its way.
    ref.listen(authProvider, (_, s) {
      if (s is SignedIn) return;
      _end?.cancel();
      _setting = _asked = false;
      state = null;
    });
    return ref.read(meProvider).value?.status.status;
  }

  /// A change is on its way to the platform.
  bool _setting = false;

  /// `/me` was asked before a change made here got through, so its answer
  /// may be from before it.
  bool _asked = false;

  /// `PUT /me/status` (built by WS1 1.3a; the mock answers today).
  /// [dndUntil] ends Do not disturb at that time; null is until changed.
  Future<void> set(StatusInputStatus s, {DateTime? dndUntil}) async {
    final before = state;
    final under = ref.read(signInCountProvider).value;
    bool gone() => !ref.mounted || under != ref.read(signInCountProvider).value;
    _setting = true;
    state = StatusStatus.fromJson(s.json!);
    try {
      final r = await ref
          .read(appApiProvider)
          .me
          .putMeStatus(
            body: StatusInput(status: s, dndUntil: dndUntil?.toUtc()),
          );
      if (gone()) return;
      state = r.status;
      _asked = ref.read(meProvider).isLoading;
      // Set here, Me isn't fetched again: arm the end refresh for it (FU60).
      _end?.cancel();
      final end = dndEndRefreshIn(r, ref.read(clockProvider)());
      if (end != null) _end = Timer(end, () => ref.invalidate(meProvider));
    } catch (_) {
      if (!gone()) state = before;
      rethrow;
    } finally {
      if (!gone()) _setting = false;
    }
  }
}

/// No internet: the engine's registration failed for the network (AppOffline).
final offlineProvider = NotifierProvider<OfflineNotifier, bool>(
  OfflineNotifier.new,
);

class OfflineNotifier extends Notifier<bool> {
  @override
  bool build() {
    final sub = ref
        .watch(callEngineProvider)
        .registration
        .listen(
          (r) => state =
              r.state == RegistrationState.failed &&
              r.failure == RegistrationFailure.network,
        );
    ref.onDispose(sub.cancel);
    return false;
  }

  /// Tests and the debug menu.
  void set(bool offline) => state = offline;
}

/// Signed in, and this phone isn't registered: the account was refused, the
/// registration failed or was cleared (the engine stopped), it is still
/// connecting after a while, or there are no SIP credentials to register with.
/// Calls don't ring here, so the app must not say "Available" (FU464). A lost
/// network is [offlineProvider]'s. Before the engine has said anything, it
/// claims nothing.
final notConnectedProvider = NotifierProvider<NotConnectedNotifier, bool>(
  NotConnectedNotifier.new,
);

class NotConnectedNotifier extends Notifier<bool> {
  /// A try that fails while the app connects again is normal, and the next one
  /// usually gets through: only a phone still failing after this is shown.
  static const grace = Duration(seconds: 5);

  /// How long a start or a new registration may take before it is shown.
  static const connectingGrace = Duration(seconds: 10);

  /// Since a failure, and since the engine began to connect.
  Timer? _failed;
  Timer? _slow;

  /// The last word on the registration was a failure or that it was cleared, or
  /// there was nothing to register with, and none has worked since.
  bool _failing = false;

  /// It began to connect, and nothing has worked since.
  bool _connecting = false;

  /// The engine is registered, perhaps with the account it kept for pushes.
  bool _registered = false;

  @override
  bool build() {
    _failing = _connecting = _registered = false;
    final events = ref
        .watch(callEngineProvider)
        .registration
        .listen(_onRegistration);
    final resumes = ref.watch(appResumesProvider).listen((_) => _onResume());
    ref.listen(credentialsMissingProvider, (_, missing) {
      // Credentials alone don't make it ring: a registration ends it.
      if (missing && !_registered) _fail();
    });
    ref.listen(authProvider, (_, s) {
      if (s is! SignedIn) _clear();
    });
    ref.onDispose(events.cancel);
    ref.onDispose(resumes.cancel);
    ref.onDispose(_stop);
    if (ref.read(credentialsMissingProvider)) _fail();
    return false;
  }

  void _onRegistration(RegistrationEvent e) {
    if (e.state != RegistrationState.progress) {
      _registered = e.state == RegistrationState.ok;
    }
    if (ref.read(authProvider) is! SignedIn) return _clear();
    switch (e.state) {
      case RegistrationState.ok:
        _clear();
      case RegistrationState.failed
          when e.failure == RegistrationFailure.network:
        _clear();
      case RegistrationState.failed || RegistrationState.cleared:
        _fail();
      // Trying again changes nothing that shows until it has worked.
      case RegistrationState.progress || RegistrationState.none:
        if (_connecting) return;
        _connecting = true;
        _waitSlow();
    }
  }

  void _fail() {
    if (_failing) return;
    _failing = true;
    _waitFailed();
  }

  void _clear() {
    _failing = _connecting = false;
    _stop();
    if (state) state = false;
  }

  void _stop() {
    _failed?.cancel();
    _slow?.cancel();
  }

  /// Both waits count from the return to the front too: a phone may stop the app
  /// in the background, and it connects again only then.
  void _onResume() {
    if (_failing) _waitFailed();
    if (_connecting) _waitSlow();
  }

  void _waitFailed() {
    _failed?.cancel();
    _failed = Timer(grace, _show);
  }

  void _waitSlow() {
    _slow?.cancel();
    _slow = Timer(connectingGrace, _show);
  }

  void _show() {
    if (!appIsAway()) state = true;
  }
}
