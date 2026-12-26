// Two ways to be shut in or out: a session whose device key is gone, and the
// app's unlock on a phone that no longer has a screen lock.
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/fake_api.dart';
import '../support/fakes.dart';

void main() {
  group('the device key', () {
    late MemorySessionStore store;
    late FakeDeviceKeys keys;

    Dio dio() =>
        Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
          ..httpClientAdapter = FakeApi({
            'POST /auth/refresh': (_) => {
              'accessToken': 'a',
              'accessExpiresAt': '2099-01-01T00:00:00.000Z',
              'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
              'refreshToken': 'r2',
            },
          });

    Future<ProviderContainer> start() async {
      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      store = MemorySessionStore(
        const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
      );
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(
            MemoryPendingSignOutStore(),
          ),
          deviceKeysProvider.overrideWithValue(keys),
          dioProvider.overrideWithValue(dio()),
        ],
      );
      addTearDown(c.dispose);
      c.read(authProvider);
      await pumpEventQueue();
      return c;
    }

    setUp(() => keys = FakeDeviceKeys());

    /// As [start], in fake time and over the settings [sp] of the last run.
    ProviderContainer open(FakeAsync async, SharedPreferences sp) {
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(
            MemoryPendingSignOutStore(),
          ),
          deviceKeysProvider.overrideWithValue(keys),
          // They want the real disk, which fake time can't wait for.
          localDataWipersProvider.overrideWithValue([() async => sp.clear()]),
          dioProvider.overrideWithValue(dio()),
        ],
      );
      c.read(authProvider);
      // One refresh, with its own wait for the key.
      async.elapse(keyComesBack);
      return c;
    }

    final signInAgain = isA<NotSignedIn>().having(
      (s) => s.notice,
      'notice',
      'Please sign in again.',
    );

    Future<SharedPreferences> settings() async {
      SharedPreferences.setMockInitialValues({});
      store = MemorySessionStore(
        const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
      );
      return SharedPreferences.getInstance();
    }

    test('missing: kept for a minute with the key and the session, then asked '
        'to sign in again', () async {
      final sp = await settings();
      keys.signError = PlatformException(code: 'no_key');
      fakeAsync((async) {
        final c = open(async, sp);
        // However often the tabs ask meanwhile.
        for (var i = 0; i < 5; i++) {
          unawaited(c.read(authProvider.notifier).refresh());
          async.elapse(const Duration(seconds: 10));
        }
        expect(c.read(authProvider), isA<SignedIn>());
        expect(store.session, isNotNull);
        expect(keys.deletes, 0);

        async.elapse(const Duration(seconds: 13));
        expect(c.read(authProvider), signInAgain);
        expect(store.session, isNull);
        expect(sp.containsKey(keyMissingKey), isFalse);
        c.dispose();
        expect(async.pendingTimers, isEmpty);
      });
    });

    // Signing out stops the engine, and that ends every call.
    for (final (what, lose) in <(String, void Function())>[
      ('missing', () => keys.signError = PlatformException(code: 'no_key')),
      ('there but the stored session gone', () => store.session = null),
    ]) {
      test('$what, with a call up: signed out only after the call', () async {
        final sp = await settings();
        fakeAsync((async) {
          final c = open(async, sp);
          final engine = c.read(callEngineProvider) as FakeCallEngine;
          unawaited(engine.start());
          async.flushMicrotasks();
          final id = engine.simulateIncoming(remoteNumber: '0491570156');
          unawaited(engine.answer(id));
          async.flushMicrotasks();
          expect(engine.activeCalls, hasLength(1));

          lose();
          unawaited(c.read(authProvider.notifier).refresh());
          async.elapse(const Duration(minutes: 5));
          expect(c.read(authProvider), isA<SignedIn>());

          engine.remoteHangup(id);
          async.elapse(keyMissingFor + const Duration(seconds: 10));
          expect(c.read(authProvider), signInAgain);
          expect(store.session, isNull);
          c.dispose();
        });
      });
    }

    test('back within the minute: still signed in, and a later fault gets a '
        'minute of its own', () async {
      final sp = await settings();
      fakeAsync((async) {
        keys.signError = PlatformException(code: 'no_key');
        final c = open(async, sp);
        expect(sp.getString(keyMissingKey), 'd1');
        async.elapse(const Duration(seconds: 50));
        keys.signError = null;
        async.elapse(const Duration(seconds: 10));
        expect(c.read(accessTokenProvider), 'a', reason: 'asked by itself');
        expect(sp.containsKey(keyMissingKey), isFalse);

        keys.signError = PlatformException(code: 'no_key');
        unawaited(c.read(authProvider.notifier).refresh());
        async.elapse(const Duration(seconds: 50));
        expect(c.read(authProvider), isA<SignedIn>());
        expect(keys.deletes, 0);
        c.dispose();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test(
      'still missing at the next start: asked to sign in again then',
      () async {
        final sp = await settings();
        keys.signError = PlatformException(code: 'no_key');
        fakeAsync((async) {
          open(async, sp).dispose();
          expect(store.session, isNotNull);
          final c = open(async, sp);
          expect(c.read(authProvider), signInAgain);
          expect(store.session, isNull);
          c.dispose();
          expect(async.pendingTimers, isEmpty);
        });
      },
    );

    test('there at the next start: nothing is held against it', () async {
      final sp = await settings();
      fakeAsync((async) {
        keys.signError = PlatformException(code: 'no_key');
        open(async, sp).dispose();
        keys.signError = null;
        final c = open(async, sp);
        expect(c.read(accessTokenProvider), 'a');
        expect(sp.containsKey(keyMissingKey), isFalse);
        c.dispose();
      });
    });

    test('that only can\'t be read now (locked, a busy keystore): still signed '
        'in, and the next refresh works', () async {
      for (final e in <Object>[
        PlatformException(code: 'keychain', message: 'Keychain error -25308'),
        PlatformException(code: 'channel-error'),
        StateError('keystore'),
      ]) {
        keys = FakeDeviceKeys()..signError = e;
        final c = await start();
        expect(c.read(authProvider), isA<SignedIn>(), reason: '$e');
        expect(store.session, isNotNull, reason: '$e');
        keys.signError = null;
        expect(await c.read(authProvider.notifier).refresh(), isTrue);
      }
    });

    test('missing twice and there a moment later: still signed in, and '
        'nothing waited for it', () async {
      keys
        ..signError = PlatformException(code: 'no_key')
        ..signErrors = 2;
      final c = await start();
      expect(keys.signErrors, 0);
      expect(c.read(authProvider), isA<SignedIn>(), reason: 'open meanwhile');
      expect(c.read(accessTokenProvider), isNull);
      // The refresh under way, not another.
      expect(await c.read(authProvider.notifier).refresh(), isTrue);
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session!.refreshToken, 'r2');
      expect(keys.deletes, 0);
    });

    test('a sign-out during that wait is not held up, and says nothing about '
        'signing in again', () async {
      keys.signError = PlatformException(code: 'no_key');
      final c = await start();
      final refreshing = c.read(authProvider.notifier).refresh();
      await c
          .read(authProvider.notifier)
          .signOut()
          .timeout(const Duration(seconds: 1));
      expect(await refreshing, isFalse);
      expect(
        c.read(authProvider),
        isA<NotSignedIn>().having((s) => s.notice, 'notice', isNull),
      );
      expect(keys.deletes, 1);
    });

    test('missing once and there when asked again: still signed in', () async {
      // Android's Keystore says "no such key" when its service hiccups.
      keys
        ..signError = PlatformException(code: 'no_key')
        ..signErrors = 1;
      final c = await start();
      expect(c.read(authProvider), isA<SignedIn>());
      expect(c.read(accessTokenProvider), 'a');
    });
  });

  group('the unlock, on a phone with no screen lock any more', () {
    late SharedPreferences sp;
    late FakeBiometrics bio;

    Future<void> pump(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({
        BiometricUnlockNotifier.storageKey: true,
      });
      sp = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(sp),
            biometricsProvider.overrideWithValue(bio),
            authProvider.overrideWith(() => ScriptedAuth(const SignedIn('d1'))),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: AppLock(
              moves: ChangeNotifier(),
              location: () => '/recents',
              child: const Text('app'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('turns itself off, says so, and opens', (tester) async {
      bio = FakeBiometrics(available: false, pass: false);
      await pump(tester);
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text(unlockTurnedOff), findsOneWidget);
      expect(sp.getBool(BiometricUnlockNotifier.storageKey), isFalse);
      expect(bio.asked, 0);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text(unlockTurnedOff), findsNothing);
      expect(find.text('Unlock'), findsNothing);
    });

    testWidgets('stays locked while the phone has one, whoever is refused', (
      tester,
    ) async {
      bio = FakeBiometrics(pass: false);
      await pump(tester);
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text('Unlock'), findsOneWidget);
      expect(sp.getBool(BiometricUnlockNotifier.storageKey), isTrue);
    });

    testWidgets("stays locked when the phone can't say", (tester) async {
      bio = FakeBiometrics(pass: false)
        ..availableError = PlatformException(code: 'channel-error');
      await pump(tester);
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text('Unlock'), findsOneWidget);
      expect(sp.getBool(BiometricUnlockNotifier.storageKey), isTrue);
    });
  });
}
