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
    return ref.watch(meProvider).value?.status.status;
  }

  /// `PUT /me/status` (built by WS1 1.3a; the mock answers today).
  /// [dndUntil] ends Do not disturb at that time; null is until changed.
  Future<void> set(StatusInputStatus s, {DateTime? dndUntil}) async {
    final before = state;
    state = StatusStatus.fromJson(s.json!);
    try {
      final r = await ref
          .read(appApiProvider)
          .me
          .putMeStatus(
            body: StatusInput(status: s, dndUntil: dndUntil?.toUtc()),
          );
      state = r.status;
      // Set here, Me isn't fetched again: arm the end refresh for it (FU60).
      _end?.cancel();
      final end = dndEndRefreshIn(r, ref.read(clockProvider)());
      if (end != null) _end = Timer(end, () => ref.invalidate(meProvider));
    } catch (_) {
      state = before;
      rethrow;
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

/// The edge refused this phone's SIP credentials (401 or 403 on REGISTER):
/// the engine stopped sending them (task 3445). The status chip says "Not
/// connected", and a tap asks for new ones.
final registrationRefusedProvider =
    NotifierProvider<RegistrationRefusedNotifier, bool>(
      RegistrationRefusedNotifier.new,
    );

class RegistrationRefusedNotifier extends Notifier<bool> {
  @override
  bool build() {
    final sub = ref.watch(callEngineProvider).registration.listen((r) {
      // A retry under way keeps the chip until it is answered.
      if (r.state != RegistrationState.progress) {
        state = isRegistrationRefusal(r);
      }
    });
    ref.onDispose(sub.cancel);
    return false;
  }
}
