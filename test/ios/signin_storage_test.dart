// iPhone: the keychain options, a start before the first unlock, the unlock
// switch's name, and what sign-out and the crash reporter leave.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/first_run.dart';
import 'package:voiceplatform_app/auth/local_wipe.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/diagnostics/refusal_diagnostic.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/fakes.dart';

class _LockedStore extends MemorySessionStore {
  _LockedStore()
    : super(const StoredSession(deviceId: 'd1', refreshToken: 'r'));
  bool locked = true;

  @override
  Future<StoredSession?> read() async => locked
      ? throw PlatformException(code: 'Unexpected security result code')
      : session;

  @override
  Future<void> checkOpen() async {
    if (locked) throw PlatformException(code: 'Unexpected security result code');
  }
}

/// iOS answers "no such item" for a phone's first moments, then refuses the
/// write that proves the keychain is open.
class _NotOpenStore extends MemorySessionStore {
  @override
  Future<void> checkOpen() async =>
      throw PlatformException(code: 'Unexpected security result code');
}

/// Settings that can be read and not written.
class _NoWrites implements SharedPreferences {
  _NoWrites(this._p);
  final SharedPreferences _p;

  @override
  bool containsKey(String key) => _p.containsKey(key);
  @override
  Set<String> getKeys() => _p.getKeys();
  @override
  Future<void> reload() => _p.reload();
  @override
  Future<bool> setBool(String key, bool value) => throw StateError('disk');
  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test(
    'the session: this device only, after first unlock, never synced',
    () async {
      const channel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final options = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (c) async {
        options.add((c.arguments as Map)['options'] as Map);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final s = SecureSessionStore();
      await s.write(const StoredSession(deviceId: 'd1', refreshToken: 'r1'));
      await s.read();
      await s.checkOpen();
      await s.clear();
      expect(options, isNotEmpty);
      for (final o in options) {
        expect(o['accessibility'], 'first_unlock_this_device');
        expect(o['synchronizable'], 'false');
      }
    },
  );

  group('started before the first unlock', () {
    late _LockedStore store;
    late StreamController<void> resumes;
    late ProviderContainer c;

    setUp(() async {
      // Before the first unlock the settings can't be read either.
      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      store = _LockedStore();
      resumes = StreamController<void>.broadcast();
      c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(
            MemoryPendingSignOutStore(),
          ),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          appResumesProvider.overrideWithValue(resumes.stream),
        ],
      );
      addTearDown(resumes.close);
      addTearDown(c.dispose);
      c.read(authProvider);
      await pumpEventQueue();
    });

    test('waits, then signs in when the app comes to the front', () async {
      expect(c.read(authProvider), isA<AuthStarting>());
      expect(store.session, isNotNull, reason: 'not taken for a new install');
      store.locked = false;
      // Unlocked: the settings on disk can be read now.
      SharedPreferences.setMockInitialValues({installedKey: true});
      resumes.add(null);
      await pumpEventQueue();
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session, isNotNull);
    });

