// Below the platform's minimum version (APP7): AppUpdate shows and no call can
// be started. The engine is left alone, so the phone goes on ringing, and a
// call keeps its screen. A config that is missing, broken or taken back never
// locks anyone out.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';
import 'package:voiceplatform_app/screens/signin/update_screen.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

const _number = '0491570156';

Map<String, Object?> _config(String minimum) => {
  'platform': 'android',
  'minimumVersion': minimum,
  'recommendedVersion': minimum,
  'storeUrl': 'https://play.google.com/store/apps/details?id=x',
};

void main() {
  late FakeApi api;
  late _Engine engine;
  late StreamController<void> resumes;

  setUp(() {
    engine = _Engine();
    resumes = StreamController<void>.broadcast();
    api = FakeApi({
      'POST /auth/refresh': (_) => {
        'accessToken': 'a',
        'accessExpiresAt': '2099-01-01T00:00:00.000Z',
        'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
        'refreshToken': 'r2',
      },
      'POST /devices/me/sip-credentials': (_) => {
        'authUsername': 'u',
        'password': 'not-a-real-password',
        'domain': 'demo-co.sip.example',
        'outboundProxy': 'sip:sip.example:5061;transport=tls',
        'displayName': 'Ava',
        'expiresSeconds': 600,
        'instanceId': 'urn:uuid:6f1c2b9e-3a4d-4e5f-8a9b-0c1d2e3f4a5b',
        'pushParam': 'voiceplatform-app',
      },
      'GET /config': (_) => _config('1.0.0'),
      'GET /me': (_) => (426, _config('2.0.0')),
    });
  });

  Future<void> settle() => pumpEventQueue(times: 80);

  /// Signed in and registered, version 1.0.0.
  Future<ProviderContainer> start() async {
    SharedPreferences.setMockInitialValues({micAskedAtSignInKey: true});
    final sp = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(
          MemorySessionStore(
            const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
          ),
        ),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        callEngineProvider.overrideWithValue(engine),
        pushTokensProvider.overrideWithValue(null),
        micPermissionProvider.overrideWithValue(FakeMic()),
        appResumesProvider.overrideWithValue(resumes.stream),
        apiConfigProvider.overrideWithValue(
          const ApiConfig(
            baseUrl: 'http://127.0.0.1:9/app/v1',
            platform: 'android',
            appVersion: '1.0.0',
          ),
        ),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    addTearDown(resumes.close);
    c.read(engineSessionProvider);
    c.read(authProvider);
    await settle();
    expect(engine.registrationState, RegistrationState.ok);
    engine.log.clear();
    return c;
  }

  Future<void> refused(ProviderContainer c) async {
    await expectLater(c.read(appApiProvider).me.getMe(), throwsA(anything));
    await settle();
  }

  int posts() => api.requests
      .where((r) => '$r' == 'POST /devices/me/sip-credentials')
      .length;

  group('the engine is left alone', () {
    test('after a 426, and when the app comes to the front', () async {
      final c = await start();
      await refused(c);
      expect(c.read(updateRequiredProvider), isNotNull);
      final before = posts();
      api.routes['GET /config'] = (_) => _config('2.0.0');
      resumes.add(null);
      await settle();
      expect(c.read(updateRequiredProvider), isNotNull);
      expect(engine.log, isEmpty);
      expect(engine.registrationState, RegistrationState.ok);
      expect(posts(), before);
      expect(c.read(authProvider), isA<SignedIn>());
    });

    test('with a call up, and with one that comes later', () async {
      final c = await start();
      final first = engine.simulateIncoming(remoteNumber: _number);
      await engine.answer(first);
      await refused(c);
      expect(engine.activeCalls.single.state, CallState.connected);
      await engine.hangup(first);
      await settle();

      final second = engine.simulateIncoming(remoteNumber: '0491570157');
      await settle();
      expect(engine.activeCalls.single.state, CallState.incoming);
      await engine.answer(second);
      await settle();
      expect(engine.activeCalls.single.state, CallState.connected);
      expect(engine.log, isEmpty);
    });

    test('a sign-out still ends everything', () async {
      final c = await start();
      await refused(c);
      await c.read(authProvider.notifier).signOutLocally();
      await settle();
      expect(engine.log, ['unregister', 'stop']);
    });
  });

  group('never locks anyone out', () {
    test('a config that fails, is missing or makes no sense', () async {
      final c = await start();
      for (final answer in <Object? Function(SeenRequest)>[
        (_) => throw StateError('no network'),
        (_) => (404, {'error': 'not_found', 'message': 'x'}),
        (_) => (500, {'error': 'x', 'message': 'x'}),
        (_) => <String, Object?>{},
        (_) => _config(''),
        (_) => _config('latest'),
      ]) {
        api.routes['GET /config'] = answer;
        await c.read(appConfigProvider.notifier).check();
        await settle();
        expect(c.read(updateRequiredProvider), isNull);
      }
      expect(engine.log, isEmpty);
    });

    test('a 426 that is not ours asks GET /config, which decides', () async {
      final c = await start();
      api.routes['GET /me'] = (_) => (426, {'message': 'Upgrade Required'});
      await refused(c).timeout(const Duration(seconds: 5));
      expect(c.read(updateRequiredProvider), isNull);
      expect(engine.log, isEmpty);

      // Something in the way that answers everything so: asked once each time.
      api.requests.clear();
      api.routes['GET /config'] = (_) => (426, {'message': 'Upgrade Required'});
      await refused(c).timeout(const Duration(seconds: 5));
      expect(api.requests.map((r) => '$r'), ['GET /me', 'GET /config']);
      expect(c.read(updateRequiredProvider), isNull);

      api.routes['GET /config'] = (_) => _config('2.0.0');
      await refused(c).timeout(const Duration(seconds: 5));
      expect(c.read(updateRequiredProvider), isNotNull);
    });

    test('a minimum taken back: looked at again when the app comes to the '
        'front', () async {
      final c = await start();
      await refused(c);

      // Not by a config that can't be had.
      api.routes['GET /config'] = (_) => throw StateError('no network');
      resumes.add(null);
      await settle();
      expect(c.read(updateRequiredProvider), isNotNull);

      api.routes['GET /config'] = (_) => _config('1.0.0');
      resumes.add(null);
      await settle();
      expect(c.read(updateRequiredProvider), isNull);
      expect(engine.registrationState, RegistrationState.ok);
      expect(engine.log, isEmpty);
    });
  });

  group('on the phone', () {
    Future<ProviderContainer> app(
      WidgetTester tester,
      FakeCallEngine e, {
      FakePhone? phone,
    }) async {
      usePhone(tester);
      await tester.pumpWidget(
        await appUnderTest(engine: e, phone: phone, appVersion: '1.0.0'),
      );
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );
    }

    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('the call keeps its screen, and its hang up; then AppUpdate', (
      tester,
    ) async {
      final e = FakeCallEngine(outgoing: OutgoingScript.manual);
      final c = await app(tester, e);
      final id = e.simulateIncoming(remoteNumber: _number);
      await e.answer(id);
      await frames(tester);
      expect(find.byType(InCallScreen), findsOneWidget);

      c.read(updateRequiredProvider.notifier).set(configWithMinimum('2.0.0'));
      await frames(tester);
      expect(find.byType(InCallScreen), findsOneWidget);
      expect(find.byType(UpdateScreen), findsNothing);

      await e.hangup(id);
      await frames(tester);
      expect(find.byType(UpdateScreen), findsOneWidget);
    });

    testWidgets(
      'a call that comes later shows, can be ended, and leads back to '
      'AppUpdate',
      (tester) async {
        final e = FakeCallEngine(outgoing: OutgoingScript.manual);
        final c = await app(tester, e);
        c.read(updateRequiredProvider.notifier).set(configWithMinimum('2.0.0'));
        await frames(tester);
        expect(find.byType(UpdateScreen), findsOneWidget);

        final id = e.simulateIncoming(remoteNumber: _number);
        await frames(tester);
        expect(find.byType(IncomingScreen), findsOneWidget);
        await e.decline(id);
        await frames(tester);
        expect(find.byType(UpdateScreen), findsOneWidget);
      },
    );

    testWidgets('no new call from here, but an emergency number still goes to '
        "the phone's dialler", (tester) async {
      final phone = FakePhone();
      final e = FakeCallEngine(outgoing: OutgoingScript.manual);
      final c = await app(tester, e, phone: phone);
      final id = e.simulateIncoming(remoteNumber: _number);
      await e.answer(id);
      c.read(updateRequiredProvider.notifier).set(configWithMinimum('2.0.0'));
      await frames(tester);

      final screen = tester.element(find.byType(InCallScreen));
      expect(await startCallWith(screen, c.read, '0491570157'), isNull);
      await frames(tester);
      expect(e.activeCalls.single.id, id);
      expect(e.activeCalls.single.state, CallState.connected);
      expect(find.text('Update the app to make calls.'), findsOneWidget);

      unawaited(startCallWith(screen, c.read, '000'));
      await frames(tester);
      await tester.tap(find.text('Call 000 now'));
      await frames(tester);
      expect(phone.dialled, ['000']);
      e.remoteHangup(id);
      await frames(tester);
    });
  });
}

/// Logs what the session asks of it.
class _Engine extends FakeCallEngine {
  _Engine() : super(registerAfter: Duration.zero);
  final log = <String>[];

  @override
  Future<void> start() {
    log.add('start');
    return super.start();
  }

  @override
  Future<void> register(SipAccount account) {
    log.add('register');
    return super.register(account);
  }

  @override
  Future<void> unregister() {
    log.add('unregister');
    return super.unregister();
  }

  @override
  Future<void> stop() {
    log.add('stop');
    return super.stop();
  }
}
