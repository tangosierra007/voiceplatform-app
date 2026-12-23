// The platform signs the phone out and the user taps Sign out in the same
// moment: one sign-out, and nothing of it is left to throw out whoever signs in
// next. Found by the random model (test/model).
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/fake_api.dart';
import '../support/fakes.dart';

class _NeverClears extends MemorySessionStore {
  _NeverClears()
    : super(const StoredSession(deviceId: 'd-first', refreshToken: 'r-first'));
  @override
  Future<void> clear() => Completer<void>().future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('signed out by the platform and by the user at once: the next person '
      'stays signed in', () async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    // Each sign-out has a store that takes its time.
    final clearing = <Completer<void>>[];
    final api = FakeApi({
      'POST /auth/refresh': (_) => (
        401,
        {'error': 'device_revoked', 'message': 'This phone was signed out'},
      ),
      'POST /auth/qr/complete': (_) => {
        'accessToken': 'second',
        'accessExpiresAt': '2026-12-23T01:00:00Z',
        'refreshToken': 'r-second',
        'refreshExpiresAt': '2027-01-23T01:00:00Z',
        'deviceId': 'd-second',
        'me': fx.me(status: 'available'),
      },
    });
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(
          MemorySessionStore(
            const StoredSession(deviceId: 'd-first', refreshToken: 'r-first'),
          ),
        ),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        localDataWipersProvider.overrideWithValue([
          () {
            clearing.add(Completer());
            return clearing.last.future;
          },
        ]),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    final auth = c.read(authProvider.notifier);
    await pumpEventQueue();
    expect(clearing, hasLength(1), reason: 'the platform has signed it out');
    unawaited(auth.signOut());
    await pumpEventQueue();
    clearing.first.complete();
    await pumpEventQueue();
    expect(c.read(authProvider), isA<SignedOutRemotely>());

    await auth.completeWithQr('second');
    for (final late in clearing.skip(1)) {
      late.complete();
    }
    await pumpEventQueue();
    expect(c.read(authProvider), isA<SignedIn>());
    expect(c.read(accessTokenProvider), 'second');
  });

  test('a sign-out whose stores never answer ends all the same, and the next '
      'person can sign out', () {
    fakeAsync((async) {
      late ProviderContainer c;
      SharedPreferences.setMockInitialValues({});
      SharedPreferences.getInstance().then((sp) {
        c = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(sp),
            sessionStoreProvider.overrideWithValue(_NeverClears()),
            pendingSignOutStoreProvider.overrideWithValue(
              MemoryPendingSignOutStore(),
            ),
            deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
            localDataWipersProvider.overrideWithValue([
              () => Completer<void>().future,
            ]),
            dioProvider.overrideWith(
              (ref) => buildSessionDio(ref)
                ..httpClientAdapter = FakeApi({
                  'POST /auth/refresh': (_) => (503, const <String, Object?>{}),
                  'POST /auth/qr/complete': (_) => {
                    'accessToken': 'second',
                    'accessExpiresAt': '2026-12-23T01:00:00Z',
                    'refreshToken': 'r-second',
                    'refreshExpiresAt': '2027-01-23T01:00:00Z',
                    'deviceId': 'd-second',
                    'me': fx.me(status: 'available'),
                  },
                }),
            ),
          ],
        );
      });
      async.flushMicrotasks();
      final auth = c.read(authProvider.notifier);
      async.elapse(const Duration(seconds: 1));
      expect(c.read(authProvider), isA<SignedIn>());
      // The notice is the first one's: the second says nothing.
      unawaited(auth.signOutLocally(notice: 'Sign in again.'));
      unawaited(auth.signOut());
      async.elapse(const Duration(seconds: 30));
      final out = c.read(authProvider);
      expect(out, isA<NotSignedIn>());
      expect((out as NotSignedIn).notice, 'Sign in again.');

      unawaited(auth.completeWithQr('second'));
      async.elapse(const Duration(seconds: 30));
      expect(c.read(authProvider), isA<SignedIn>());
      unawaited(auth.signOut());
      async.elapse(const Duration(seconds: 30));
      expect(c.read(authProvider), isA<NotSignedIn>());
      c.dispose();
      async.elapse(const Duration(minutes: 2));
    });
  });
}
