import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../engine/sign_out_order.dart';
import '../net/api.dart';
import '../platform/device_keys.dart';
import 'auth.dart' show clockProvider;
import 'session_store.dart';

/// The platform's error codes are written this way (`refresh_invalid`).
/// "Not Found" is a web server's, not the platform's.
final _errorCode = RegExp(r'^[a-z][a-z0-9_]*$');

/// Whether [body] is an error of the platform's own (`{error, message}`), and
/// not the page or the JSON of something on the way: a proxy, a firewall, a
/// hotel's network.
bool isPlatformError(Object? body) {
  if (body is! Map) return false;
  final error = body['error'];
  return error is String &&
      body['message'] is String &&
      _errorCode.hasMatch(error);
}

/// A sign-out the platform hasn't heard of (spec 22, "Sign out with no
/// network"): the refresh token the phone held, signed with the device key
/// over `sign-out.<deviceId>.<refreshToken>.<timestamp>` before the key was
/// deleted.
///
/// It can't sign anyone in: a refresh needs a new signature by that key, over
/// a different message, and the key has gone. Never logged; [toString] shows
/// no token or signature.
@immutable
class PendingSignOut {
  const PendingSignOut({
    required this.deviceId,
    required this.refreshToken,
    required this.timestamp,
    required this.signature,
  });

  final String deviceId;
  final String refreshToken;

  /// When the user signed out: UTC ISO 8601, exactly as signed.
  final String timestamp;
  final String signature;

  /// The bytes the device key signs.
  static String message(String deviceId, String refreshToken, String ts) =>
      'sign-out.$deviceId.$refreshToken.$ts';

  Map<String, String> toJson() => {
    'deviceId': deviceId,
    'refreshToken': refreshToken,
    'timestamp': timestamp,
    'signature': signature,
  };

  static PendingSignOut? fromJson(Object? json) {
    if (json is! Map) return null;
    final d = json['deviceId'];
    final r = json['refreshToken'];
    final t = json['timestamp'];
    final s = json['signature'];
    if (d is! String || r is! String || t is! String || s is! String) {
      return null;
    }
    if (DateTime.tryParse(t) == null) return null;
    return PendingSignOut(
      deviceId: d,
      refreshToken: r,
      timestamp: t,
      signature: s,
    );
  }

  @override
  String toString() => 'PendingSignOut($deviceId)';
}

/// The sign-outs still to be sent, oldest first. Nearly always one: a second
/// only when a new sign-in went through while the platform wouldn't take the
/// first.
abstract interface class PendingSignOutStore {
  Future<List<PendingSignOut>> read();
  Future<void> write(List<PendingSignOut> all);
}

/// flutter_secure_storage, beside the session's items and never cleared with
/// them. One item, so it is written whole or not at all. iPhone: as the
/// session, this device only and readable from the first unlock.
class SecurePendingSignOutStore implements PendingSignOutStore {
  SecurePendingSignOutStore([FlutterSecureStorage? storage])
    : _s =
          storage ??
          const FlutterSecureStorage(
            iOptions: SecureSessionStore.iosOptions,
            aOptions: SecureSessionStore.androidOptions,
          );

  final FlutterSecureStorage _s;
  static const _key = 'vp.pendingSignOuts';

  @override
  Future<List<PendingSignOut>> read() async {
    final raw = await _s.read(key: _key);
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return [];
      return [for (final j in list) ?PendingSignOut.fromJson(j)];
    } on FormatException {
      return [];
    }
  }

  @override
  Future<void> write(List<PendingSignOut> all) => all.isEmpty
      ? _s.delete(key: _key)
      : _s.write(key: _key, value: jsonEncode(all));
}

/// For tests and the mock-server runs.
class MemoryPendingSignOutStore implements PendingSignOutStore {
  MemoryPendingSignOutStore([this.records = const []]);
  List<PendingSignOut> records;

  /// Every read and write fails, as a keychain that can't be opened.
  bool broken = false;

  /// No read ever answers.
  bool hangs = false;

  @override
  Future<List<PendingSignOut>> read() async {
    if (hangs) await Completer<void>().future;
    return broken ? throw StateError('storage') : [...records];
  }

  @override
  Future<void> write(List<PendingSignOut> all) async =>
      broken ? throw StateError('storage') : records = [...all];
}

final pendingSignOutStoreProvider = Provider<PendingSignOutStore>(
  (ref) => SecurePendingSignOutStore(),
);

final pendingSignOutsProvider = Provider<PendingSignOuts>((ref) {
  final p = PendingSignOuts(ref);
  ref.onDispose(p.dispose);
  return p;
});

/// Tells the platform about sign-outs, behind the user's back: nothing here
/// is waited for by a sign-out, and no answer changes who is signed in.
class PendingSignOuts {
  PendingSignOuts(this._ref);
  final Ref _ref;

  /// Every record that was kept at some time in this run: one already sent
  /// and dropped still says that its session was signed out.
  final _seen = <PendingSignOut>[];

  /// More than anyone can have: the platform allows 5 devices.
  static const _most = 5;

  /// While the app stays open. After these, the next start, return to the
  /// front or sign-in tries again.
  static const _retries = [
    Duration(seconds: 30),
    Duration(minutes: 2),
    Duration(minutes: 10),
  ];

  Future<void>? _running;
  Future<void> _lastEdit = Future.value();
  Timer? _retry;
  int _tries = 0;
  bool _disposed = false;

  PendingSignOutStore get _store => _ref.read(pendingSignOutStoreProvider);
  DateTime _now() => _ref.read(clockProvider)();

  void dispose() {
    _disposed = true;
    _retry?.cancel();
  }

