// Faults that the random model of signing in found (test/model), each as short
// as it gets.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/flutter_zxing.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/net/api.dart' hide Platform;
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/screens/signin/basic_screen.dart';
import 'package:voiceplatform_app/screens/signin/code_screen.dart';
import 'package:voiceplatform_app/screens/signin/starting_screen.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

class _Store extends MemorySessionStore {
  _Store([super.session]);
  bool refuses = false;

  void _may() {
    if (refuses) throw PlatformException(code: 'storage');
  }

  @override
  Future<StoredSession?> read() async {
    _may();
    return session;
  }

  @override
  Future<void> write(StoredSession s) async {
    _may();
    session = s;
  }
}

Map<String, Object?> _session(String who) => {
  'accessToken': 'access-$who',
  'accessExpiresAt': '2026-12-23T01:00:00Z',
  'refreshToken': 'r-$who',
  'refreshExpiresAt': '2027-01-23T01:00:00Z',
  'deviceId': 'd-$who',
  'me': fx.me(status: 'available'),
};

Map<String, Object?> _accepted(String id) => {
  'requestId': id,
  'expiresInSeconds': 600,
  'resendAfterSeconds': 0,
};

/// The controller by itself, with [routes] for a platform.
Future<ProviderContainer> _container(FakeApi api, _Store store) async {
  SharedPreferences.setMockInitialValues({});
  final sp = await SharedPreferences.getInstance();
  final c = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      sessionStoreProvider.overrideWithValue(store),
      pendingSignOutStoreProvider.overrideWithValue(
        MemoryPendingSignOutStore(),
      ),
      deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
      appResumesProvider.overrideWithValue(const Stream.empty()),
      dioProvider.overrideWith(
        (ref) => buildSessionDio(ref)..httpClientAdapter = api,
      ),
    ],
  );
  addTearDown(c.dispose);
  c.read(authProvider);
  await pumpEventQueue();
  return c;
}

