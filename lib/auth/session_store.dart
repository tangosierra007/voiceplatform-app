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

abstract interface class SessionStore {
  Future<StoredSession?> read();
  Future<void> write(StoredSession session);
  Future<void> clear();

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
      await _s.delete(key: _device, aOptions: android);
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

  @override
  Future<StoredSession?> read() async => session;

  @override
  Future<void> write(StoredSession s) async => session = s;

  @override
  Future<void> clear() async => session = null;

  @override
  Future<void> checkOpen() async {}
}

final sessionStoreProvider = Provider<SessionStore>(
  (ref) => SecureSessionStore(),
);
