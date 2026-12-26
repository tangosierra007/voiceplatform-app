// Two answers to a refresh that are easy to take for something else: one that
// refuses the phone's clock with the code of a dead session, and one that
// never arrives.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/shell/me_failed_banner.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/app_harness.dart';
import '../support/phone.dart';

/// A device key that takes its time: the phone's clock goes on meanwhile.
class _SlowKeys extends FakeDeviceKeys {
  _SlowKeys(this.onSign);
  final void Function() onSign;

  @override
  Future<String> sign(String message) {
    onSign();
    return super.sign(message);
  }
}

/// The phone's storage as Android's Keystore can leave it: some reads throw,
/// and nothing is deleted (`resetOnError: false`).
class _FaultyStore extends MemorySessionStore {
  _FaultyStore(super.session);
  int faults = 0;

  @override
  Future<StoredSession?> read() async {
    if (faults > 0) {
      faults--;
      throw PlatformException(code: 'Exception encountered', message: 'read');
    }
    return super.read();
  }
}

/// The platform's clock.
final _right = DateTime.utc(2026, 12, 23, 9);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime phone;
  late FakeApi api;
  late MemorySessionStore store;
  late SharedPreferences sp;
  late StreamController<void> resumes;

  /// As the platform refuses: two minutes out is too much.
  Object? refresh(SeenRequest r) {
    final at = DateTime.parse(
      (jsonDecode(r.body) as Map)['timestamp'] as String,
    );
    return at.difference(_right).abs() > const Duration(minutes: 2)
        ? (
            401,
            {
              'error': 'refresh_invalid',
              'message': "Check this phone's date and time",
            },
            {'date': HttpDate.format(_right)},
          )
        : {
            'accessToken': 'a',
            'accessExpiresAt': '2099-01-01T00:00:00.000Z',
            'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
            'refreshToken': 'r2',
          };
  }

  setUp(() async {
    phone = _right.add(const Duration(hours: 1));
    store = MemorySessionStore(
      const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
    );
    api = FakeApi({
      'POST /auth/refresh': refresh,
      'GET /me': (_) => fx.me(status: 'available'),
    });
    resumes = StreamController<void>.broadcast();
    addTearDown(resumes.close);
    SharedPreferences.setMockInitialValues({});
    sp = await SharedPreferences.getInstance();
  });

  ProviderContainer open({DeviceKeys? keys}) {
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(keys ?? FakeDeviceKeys()),
        clockProvider.overrideWithValue(() => phone),
        appResumesProvider.overrideWithValue(resumes.stream),
        // They want the real disk, which fake time can't wait for.
        localDataWipersProvider.overrideWithValue(const []),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    c.read(authProvider);
    return c;
  }

  Future<ProviderContainer> start({DeviceKeys? keys}) async {
    final c = open(keys: keys);
    addTearDown(c.dispose);
    await pumpEventQueue(times: 60);
    return c;
  }

  List<String> tokens() => [
    for (final r in api.requests)
      if (r.path == '/auth/refresh')
        (jsonDecode(r.body) as Map)['refreshToken'] as String,
  ];

  group('a clock that is wrong', () {
    void expectHeld(ProviderContainer c) {
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session!.refreshToken, 'r1');
      expect(c.read(wrongClockProvider), isTrue);
    }

    for (final off in const [Duration(hours: 1), Duration(minutes: -3)]) {
      test('by $off keeps the session, and the platform is not asked again '
          'until something changed', () async {
        phone = _right.add(off);
        final c = await start();
        expectHeld(c);
        for (var i = 0; i < 5; i++) {
          expect(await c.read(authProvider.notifier).refresh(), isFalse);
        }
        expect(tokens(), ['r1']);
      });
    }

    test('put right in the settings: asked when the app is opened', () async {
      final c = await start();
      resumes.add(null);
      await pumpEventQueue(times: 60);
      expectHeld(c);
      expect(tokens(), hasLength(2), reason: 'still wrong, and held again');

      phone = _right;
      resumes.add(null);
      await pumpEventQueue(times: 60);
      expect(c.read(wrongClockProvider), isFalse);
      expect(c.read(accessTokenProvider), 'a');
      expect(store.session!.refreshToken, 'r2');
      resumes.add(null);
      await pumpEventQueue(times: 60);
      expect(tokens(), hasLength(3));
    });

    test('put right with the app open: noticed by itself', () {
      fakeAsync((async) {
        final c = open();
        async.flushMicrotasks();
        async.elapse(Duration.zero);
        expectHeld(c);
        // Time that only passes is no reason to ask.
        for (var i = 0; i < 20; i++) {
          phone = phone.add(clockLook);
          async.elapse(clockLook);
        }
        expect(tokens(), hasLength(1));
        phone = _right;
        async.elapse(clockLook);
        expect(c.read(accessTokenProvider), 'a');
        expect(c.read(wrongClockProvider), isFalse);
        c.dispose();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('the same code with a clock that is right, or with no Date: the '
        'session is over, as before', () async {
      const dead = {'error': 'refresh_invalid', 'message': 'Sign in again'};
      for (final answer in <Object>[
        (401, dead, {'date': HttpDate.format(phone)}),
        (
          401,
          dead,
          {'date': HttpDate.format(phone.add(const Duration(seconds: 80)))},
        ),
        (401, dead, {'date': 'yesterday'}),
        (401, dead),
      ]) {
        store.session = const StoredSession(deviceId: 'd1', refreshToken: 'r1');
        api.routes['POST /auth/refresh'] = (_) => answer;
        final c = await start();
        await untilSignedOut(c);
        expect(c.read(authProvider), isA<NotSignedIn>(), reason: '$answer');
        expect(store.session, isNull);
        expect(c.read(wrongClockProvider), isFalse);
      }
    });

    test('a phone that was signed out is, whatever its clock', () async {
      api.routes['POST /auth/refresh'] = (_) => (
        401,
        {'error': 'device_revoked', 'message': 'x'},
        {'date': HttpDate.format(_right)},
      );
      final c = await start();
      expect(c.read(authProvider), isA<SignedOutRemotely>());
    });

    test('a phone signed out from the portal meanwhile is told so by the '
        'push', () async {
      final c = await start();
      expectHeld(c);
      api.routes['POST /auth/refresh'] = (_) => (
        401,
        {'error': 'device_revoked', 'message': 'x'},
        {'date': HttpDate.format(_right)},
      );
      await c.read(authProvider.notifier).onSignedOutPush();
      expect(c.read(authProvider), isA<SignedOutRemotely>());
    });

    test('a sign-out goes through, and leaves nothing behind', () async {
      final c = await start();
      await c.read(authProvider.notifier).signOut();
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(c.read(wrongClockProvider), isFalse);
      final asked = tokens().length;
      phone = _right;
      resumes.add(null);
      await pumpEventQueue(times: 60);
      expect(tokens(), hasLength(asked));
    });

    testWidgets('is said over the tabs', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(await appUnderTest());
      await tester.pumpAndSettle();
      final c = ProviderScope.containerOf(
        tester.element(find.byType(KeypadScreen)),
      );
      expect(find.byType(MeFailedBanner), findsNothing);
      c.read(wrongClockProvider.notifier).set(true);
      await tester.pumpAndSettle();
      expect(
        find.textContaining("Check this phone's date and time"),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel('Try again'));
      c.read(wrongClockProvider.notifier).set(false);
      await tester.pumpAndSettle();
      expect(find.byType(MeFailedBanner), findsNothing);
    });
  });

  group('a request that Android held back on its way (the app was frozen)', () {
    var late = 0;

    /// The clock is right; the first [late] signatures take five minutes.
    _SlowKeys keys() {
      phone = _right;
      return _SlowKeys(() {
        if (late-- > 0) phone = phone.add(const Duration(minutes: 5));
      });
    }

    /// Refused for its age by the platform's clock, which goes on too.
    Object? answer(SeenRequest r) {
      final at = DateTime.parse(
        (jsonDecode(r.body) as Map)['timestamp'] as String,
      );
      return phone.difference(at) > const Duration(minutes: 2)
          ? (
              401,
              {'error': 'refresh_invalid', 'message': 'x'},
              {'date': HttpDate.format(phone)},
            )
          : {
              'accessToken': 'a',
              'accessExpiresAt': '2099-01-01T00:00:00.000Z',
              'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
              'refreshToken': 'r2',
            };
    }

    test('is signed again with the time of now', () async {
      late = 1;
      api.routes['POST /auth/refresh'] = answer;
      final c = await start(keys: keys());
      expect(c.read(authProvider), isA<SignedIn>());
      expect(c.read(wrongClockProvider), isFalse);
      expect(c.read(accessTokenProvider), 'a');
      expect(tokens(), ['r1', 'r1']);
    });

    test(
      'and held back again: still signed in, and not asked for ever',
      () async {
        late = 2;
        api.routes['POST /auth/refresh'] = answer;
        final c = await start(keys: keys());
        expect(c.read(authProvider), isA<SignedIn>());
        expect(c.read(wrongClockProvider), isFalse);
        expect(store.session!.refreshToken, 'r1');
        expect(tokens(), ['r1', 'r1']);
        expect(await c.read(authProvider.notifier).refresh(), isTrue);
      },
    );
  });

  test('an answer read long after it came is no wrong clock: the session is '
      'over', () async {
    phone = _right;
    api.routes['POST /auth/refresh'] = (_) {
      final came = HttpDate.format(phone);
      phone = phone.add(const Duration(minutes: 5));
      return (
        401,
        {'error': 'refresh_invalid', 'message': 'x'},
        {'date': came},
      );
    };
    final c = await start();
    await untilSignedOut(c);
    expect(c.read(authProvider), isA<NotSignedIn>());
    expect(c.read(wrongClockProvider), isFalse);
  });

  group('the stored session gone under an app that is open', () {
    setUp(() => phone = _right);

    test('for good: read once more, then asked to sign in again', () {
      fakeAsync((async) {
        final c = open();
        async.elapse(Duration.zero);
        expect(c.read(accessTokenProvider), 'a');
        store.session = null;
        final answers = <bool>[];
        c.read(authProvider.notifier).refresh().then(answers.add);
        async.elapse(sessionComesBack - const Duration(milliseconds: 1));
        expect(c.read(authProvider), isA<SignedIn>());
        async.elapse(const Duration(seconds: 1));
        expect(answers, [false]);
        expect(
          c.read(authProvider),
          isA<NotSignedIn>().having(
            (s) => s.notice,
            'notice',
            'Please sign in again.',
          ),
        );
        expect(c.read(accessTokenProvider), isNull);
        expect(tokens(), ['r1'], reason: 'nothing was sent without a token');
        c.dispose();
        async.flushTimers();
      });
    });

    test('for a moment: nothing happened', () {
      fakeAsync((async) {
        final c = open();
        async.elapse(Duration.zero);
        final held = store.session;
        store.session = null;
        final answers = <bool>[];
        c.read(authProvider.notifier).refresh().then(answers.add);
        async.elapse(const Duration(seconds: 1));
        store.session = held;
        async.elapse(const Duration(seconds: 2));
        expect(answers, [true]);
        expect(c.read(authProvider), isA<SignedIn>());
        expect(tokens(), ['r1', 'r2']);
        c.dispose();
        async.flushTimers();
      });
    });

    test('and signed out by the user meanwhile: no notice', () {
      fakeAsync((async) {
        final c = open();
        async.elapse(Duration.zero);
        store.session = null;
        unawaited(c.read(authProvider.notifier).refresh());
        async.elapse(const Duration(seconds: 1));
        unawaited(c.read(authProvider.notifier).signOut());
        async.elapse(const Duration(seconds: 5));
        expect(
          c.read(authProvider),
          isA<NotSignedIn>().having((s) => s.notice, 'notice', isNull),
        );
        c.dispose();
        async.flushTimers();
      });
    });
  });

  group("the storage can't be read under an app that is open", () {
    late _FaultyStore faulty;

    setUp(() {
      phone = _right;
      store = faulty = _FaultyStore(
        const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
      );
    });

    test('once: still signed in, and the next refresh works', () async {
      final c = await start();
      expect(tokens(), ['r1']);
      final auth = c.read(authProvider.notifier);

      faulty.faults = 1;
      expect(await auth.refresh(), isFalse);
      await pumpEventQueue(times: 60);
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session!.refreshToken, 'r2', reason: 'nothing deleted');
      expect(tokens(), ['r1'], reason: 'nothing was sent without a token');

      expect(await auth.refresh(), isTrue);
      expect(tokens(), ['r1', 'r2']);
      expect(c.read(authProvider), isA<SignedIn>());
    });

    test('once, for two that ask together: one answer for both', () async {
      final c = await start();
      final auth = c.read(authProvider.notifier);
      faulty.faults = 1;
      expect(await Future.wait([auth.refresh(), auth.refresh()]), [
        false,
        false,
      ]);
      expect(await auth.refresh(), isTrue);
      expect(tokens(), ['r1', 'r2']);
    });

    test('while a request needs a new token: it fails, and works when asked '
        'again', () async {
      var expired = false;
      api.routes['GET /me'] = (_) {
        if (!expired) return fx.me(status: 'available');
        return (401, {'error': 'unauthorized', 'message': 'x'});
      };
      api.routes['POST /auth/refresh'] = (r) {
        expired = false;
        return refresh(r);
      };
      final c = await start();
      expired = true;
      faulty.faults = 1;
      await expectLater(
        c.read(appApiProvider).me.getMe(),
        throwsA(isA<DioException>()),
      );
      expect(c.read(authProvider), isA<SignedIn>());

      await c.read(appApiProvider).me.getMe();
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session, isNotNull);
    });

    test('empty first and then not readable: nobody is signed out', () {
      fakeAsync((async) {
        final c = open();
        async.elapse(Duration.zero);
        final held = store.session;
        store.session = null;
        final answers = <bool>[];
        c.read(authProvider.notifier).refresh().then(answers.add);
        async.elapse(const Duration(seconds: 1));
        store.session = held;
        faulty.faults = 1;
        async.elapse(sessionComesBack);
        expect(answers, [false]);
        expect(c.read(authProvider), isA<SignedIn>());
        c.read(authProvider.notifier).refresh().then(answers.add);
        async.elapse(const Duration(seconds: 1));
        expect(answers, [false, true]);
        c.dispose();
        async.flushTimers();
      });
    });
  });

  // NOT what anyone wants: the platform revokes a device that uses a refresh
  // token twice. Written down as it is until the platform has said whether
  // there is a time in which the same token may come again. Whoever changes
  // it changes this test.
  test('an answer that is lost: today the app sends the old token again by '
      'itself, seconds later', () {
    phone = _right;
    fakeAsync((async) {
      // The platform took it and changed the token; the answer never came.
      var taken = false;
      api.routes['POST /auth/refresh'] = (r) {
        if (!taken) {
          taken = true;
          throw DioException.receiveTimeout(
            timeout: const Duration(seconds: 20),
            requestOptions: RequestOptions(),
          );
        }
        return (
          401,
          {'error': 'device_revoked', 'message': "You've been signed out"},
        );
      };
      final c = open();
      // As the tabs do: Riverpod asks for Me again when it failed.
      c.listen(meProvider, (_, _) {}, onError: (_, _) {});
      async.elapse(const Duration(seconds: 5));
      expect(tokens(), ['r1', 'r1']);
      expect(c.read(authProvider), isA<SignedOutRemotely>());
      c.dispose();
      async.flushTimers();
    });
  });
}
