import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth.dart' show clockProvider;
import '../auth/session_store.dart';

/// Whether the phone may go on with the SIP password it keeps while the platform
/// gives no answer ([KeptUse]). In the secure store, so closing the app and
/// opening it again changes nothing.
class KeptUseBook {
  KeptUseBook(this._store, this._now);
  final SessionStore Function() _store;
  final DateTime Function() _now;

  /// One change at a time.
  Future<void> _last = Future<void>.value();

  /// No since the app started, also when the store can't be written.
  final _refused = <String>{};

  Future<T> _then<T>(Future<T> Function() work) {
    final done = _last.then((_) => work());
    _last = done.then((_) {}, onError: (_) {});
    return done;
  }

  DateTime _later(DateTime a, DateTime b) => a.isAfter(b) ? a : b;

  /// The platform renewed the session of [device]. A new sign-in has no password
  /// yet: what may still be kept is somebody else's.
  Future<void> answered(
    String device, {
    bool signedIn = false,
  }) => _then(() async {
    final now = _now();
    if (signedIn) _refused.remove(device);
    final old = signedIn ? null : await _store().readKept();
    await _store().writeKept(
      KeptUse(
        deviceId: device,
        good: !signedIn && (old == null || old.deviceId != device || old.good),
        answeredAt: now,
        seenAt: now,
      ),
    );
  }).catchError((Object _) {});

  /// The edge or the platform said no, or the password was replaced.
  Future<void> refused(String device) {
    _refused.add(device);
    return _then(() => _mark(device, false)).catchError((Object _) {});
  }

  /// The engine has a new password from the platform.
  Future<void> renewed(String device) {
    _refused.remove(device);
    return _then(() => _mark(device, true)).catchError((Object _) {});
  }

  Future<void> _mark(String device, bool good) async {
    final now = _now();
    final old = await _store().readKept();
    await _store().writeKept(
      old != null && old.deviceId == device
          ? old.copyWith(good: good)
          // Never answered here: past its time from the start.
          : KeptUse(
              deviceId: device,
              good: good,
              answeredAt: DateTime.fromMillisecondsSinceEpoch(0),
              seenAt: now,
            ),
    );
  }

  /// Not refused: a start with the platform there may register with it.
  Future<bool> isGood(String device) async {
    if (_refused.contains(device)) return false;
    try {
      final use = await _then(() => _store().readKept());
      return use == null || use.deviceId != device || use.good;
    } catch (_) {
      return true;
    }
  }

  /// Whether it may serve now, with no answer from the platform. Only with a store
  /// that can be written, or a refusal could not be kept.
  Future<bool> mayServe(String device) async {
    if (_refused.contains(device)) return false;
    try {
      return await _then(() async {
        final now = _now();
        final use = await _store().readKept();
        if (use == null || use.deviceId != device) return false;
        final may = use.mayServe(device, now);
        await _store().writeKept(use.copyWith(seenAt: _later(now, use.seenAt)));
        return may;
      });
    } catch (_) {
      return false;
    }
  }
}

final keptUseProvider = Provider<KeptUseBook>((ref) {
  return KeptUseBook(
    () => ref.read(sessionStoreProvider),
    () => ref.read(clockProvider)(),
  );
});
