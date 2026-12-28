import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// What survives a restart: the device id and its refresh token. The access
/// token lives in memory only. Never logged; [toString] shows no token.
@immutable
class StoredSession {
  const StoredSession({required this.deviceId, required this.refreshToken});
  final String deviceId;
  final String refreshToken;

  @override
  String toString() => 'StoredSession($deviceId)';
}

/// What the app knows about the SIP password the native side keeps, for when the
/// platform gives no answer ([KeptUse.mayServe]). Never the password itself.
@immutable
class KeptUse {
  const KeptUse({
    required this.deviceId,
    required this.good,
    required this.answeredAt,
    required this.seenAt,
  });

  /// The sign-in it is about.
  final String deviceId;

  /// False once the edge or the platform has said no, and after a new sign-in:
  /// for good, until the platform gives a new password.
  final bool good;

  /// When the platform last renewed the session.
  final DateTime answeredAt;

  /// The latest time this phone's clock has shown. Earlier than this, the clock
  /// was put back and says nothing.
  final DateTime seenAt;

  /// How long after the platform's last answer the kept password may still be
  /// used without it. Decided, not measured.
  static const limit = Duration(hours: 24);

  bool mayServe(String device, DateTime now) =>
      good &&
      device == deviceId &&
      !now.isBefore(seenAt) &&
      !now.isBefore(answeredAt) &&
      now.difference(answeredAt) < limit;

  KeptUse copyWith({bool? good, DateTime? answeredAt, DateTime? seenAt}) =>
      KeptUse(
        deviceId: deviceId,
        good: good ?? this.good,
        answeredAt: answeredAt ?? this.answeredAt,
        seenAt: seenAt ?? this.seenAt,
      );

  String encode() => jsonEncode({
    'device': deviceId,
    'good': good,
    'answered': answeredAt.millisecondsSinceEpoch,
    'seen': seenAt.millisecondsSinceEpoch,
  });

  /// Null for anything that isn't a whole one.
  static KeptUse? decode(String? s) {
    if (s == null) return null;
    try {
      if (jsonDecode(s) case {
        'device': final String device,
        'good': final bool good,
        'answered': final int answered,
        'seen': final int seen,
      }) {
        return KeptUse(
          deviceId: device,
          good: good,
          answeredAt: DateTime.fromMillisecondsSinceEpoch(answered),
          seenAt: DateTime.fromMillisecondsSinceEpoch(seen),
        );
      }
    } catch (_) {}
    return null;
  }
}

abstract interface class SessionStore {
  Future<StoredSession?> read();
  Future<void> write(StoredSession session);

  /// The session, and what goes with it ([readKept]).
  Future<void> clear();

  Future<KeptUse?> readKept();
  Future<void> writeKept(KeptUse use);

  /// Throws while the storage can't really be used, so that finding nothing in
  /// it proves nothing.
  Future<void> checkOpen();
}

/// flutter_secure_storage: values encrypted with a key held in Android
/// Keystore. Never in a backup: the app turns backups off as a whole
/// (`allowBackup=false` and `data_extraction_rules.xml` excluding everything).
///
/// iPhone: keychain items for this device only, so no backup or new phone
/// carries them, and never synced to iCloud. Readable after the first unlock
/// since a restart, not only while unlocked: a call push can start the app on
/// a locked phone.
class SecureSessionStore implements SessionStore {
  SecureSessionStore([FlutterSecureStorage? storage])
    : _s =
          storage ??
          const FlutterSecureStorage(
            iOptions: iosOptions,
            aOptions: androidOptions,
          );

  static const iosOptions = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );

  /// The plugin's own choice is to delete everything when the Keystore fails,
  /// also for a moment: somebody signed in would be signed out, and not be told.
  static const androidOptions = AndroidOptions(resetOnError: false);

  final FlutterSecureStorage _s;
  static const _device = 'vp.deviceId';
  static const _refresh = 'vp.refreshToken';
  static const _open = 'vp.open';
  static const _kept = 'vp.keptUse';

  @override
  Future<StoredSession?> read() async {
    final d = await _s.read(key: _device);
    final r = await _s.read(key: _refresh);
    if (d == null || r == null) return null;
    return StoredSession(deviceId: d, refreshToken: r);
  }

  @override
  Future<void> write(StoredSession session) async {
    await _s.write(key: _device, value: session.deviceId);
    await _s.write(key: _refresh, value: session.refreshToken);
  }

  @override
  Future<KeptUse?> readKept() async =>
      KeptUse.decode(await _s.read(key: _kept));

  @override
  Future<void> writeKept(KeptUse use) =>
      _s.write(key: _kept, value: use.encode());

  @override
  Future<void> clear() async {
    try {
      await _clear();
    } catch (_) {
      if (defaultTargetPlatform != TargetPlatform.android) rethrow;
      // A Keystore key that is gone for good refuses this as well. All of it
      // may go now, and then the next sign-in can be kept.
      await _clear(const AndroidOptions(resetOnError: true));
    }
  }

  Future<void> _clear([AndroidOptions? android]) async {
    // One item that won't go is no reason to leave the other: without both
    // there is no session.
    try {
      await _s.delete(key: _refresh, aOptions: android);
    } finally {
      try {
        await _s.delete(key: _device, aOptions: android);
      } finally {
        await _s.delete(key: _kept, aOptions: android);
      }
    }
  }

  /// iOS refuses to write an item of this kind before the first unlock.
  @override
  Future<void> checkOpen() async {
    await _s.write(key: _open, value: '1');
    await _s.delete(key: _open);
  }
}

/// For tests and the mock-server runs.
class MemorySessionStore implements SessionStore {
  MemorySessionStore([this.session]);
  StoredSession? session;
  KeptUse? kept;

  @override
  Future<StoredSession?> read() async => session;

  @override
  Future<KeptUse?> readKept() async => kept;

  @override
  Future<void> writeKept(KeptUse use) async => kept = use;

  @override
  Future<void> write(StoredSession s) async => session = s;

  @override
  Future<void> clear() async {
    session = null;
    kept = null;
  }

  @override
  Future<void> checkOpen() async {}
}

final sessionStoreProvider = Provider<SessionStore>(
  (ref) => SecureSessionStore(),
);