  /// Signs and stores [session]'s sign-out, while the device key is still
  /// there. Null when it couldn't: the phone is cleared all the same, and the
  /// admin can sign the device out from the portal.
  Future<PendingSignOut?> keep(StoredSession session) async {
    try {
      final ts = _now().toUtc().toIso8601String();
      final p = PendingSignOut(
        deviceId: session.deviceId,
        refreshToken: session.refreshToken,
        timestamp: ts,
        signature: await _ref
            .read(deviceKeysProvider)
            .sign(
              PendingSignOut.message(
                session.deviceId,
                session.refreshToken,
                ts,
              ),
            ),
      );
      await _edit((all) {
        final kept = [
          for (final o in all)
            if (o.deviceId != p.deviceId) o,
          p,
        ];
        return kept.length > _most ? kept.sublist(kept.length - _most) : kept;
      });
      return p;
    } catch (_) {
      return null;
    }
  }

  /// After the phone was cleared: the usual sign-out with [accessToken] when
  /// there was one, else (or when it isn't taken) the kept record.
  Future<void> tell(String? accessToken, PendingSignOut? record) {
    final before = _running;
    _tries = 0;
    return _run(() async {
      if (before != null) await before;
      if (accessToken != null) {
        final (status, _) = await _post(
          '/devices/me/sign-out',
          accessToken: accessToken,
        );
        if (status == 204 && record != null) await _drop(record);
        // No network: no use trying the record in the same breath.
        if (status == null) return _tryLater();
      }
      await _sendKept();
    });
  }

  /// Sends what is kept, oldest first. Concurrent calls share one run.
  Future<void> send() => _running ?? _run(_sendKept);

  /// Whether the user signed out of [session] and the app ended before the
  /// phone was cleared. The token is compared too: a phone given its old
  /// device id back by a new sign-in is not signed out.
  Future<bool> begunFor(StoredSession session) async {
    await _edit((all) => all);
    return _seen.any(
      (o) =>
          o.deviceId == session.deviceId &&
          o.refreshToken == session.refreshToken,
    );
  }

  /// [deviceId] is signed in again: a sign-out for it would undo that.
  Future<void> forget(String deviceId) => _edit(
    (all) => [
      for (final o in all)
        if (o.deviceId != deviceId) o,
    ],
  );

  /// Every request goes through here, so none overtakes the un-REGISTER.
  Future<void> _run(Future<void> Function() body) {
    Future<void> inTurn() async {
      if (_disposed) return;
      await _ref.read(signOutOrderProvider).unregistered();
      // The app has ended: what was kept goes at the next start.
      if (!_disposed) await body();
    }

    late final Future<void> run;
    run = inTurn().catchError((Object _) {}).whenComplete(() {
      if (identical(_running, run)) _running = null;
    });
    return _running = run;
  }

  /// Sent whatever its age by this phone's clock, which may be wrong: the
  /// platform refuses one that is too old itself.
  Future<void> _sendKept() async {
    while (!_disposed) {
      final all = await _edit((all) => all);
      if (all.isEmpty) {
        _retry?.cancel();
        return;
      }
      final p = all.first;
      final (status, body) = await _post('/auth/sign-out', body: p.toJson());
      if (!_isFinal(status, body)) return _tryLater();
      await _drop(p);
    }
  }

  /// Whether the platform has settled a record: done (204), or refused for
  /// good, which only its own error body says (IOS-49). Everything else keeps
  /// it: no answer, a 5xx, another server's page, and the 4xx that aren't
  /// about the record: no such address (404), too slow (408), an app too old
  /// (426), too many (429).
  static bool _isFinal(int? status, Object? body) {
    if (status == 204) return true;
    if (status == null || status < 400 || status >= 500) return false;
    if (const {404, 408, 426, 429}.contains(status)) return false;
    return isPlatformError(body) && (body as Map)['error'] != 'rate_limited';
  }

  Future<void> _drop(PendingSignOut p) => _edit(
    (all) => [
      for (final o in all)
        if (o.signature != p.signature || o.timestamp != p.timestamp) o,
    ],
  );

  /// One change at a time, so a sign-out kept while another is being dropped
  /// isn't lost.
  Future<List<PendingSignOut>> _edit(
    List<PendingSignOut> Function(List<PendingSignOut>) change,
  ) {
    final edit = _lastEdit.then((_) async {
      final before = await _store.read();
      for (final o in before) {
        if (!_seen.any((s) => s.signature == o.signature)) _seen.add(o);
      }
      final after = change(before);
      if (after.length != before.length || !after.every(before.contains)) {
        await _store.write(after);
      }
      return after;
    });
    _lastEdit = edit.then((_) {}, onError: (_) {});
    return edit;
  }

  void _tryLater() {
    _retry?.cancel();
    if (_disposed || _tries >= _retries.length) return;
    _retry = Timer(_retries[_tries++], () => unawaited(send()));
  }

  /// The status and the body, or nulls with no answer. Not through the app's own client:
  /// that would put the bearer of whoever is signed in by now on it, and
  /// answer a 401 with a refresh of their session.
  Future<(int?, Object?)> _post(
    String path, {
    Object? body,
    String? accessToken,
  }) async {
    try {
      final dio = buildDio(
        _ref.read(apiConfigProvider),
        accessToken: () => accessToken,
      )..httpClientAdapter = _ref.read(dioProvider).httpClientAdapter;
      final r = await dio.post<Object?>(path, data: body);
      return (r.statusCode, r.data);
    } on DioException catch (e) {
      return (e.response?.statusCode, e.response?.data);
    } catch (_) {
      return (null, null);
    }
  }
}
