// After a sign-out and a sign-in as someone else: the last person's call
// settings, office hours, signed-in devices, recordings and greetings are gone
// too, while the next person's load and after they failed.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/features/me/me_data.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/retry.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

void main() {
  test('nothing of the last person is left', () async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    final release = Completer<void>();
    Object? forFirst(SeenRequest r, Object? body) =>
        r.headers['Authorization'] == 'Bearer first'
        ? body
        : release.future.then(
            (_) => (503, const {'error': 'unavailable', 'message': 'Later'}),
          );
    final api = FakeApi({
      'GET /me': (r) => fx.me(status: 'available'),
      'GET /me/call-settings': (r) =>
          forFirst(r, fixtureCallSettings().toJson()),
      'GET /me/office-hours': (r) => forFirst(r, [fx.officeHours('schedule')]),
      'GET /me/devices': (r) => forFirst(r, fx.devices),
      'GET /recordings': (r) => forFirst(r, {'items': fx.recordings}),
      'GET /voicemail/greetings': (r) => forFirst(r, fx.greetings),
    });
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
        authProvider.overrideWith(() => _SignedIn()),
      ],
    );
    addTearDown(c.dispose);
    void token(String t) => c.read(accessTokenProvider.notifier).set(t);

    final lists =
        <
          (
            String,
            ProviderListenable<AsyncValue<Object?>>,
            ProviderListenable<Future<Object?>>,
          )
        >[
          ('settings', callSettingsProvider, callSettingsProvider.future),
          ('office hours', officeHoursProvider, officeHoursProvider.future),
          ('devices', devicesProvider, devicesProvider.future),
          ('recordings', recordingsProvider, recordingsProvider.future),
          ('greetings', greetingsProvider, greetingsProvider.future),
        ];
    token('first');
    for (final (name, value, future) in lists) {
      final sub = c.listen(value, (_, _) {});
      expect(await c.read(future), isNotNull, reason: name);
      sub.close();
      await pumpEventQueue();
      // Kept while signed in, with no screen on it.
      expect(c.read(value).value, isNotNull, reason: name);
    }

    await (c.read(authProvider.notifier) as _SignedIn).signOutLocally();
    await pumpEventQueue();
    (c.read(authProvider.notifier) as _SignedIn).again();
    token('second');
    for (final (_, value, _) in lists) {
      c.listen(value, (_, _) {});
    }
    void nothing(String when) {
      for (final (name, value, _) in lists) {
        expect(c.read(value).value, isNull, reason: '$name, $when');
      }
    }

    nothing('at once');
    await pumpEventQueue();
    nothing('while the answers are on the way');
    release.complete();
    await pumpEventQueue();
    nothing('after they failed');
    for (final (name, value, _) in lists) {
      expect(c.read(value).hasError, isTrue, reason: name);
    }
  });

  // Found by the independent review. These pages have nothing to pull down, and
  // say "Try again in a moment".
  test('one that was refused is asked for again when its page is opened '
      'again', () async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    var refuses = true;
    Object? answer(Object? body) =>
        refuses ? (403, const {'error': 'x', 'message': 'No'}) : body;
    final api = FakeApi({
      'GET /me': (_) => fx.me(status: 'available'),
      'GET /me/call-settings': (_) => answer(fixtureCallSettings().toJson()),
      'GET /me/office-hours': (_) => answer([fx.officeHours('schedule')]),
      'GET /me/devices': (_) => answer(fx.devices),
      'GET /recordings': (_) => answer({'items': fx.recordings}),
      'GET /voicemail/greetings': (_) => answer(fx.greetings),
    });
    final c = ProviderContainer(
      retry: retryRequest,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
        authProvider.overrideWith(() => _SignedIn()),
      ],
    );
    addTearDown(c.dispose);
    c.read(accessTokenProvider.notifier).set('first');
    final pages = <(String, ProviderListenable<AsyncValue<Object?>>)>[
      ('settings', callSettingsProvider),
      ('office hours', officeHoursProvider),
      ('devices', devicesProvider),
      ('recordings', recordingsProvider),
      ('greetings', greetingsProvider),
    ];
    for (final (name, value) in pages) {
      refuses = true;
      final sub = c.listen(value, (_, _) {});
      await pumpEventQueue();
      expect(c.read(value).hasError, isTrue, reason: name);
      sub.close();
      await pumpEventQueue();
      refuses = false;
      c.listen(value, (_, _) {});
      await pumpEventQueue();
      expect(c.read(value).value, isNotNull, reason: name);
    }
  });
}

/// Signed in from the start; the sign-out is the real one.
class _SignedIn extends AuthController {
  @override
  AuthState build() => const SignedIn('d1');
  void again() => state = const SignedIn('d2');
}