    test('settings that still look empty then never sign anyone out: iOS can '
        'go on showing none until the app is started again', () async {
      store.locked = false;
      resumes.add(null);
      await pumpEventQueue();
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session, isNotNull);
      expect(c.read(sharedPreferencesProvider).getKeys(), isEmpty);
    });

    test('still unreadable then: not signed out, and it goes on '
        'looking', () async {
      for (var i = 0; i < 3; i++) {
        resumes.add(null);
        await pumpEventQueue();
        expect(c.read(authProvider), isA<AuthStarting>());
        expect(store.session, isNotNull);
      }
      store.locked = false;
      resumes.add(null);
      await pumpEventQueue();
      expect(c.read(authProvider), isA<SignedIn>());
    });
  });

  group('the keychain outlives the app', () {
    Future<(ProviderContainer, MemorySessionStore, FakeDeviceKeys)> start(
      Map<String, Object> prefs,
    ) async {
      SharedPreferences.setMockInitialValues(prefs);
      final sp = await SharedPreferences.getInstance();
      final store = MemorySessionStore(
        const StoredSession(deviceId: 'd1', refreshToken: 'r'),
      );
      final keys = FakeDeviceKeys();
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(
            MemoryPendingSignOutStore(),
          ),
          deviceKeysProvider.overrideWithValue(keys),
          appResumesProvider.overrideWithValue(const Stream.empty()),
        ],
      );
      addTearDown(c.dispose);
      c.read(authProvider);
      await pumpEventQueue();
      return (c, store, keys);
    }

    test('a new install: the old session and key go, once', () async {
      final (c, store, keys) = await start({});
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(store.session, isNull);
      expect(keys.deletes, 1);
      final sp = c.read(sharedPreferencesProvider);
      expect(sp.getBool(installedKey), isTrue);
      expect(
        await wipeIfNewInstall(prefs: sp, store: store, keys: keys),
        isFalse,
      );
    });

    test('an ordinary start, or an update from a build with no marker, '
        'stays signed in', () async {
      for (final prefs in <Map<String, Object>>[
        {installedKey: true},
        {micAskedAtSignInKey: true},
      ]) {
        final (c, store, keys) = await start(prefs);
        expect(c.read(authProvider), isA<SignedIn>(), reason: '$prefs');
        expect(store.session, isNotNull);
        expect(keys.deletes, 0);
        expect(c.read(sharedPreferencesProvider).getBool(installedKey), isTrue);
      }
    });

    test('a session is never taken over a marker that would not '
        'write', () async {
      // An update from a build with no marker, on a phone with a full disk.
      SharedPreferences.setMockInitialValues({micAskedAtSignInKey: true});
      final sp = await SharedPreferences.getInstance();
      final store = MemorySessionStore(
        const StoredSession(deviceId: 'd1', refreshToken: 'r'),
      );
      expect(
        await wipeIfNewInstall(
          prefs: _NoWrites(sp),
          store: store,
          keys: FakeDeviceKeys(),
        ),
        isFalse,
      );
      expect(store.session, isNotNull);
    });

    test('signing out keeps the marker, so the next sign-in lasts', () async {
      final (c, _, _) = await start({installedKey: true});
      await c.read(authProvider.notifier).signOutLocally();
      expect(c.read(sharedPreferencesProvider).getKeys(), {installedKey});
    });

    test('Android: nothing wiped, no marker', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final (c, store, keys) = await start({});
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session, isNotNull);
      expect(keys.deletes, 0);
      expect(c.read(sharedPreferencesProvider).getKeys(), isEmpty);
    });
  });

  group('settings from another iPhone (a restore brings no keychain)', () {
    const restored = <String, Object>{
      installedKey: true,
      micAskedAtSignInKey: true,
      BiometricUnlockNotifier.storageKey: true,
      ThemePreferenceNotifier.storageKey: 'dark',
      'vp.contactsAsked': true,
      RefusalDiagnosticStore.key: '[]',
    };

    Future<ProviderContainer> start(
      SessionStore store, {
      Map<String, Object> prefs = restored,
    }) async {
      SharedPreferences.setMockInitialValues(prefs);
      final sp = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(
            MemoryPendingSignOutStore(),
          ),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          appResumesProvider.overrideWithValue(const Stream.empty()),
        ],
      );
      addTearDown(c.dispose);
      // Read before the start, as the app's first frame does.
      expect(
        c.read(themePreferenceProvider),
        prefs.containsKey(ThemePreferenceNotifier.storageKey)
            ? ThemePreference.dark
            : ThemePreference.system,
      );
      c.read(biometricUnlockProvider);
      c.read(authProvider);
      await pumpEventQueue();
      return c;
    }

    test('go before sign-in, all but the marker and a refusal kept for '
        'support', () async {
      final c = await start(MemorySessionStore());
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(c.read(sharedPreferencesProvider).getKeys(), {
        installedKey,
        RefusalDiagnosticStore.key,
      });
      expect(c.read(themePreferenceProvider), ThemePreference.system);
      expect(c.read(biometricUnlockProvider), isFalse);
    });

    test('stay while the keychain only seems empty', () async {
      final c = await start(_NotOpenStore());
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(
        c.read(sharedPreferencesProvider).getKeys(),
        restored.keys.toSet(),
      );
    });

    test('stay with a session, whatever was set', () async {
      final c = await start(
        MemorySessionStore(
          const StoredSession(deviceId: 'd1', refreshToken: 'r'),
        ),
      );
      expect(c.read(authProvider), isA<SignedIn>());
      expect(
        c.read(sharedPreferencesProvider).getKeys(),
        restored.keys.toSet(),
      );
    });

    test('Android: left alone, no phone gets there', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final c = await start(MemorySessionStore());
      expect(
        c.read(sharedPreferencesProvider).getKeys(),
        restored.keys.toSet(),
      );
    });
  });

  test('the debug API address: the simulator is the Mac itself', () {
    expect(ApiConfig.defaultBaseUrl, 'http://127.0.0.1:3000/app/v1');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(ApiConfig.defaultBaseUrl, 'http://10.0.2.2:3000/app/v1');
  });

  // The iPhone build has no photo picker (no_image_picker_ios): it would
  // come in only through the QR scanner's gallery button.
  test('no screen offers the photo picker', () {
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final s = f.readAsStringSync();
      expect(s, isNot(contains('image_picker')), reason: f.path);
      if (s.contains('ReaderWidget(')) {
        expect(s, contains('showGallery: false'), reason: f.path);
      }
    }
  });

  test('the unlock switch has the name of what the phone has', () async {
    Future<String> label({required bool touch}) {
      final c = ProviderContainer(
        overrides: [
          biometricsProvider.overrideWithValue(
            FakeBiometrics()..touchId = touch,
          ),
        ],
      );
      addTearDown(c.dispose);
      return c.read(unlockLabelProvider.future);
    }

    expect(await label(touch: false), 'Unlock with Face ID');
    expect(await label(touch: true), 'Unlock with Touch ID');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(await label(touch: true), 'Unlock with fingerprint or face');
  });

  test('sign-out empties the crash reporter\'s folder, keeping the folders '
      'the SDK made at start', () async {
    final dir = Directory.systemTemp.createTempSync('cache');
    addTearDown(() => dir.deleteSync(recursive: true));
    final envelopes = Directory('${dir.path}/io.sentry/hash/envelopes')
      ..createSync(recursive: true);
    File('${envelopes.path}/1.json').writeAsStringSync('x');
    File('${dir.path}/io.sentry/hash/app.state').writeAsStringSync('x');
    File('${dir.path}/other').writeAsStringSync('kept');
    await clearDiagnosticsOnDevice(cacheDir: dir);
    expect(envelopes.existsSync(), isTrue);
    expect(
      Directory('${dir.path}/io.sentry')
          .listSync(recursive: true)
          .whereType<File>(),
      isEmpty,
    );
    expect(File('${dir.path}/other').existsSync(), isTrue);
  });
}
