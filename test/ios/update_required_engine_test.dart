// Guardrail M7 (APP7), iPhone: below the platform's minimum version the app
// can't register or call. The engine unregisters after a 426 or `GET /config`, a
// call already up finishes first, and a config that is missing, broken or
// taken back never locks anyone out.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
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
  late Completer<void>? caughtUp;
  late List<bool> refusing;

  Object? credentials(SeenRequest _) => {
    'authUsername': 'u',
    'password': 'not-a-real-password',
    'domain': 'demo-co.sip.example',
    'outboundProxy': 'sip:sip.example:5061;transport=tls',
    'displayName': 'Ava',
    'expiresSeconds': 600,
    'instanceId': 'urn:uuid:6f1c2b9e-3a4d-4e5f-8a9b-0c1d2e3f4a5b',
    'pushParam': 'voiceplatform-app',
  };

  setUp(() {
    caughtUp = null;
    refusing = [];
    engine = _Engine();
    resumes = StreamController<void>.broadcast();
    api = FakeApi({
      'POST /auth/refresh': (_) => {
        'accessToken': 'a',
        'accessExpiresAt': '2099-01-01T00:00:00.000Z',
        'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
        'refreshToken': 'r2',
      },
      'POST /devices/me/sip-credentials': credentials,
      'GET /config': (_) => _config('1.0.0'),
      'GET /me': (_) => (426, _config('2.0.0')),
    });
  });

  Future<void> settle() => pumpEventQueue(times: 80);

  /// Signed in and registered, version 1.0.0.
  Future<ProviderContainer> start() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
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
        engineCaughtUpProvider.overrideWithValue(() async => caughtUp?.future),
        refuseNewCallsProvider.overrideWithValue(
          (on) async => refusing.add(on),
        ),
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

  group('unregisters and stops, still signed in', () {
    test('after a 426', () async {
      final c = await start();
      await refused(c);
      expect(engine.log, ['unregister', 'stop']);
      expect(c.read(authProvider), isA<SignedIn>());
    });

    test('after GET /config, and nothing registers it again', () async {
      final c = await start();
      api.routes['GET /config'] = (_) => _config('2.0.0');
      await c.read(appConfigProvider.notifier).check();
      await settle();
      expect(engine.log, ['unregister', 'stop']);

      final before = posts();
      resumes.add(null);
      await settle();
      expect(await c.read(authProvider.notifier).refresh(), isTrue);
      await settle();
      expect(posts(), before);
      expect(engine.log, isNot(contains('register')));
    });

    test('a register on its way when the answer comes is undone', () async {
      final c = await start();
      await engine.unregister();
      engine
        ..log.clear()
        ..gate = Completer<void>();
      resumes.add(null);
      await settle();
      expect(engine.log, ['start', 'register']);
      await refused(c);
      engine.gate!.complete();
      await settle();
      expect(engine.log.sublist(2), ['unregister', 'stop']);
    });
  });

  group('a live call', () {
    test('finishes first; then the phone unregisters', () async {
      final c = await start();
      final id = engine.simulateIncoming(remoteNumber: _number);
      await engine.answer(id);
      await refused(c);
      expect(engine.log, isEmpty);
      expect(engine.activeCalls.single.state, CallState.connected);
      await engine.hold(id);
      await engine.resume(id);
      expect(engine.log, isEmpty);

      await engine.hangup(id);
      await settle();
      expect(engine.log, ['unregister', 'stop']);
    });

    test('still ringing when the answer came can be taken', () async {
      final c = await start();
      final id = engine.simulateIncoming(remoteNumber: _number);
      await refused(c);
      await engine.answer(id);
      await settle();
      expect(engine.activeCalls.single.state, CallState.connected);
      engine.remoteHangup(id);
      await settle();
      expect(engine.log, ['unregister', 'stop']);
    });

    test('a new one meanwhile is declined on this phone, and the first goes '
        'on', () async {
      final c = await start();
      final first = engine.simulateIncoming(remoteNumber: _number);
      await engine.answer(first);
      await refused(c);
      final ended = <CallSnapshot>[];
      final sub = engine.calls.listen((s) {
        if (s.state == CallState.ended) ended.add(s);
      });
      addTearDown(sub.cancel);
      final second = engine.simulateIncoming(remoteNumber: '0491570157');
      await settle();
      expect(ended.single.id, second);
      expect(ended.single.endReason, EndReason.declined);
      expect(engine.activeCalls.single.id, first);
      expect(engine.log, isEmpty);
    });

    test('has the engine refuse new ones at once, and take them again when '
        'the minimum is taken back', () async {
      final c = await start();
      final id = engine.simulateIncoming(remoteNumber: _number);
      await engine.answer(id);
      expect(refusing, isEmpty);
      // Before the app has even caught up with the calls there are.
      caughtUp = Completer<void>();
      await refused(c);
      expect(refusing, [true]);
      caughtUp!.complete();
      await settle();

      resumes.add(null);
      await settle();
      expect(c.read(updateRequiredProvider), isNull);
      expect(
        refusing,
        [true, false],
        reason:
            'still registered, so nothing '
            'else would',
      );
      expect(engine.log, isEmpty);
    });

    test('that the native side has and hasn\'t told yet (a push opened the '
        'app) is waited for', () async {
      final c = await start();
      caughtUp = Completer<void>();
      await refused(c);
      expect(engine.log, isEmpty);
      final id = engine.simulateIncoming(remoteNumber: _number);
      caughtUp!.complete();
      await settle();
      expect(engine.log, isEmpty);
      await engine.answer(id);
      await engine.hangup(id);
      await settle();
      expect(engine.log, ['unregister', 'stop']);
    });

    test('and a sign-out during it still ends everything', () async {
      final c = await start();
      final id = engine.simulateIncoming(remoteNumber: _number);
      await engine.answer(id);
      await refused(c);
      await c.read(authProvider.notifier).signOutLocally();
      await settle();
      expect(engine.activeCalls, isEmpty);
      expect(engine.log.take(2), ['unregister', 'stop']);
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
        'front, and the phone registers again', () async {
      final c = await start();
      await refused(c);
      expect(engine.log, ['unregister', 'stop']);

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
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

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
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });
}

/// Logs what the session asks of it; [gate] holds a register.
class _Engine extends FakeCallEngine {
  _Engine() : super(registerAfter: Duration.zero);
  final log = <String>[];
  Completer<void>? gate;

  @override
  Future<void> start() {
    log.add('start');
    return super.start();
  }

  @override
  Future<void> register(SipAccount account) async {
    log.add('register');
    await gate?.future;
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