Iterable<String> _bearersOf(FakeApi api, String request) => [
  for (final r in api.requests)
    if ('$r' == request) '${r.headers['Authorization']}',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadAppFonts);

  testWidgets('the phone cannot read its storage at a start: it says so, and '
      'Try again works', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({'vp.installed': true});
    final sp = await SharedPreferences.getInstance();
    final store = _Store(const StoredSession(deviceId: 'd1', refreshToken: 'r'))
      ..refuses = true;
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(
            MemoryPendingSignOutStore(),
          ),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          appResumesProvider.overrideWithValue(const Stream.empty()),
          dioProvider.overrideWith(
            (ref) => buildSessionDio(ref)..httpClientAdapter = FakeApi({}),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const StartingScreen(),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(t.takeException(), isNull);
    expect(find.textContaining('signed out'), findsOneWidget);
    expect(
      find.textContaining('iPhone'),
      defaultTargetPlatform == TargetPlatform.iOS ? findsWidgets : findsNothing,
    );
    store.refuses = false;
    await t.tap(find.text('Try again'));
    await t.pump();
    final c = ProviderScope.containerOf(t.element(find.byType(StartingScreen)));
    expect(c.read(authProvider), isA<SignedIn>());
    await t.pump(const Duration(seconds: 1));
  }, variant: _both);

  test(
    'a session the phone cannot keep is ended on the platform too',
    () async {
      final api = FakeApi({
        'POST /auth/qr/complete': (_) => _session('ava'),
        'POST /devices/me/sign-out': (_) => null,
      });
      final store = _Store();
      final c = await _container(api, store);
      store.refuses = true;
      await expectLater(
        c.read(authProvider.notifier).completeWithQr('qr'),
        throwsA(isA<SignInFailure>()),
      );
      await pumpEventQueue();
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(_bearersOf(api, 'POST /devices/me/sign-out'), [
        'Bearer access-ava',
      ]);
    },
  );

  for (final late in ['granted', 'refused for the licence']) {
    test(
      'a first sign-in $late after a second one is in changes nothing',
      () async {
        final first = Completer<Object?>();
        final api = FakeApi({
          'POST /auth/qr/complete': (r) =>
              r.body.contains('first') ? first.future : _session('ben'),
          'POST /devices/me/sign-out': (_) => null,
        });
        final store = _Store();
        final c = await _container(api, store);
        final auth = c.read(authProvider.notifier);
        final ava = auth
            .completeWithQr('first')
            .then((_) => 'in', onError: (_) => '');
        await pumpEventQueue();
        await auth.completeWithQr('second');
        first.complete(
          late == 'granted'
              ? _session('ava')
              : (
                  403,
                  {
                    'error': 'licence_basic',
                    'message': 'This app needs an Advanced licence',
                  },
                ),
        );
        expect(await ava, isEmpty);
        await pumpEventQueue();
        expect((c.read(authProvider) as SignedIn).deviceId, 'd-ben');
        expect(c.read(accessTokenProvider), 'access-ben');
        expect(store.session!.deviceId, 'd-ben');
        expect(_bearersOf(api, 'POST /devices/me/sign-out'), [
          if (late == 'granted') 'Bearer access-ava',
        ]);
      },
    );
  }

  /// The app on the page that asks for the code, with [api] for a platform.
  Future<StreamController<Uri>> atCode(WidgetTester t, FakeApi api) async {
    final links = StreamController<Uri>.broadcast();
    addTearDown(links.close);
    usePhone(t);
    await t.pumpWidget(
      await appUnderTest(
        realAuth: true,
        api: api
          ..routes['POST /auth/email-requests'] ??= (_) =>
              (202, _accepted('req')),
        links: links.stream,
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'ava@democo.example');
    await t.pump();
    await t.tap(find.text('Email me a sign-in link'));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(CodeScreen), findsOneWidget);
    return links;
  }

  for (final signedIn in [true, false]) {
    testWidgets(
      'a link that is no use, before the storage could be read: the '
      'start page stays, then ${signedIn ? 'signed in' : 'the link is said'}',
      (t) async {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final store = _Store(
          signedIn
              ? const StoredSession(deviceId: 'd1', refreshToken: 'r')
              : null,
        )..refuses = true;
        SharedPreferences.setMockInitialValues({'vp.installed': true});
        final c = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(
              await SharedPreferences.getInstance(),
            ),
            sessionStoreProvider.overrideWithValue(store),
            pendingSignOutStoreProvider.overrideWithValue(
              MemoryPendingSignOutStore(),
            ),
            deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
            appResumesProvider.overrideWithValue(const Stream.empty()),
            dioProvider.overrideWith(
              (ref) => buildSessionDio(ref)..httpClientAdapter = FakeApi({}),
            ),
          ],
        );
        addTearDown(c.dispose);
        final auth = c.read(authProvider.notifier);
        Future<void> link() => expectLater(
          auth.completeWithLink('old', 'token'),
          throwsA(isA<SignInFailure>()),
        );
        await t.pump();
        await link();
        expect(c.read(authProvider), isA<AuthStarting>());
        for (var i = 0; i < 6; i++) {
          await t.pump(const Duration(seconds: 1));
        }
        await link();
        expect(
          c.read(authProvider),
          isA<AuthStarting>().having((s) => s.unreadable, 'unreadable', true),
        );
        store.refuses = false;
        unawaited(auth.restoreAgain());
        await t.pump(const Duration(seconds: 1));
        expect(
          c.read(authProvider),
          signedIn
              ? isA<SignedIn>()
              : isA<NotSignedIn>().having(
                  (s) => s.notice,
                  'notice',
                  SignInFailure.notThisPhone,
                ),
        );
        c.dispose();
        await t.pump(const Duration(minutes: 1));
      },
      variant: _both,
    );
  }

  testWidgets('a link that is no use here is said on the code page too', (
    t,
  ) async {
    final links = await atCode(
      t,
      FakeApi({
        'POST /auth/email-requests/req/complete': (_) => (
          410,
          {'error': 'code_expired', 'message': 'This code has expired.'},
        ),
      }),
    );
    for (final (link, words) in [
      ('older/token', SignInFailure.notThisPhone),
      ('req/token', 'This code has expired.'),
      ('older/token', SignInFailure.notThisPhone),
    ]) {
      links.add(Uri.parse('https://portal.example/app/signin/$link'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      await t.pump();
      expect(find.text(words).hitTestable(), findsOneWidget);
    }
    await t.pumpWidget(const SizedBox());
  }, variant: _both);

  testWidgets('and on the QR page, with no camera as well', (t) async {
    final links = StreamController<Uri>.broadcast();
    addTearDown(links.close);
    usePhone(t);
    await t.pumpWidget(
      await appUnderTest(realAuth: true, api: FakeApi({}), links: links.stream),
    );
    await t.pumpAndSettle();
    t.element(find.text('Scan the QR code instead')).push(Routes.signInQr);
    for (var i = 0; i < 10; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump(const Duration(milliseconds: 100));
    }
    links.add(Uri.parse('https://portal.example/app/signin/older/token'));
    await t.pump();
    await t.pump();
    expect(find.textContaining(SignInFailure.notThisPhone), findsOneWidget);
    expect(find.textContaining("The camera isn't available"), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  }, variant: _both);

  testWidgets('Back from the licence page, then another address: its code page '
      'opens, not the licence page again', (t) async {
    Future<void> pumps() async {
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    await atCode(
      t,
      FakeApi({
        'POST /auth/email-requests/req/complete': (_) => (
          403,
          {
            'error': 'licence_basic',
            'message': 'Not on this licence',
            'extension': '204',
            'extensionName': 'Warehouse',
            'refusalToken': 'refusal',
          },
        ),
      }),
    );
    final c = ProviderScope.containerOf(t.element(find.byType(CodeScreen)));
    unawaited(
      c
          .read(authProvider.notifier)
          .completeWithCode('474747')
          .catchError((_) {}),
    );
    await pumps();
    expect(find.byType(BasicScreen), findsOneWidget);
    await t.binding.handlePopRoute();
    await pumps();
    expect(find.byType(BasicScreen), findsNothing);
    await t.enterText(find.byType(TextField).last, 'ben@democo.example');
    await t.tap(find.text('Email me a sign-in link'));
    await pumps();
    expect(find.byType(BasicScreen), findsNothing);
    expect(find.byType(CodeScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  }, variant: _both);

  for (final signsIn in [true, false]) {
    testWidgets('the link opened from the licence page: '
        '${signsIn ? 'signed in' : 'what is wrong with it is said'}', (
      t,
    ) async {
      var refused = false;
      final links = await atCode(
        t,
        FakeApi({
          'POST /auth/email-requests/req/complete': (_) {
            if (refused) {
              return signsIn
                  ? _session('ava')
                  : (410, {'error': 'code_used', 'message': 'Used before.'});
            }
            refused = true;
            return (
              403,
              {'error': 'licence_basic', 'message': 'Not on this licence'},
            );
          },
        }),
      );
      final c = ProviderScope.containerOf(t.element(find.byType(CodeScreen)));
      for (var i = 0; i < 2; i++) {
        if (i == 1) expect(find.byType(BasicScreen), findsOneWidget);
        links.add(Uri.parse('https://portal.example/app/signin/req/token'));
        for (var j = 0; j < 10; j++) {
          await t.pump(const Duration(milliseconds: 100));
        }
      }
      expect(find.byType(BasicScreen), findsNothing);
      if (signsIn) {
        expect(c.read(authProvider), isA<SignedIn>());
      } else {
        expect(find.text('Used before.').hitTestable(), findsOneWidget);
      }
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(minutes: 1));
    }, variant: _both);
  }

  testWidgets('a double tap on Send again sends one email, and says nothing', (
    t,
  ) async {
    final answer = Completer<Object?>();
    final api = FakeApi({
      'POST /auth/email-requests/req/resend': (_) => answer.future,
    });
    await atCode(t, api);
    final at = t.getCenter(find.text('Send again'));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(at);
    await t.pump();
    expect(api.requests.where((r) => r.path.endsWith('/resend')), hasLength(1));
    answer.complete((202, _accepted('req')));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('Wait'), findsNothing);
    await t.pumpWidget(const SizedBox());
  }, variant: _both);

  test('Send again answered after another address was asked for: the last one '
      'counts', () async {
    final answer = Completer<Object?>();
    var id = 0;
    final api = FakeApi({
      'POST /auth/email-requests': (_) => (202, _accepted('req-${++id}')),
      'POST /auth/email-requests/req-1/resend': (_) => answer.future,
    });
    final c = await _container(api, _Store());
    final auth = c.read(authProvider.notifier);
    await auth.requestEmail('ava@democo.example');
    final again = auth.resend();
    await auth.requestEmail('ben@democo.example');
    answer.complete((202, _accepted('req-1')));
    await again;
    expect(c.read(pendingSignInProvider)!.email, 'ben@democo.example');
    expect(c.read(pendingSignInProvider)!.requestId, 'req-2');
  });

  testWidgets('a QR code that was refused is not sent again while the camera '
      'looks at it', (t) async {
    final api = FakeApi({
      'POST /auth/qr/complete': (_) => (
        410,
        {'error': 'code_used', 'message': 'This QR code has been used.'},
      ),
    });
    usePhone(t);
    await t.pumpWidget(await appUnderTest(realAuth: true, api: api));
    await t.pumpAndSettle();
    t.element(find.text('Scan the QR code instead')).push(Routes.signInQr);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    void see(String token) => t
        .widget<ReaderWidget>(find.byType(ReaderWidget))
        .onScan!(Code(text: 'vpapp://signin/$token', isValid: true));
    int sent() =>
        api.requests.where((r) => r.path == '/auth/qr/complete').length;
    for (var i = 0; i < 4; i++) {
      see('one');
      await t.pump(const Duration(seconds: 1));
    }
    expect(sent(), 1);
    see('two');
    await t.pump(const Duration(seconds: 1));
    expect(sent(), 2, reason: 'a new code is another matter');
    await t.pumpWidget(const SizedBox());
  }, variant: _both);

  testWidgets("a QR code is tried again after an answer that isn't the "
      "platform's", (t) async {
    var down = true;
    final api = FakeApi({
      'POST /auth/qr/complete': (_) =>
          down ? (502, '<html>Bad gateway</html>') : _session('ava'),
    });
    usePhone(t);
    await t.pumpWidget(await appUnderTest(realAuth: true, api: api));
    await t.pumpAndSettle();
    t.element(find.text('Scan the QR code instead')).push(Routes.signInQr);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    void see() => t.widget<ReaderWidget>(find.byType(ReaderWidget)).onScan!(
      Code(text: 'vpapp://signin/one', isValid: true),
    );
    int sent() =>
        api.requests.where((r) => r.path == '/auth/qr/complete').length;
    see();
    await t.pump(const Duration(seconds: 1));
    expect(find.text(SignInFailure.offline), findsOneWidget);
    down = false;
    see();
    await t.pump(const Duration(seconds: 1));
    expect(sent(), 2, reason: 'it says to try again');
    await t.pumpWidget(const SizedBox());
  }, variant: _both);

  test('a late first sign-in with the device id that is in use does not sign '
      'that one out', () async {
    final first = Completer<Object?>();
    final api = FakeApi({
      'POST /auth/qr/complete': (r) => r.body.contains('first')
          ? first.future
          : {..._session('ben'), 'deviceId': 'd-same'},
      'POST /devices/me/sign-out': (_) => null,
    });
    final c = await _container(api, _Store());
    final auth = c.read(authProvider.notifier);
    final late = auth
        .completeWithQr('first')
        .then((_) => 'in', onError: (_) => '');
    await pumpEventQueue();
    await auth.completeWithQr('second');
    first.complete({..._session('ben'), 'deviceId': 'd-same'});
    expect(await late, isEmpty);
    await pumpEventQueue();
    expect(c.read(authProvider), isA<SignedIn>());
    expect(_bearersOf(api, 'POST /devices/me/sign-out'), isEmpty);
  });

  group("Android's storage", () {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    late Map<String, String> held;

    /// The Keystore key is gone: every call fails until one may delete all.
    late bool keyGone;
    late List<String> deletedAll;

    setUp(() {
      held = {'vp.deviceId': 'd1', 'vp.refreshToken': 'r1'};
      keyGone = true;
      deletedAll = [];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      // As the plugin's `handleKeyMismatch` does.
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        final key = args['key'] as String?;
        if (keyGone) {
          if ((args['options'] as Map)['resetOnError'] != 'true') {
            throw PlatformException(code: 'Exception encountered');
          }
          deletedAll.add(call.method);
          held.clear();
          keyGone = false;
        }
        switch (call.method) {
          case 'read':
            return held[key];
          case 'write':
            held[key!] = args['value'] as String;
          case 'delete':
            held.remove(key);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    });

    test('a read that fails deletes nothing', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final read in [
        SecureSessionStore().read,
        SecurePendingSignOutStore().read,
      ]) {
        await expectLater(read(), throwsA(isA<PlatformException>()));
      }
      expect(deletedAll, isEmpty);
      keyGone = false;
      expect((await SecureSessionStore().read())!.deviceId, 'd1');
    });

    testWidgets('gone for good: Sign in again gets to the sign-in page, and '
        'that sign-in is kept', (t) async {
      final api = FakeApi({'POST /auth/qr/complete': (_) => _session('ava')});
      usePhone(t);
      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(sp),
            deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
            appResumesProvider.overrideWithValue(const Stream.empty()),
            dioProvider.overrideWith(
              (ref) => buildSessionDio(ref)..httpClientAdapter = api,
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const StartingScreen(),
          ),
        ),
      );
      final c = ProviderScope.containerOf(
        t.element(find.byType(StartingScreen)),
      );
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      await t.tap(find.text('Try again'));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(c.read(authProvider), isA<AuthStarting>());
      expect(held, isNotEmpty, reason: 'nothing goes by itself');
      await t.tap(find.text('Sign in again'));
      // Files go too, which needs real time.
      for (var i = 0; i < 50 && c.read(authProvider) is AuthStarting; i++) {
        await t.runAsync(
          () => Future.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(seconds: 1));
      }
      expect(c.read(authProvider), isA<NotSignedIn>());
      await t.runAsync(
        () => c.read(authProvider.notifier).completeWithQr('qr'),
      );
      await t.pump(const Duration(seconds: 1));
      expect(c.read(authProvider), isA<SignedIn>());
      expect(held['vp.deviceId'], 'd-ava');
    });
  });
}
