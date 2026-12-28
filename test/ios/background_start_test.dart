// iPhone: iOS can start the app in the background, for a push or its daily task,
// and run Dart there. The simulator does; the phone may. It suspends the app soon
// after, so nothing that loses the phone when its answer is lost may be asked
// there: the session's refresh spends its token, and the platform signs out a
// phone that sends a spent one (`refresh_reuse`). For 24 hours it answers the last
// one again, while its replacement hasn't been used. The app doesn't count on it,
// and the platform here has no such grace. A new SIP password drops the phone's
// contacts.
import 'dart:async';
import 'dart:convert';

import 'package:call_engine/call_engine.dart' show RegistrationState;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/first_run.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/app_harness.dart';

const _refresh = 'POST /auth/refresh';
const _post = 'POST /devices/me/sip-credentials';
const _put = 'PUT /devices/me/push-token';

void main() {
  late MemorySessionStore store;
  late SharedPreferences sp;
  late FakeApi api;

  /// The platform's side of the session: the token that is good, and the spent.
  late String good;
  late Set<String> spent;
  late bool revoked;

  /// iOS suspends the app here: the answer never gets to it.
  late bool answersLost;
  late bool background;

  int asked(String what) => api.requests.where((r) => '$r' == what).length;

  setUp(() async {
    SharedPreferences.setMockInitialValues({installedKey: true});
    sp = await SharedPreferences.getInstance();
    store = MemorySessionStore(
      const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
    );
    good = 'r1';
    spent = {};
    revoked = answersLost = background = false;
    Object? out(Object? answer) =>
        answersLost ? Completer<Object?>().future : answer;
    api = FakeApi({
      // A token used before revokes the device, without the 24 hours of grace.
      _refresh: (r) {
        final token = (jsonDecode(r.body) as Map)['refreshToken'] as String;
        if (spent.contains(token)) revoked = true;
        if (revoked || token != good) {
          return out((
            401,
            {'error': 'device_revoked', 'message': 'Signed out'},
          ));
        }
        spent.add(token);
        good = 'r${spent.length + 1}';
        return out({
          'accessToken': 'a${spent.length}',
          'accessExpiresAt': '2099-01-01T00:00:00.000Z',
          'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
          'refreshToken': good,
        });
      },
      _post: (_) => out({
        'authUsername': 'mock-202',
        'password': 'made-up',
        'domain': 'sip.demo-co.example',
        'outboundProxy': 'sips:edge.example.test:5061',
        'displayName': 'Ava Nguyen',
        'instanceId': 'urn:uuid:60000000-0000-4000-8000-000000000001',
        'expiresSeconds': 600,
        'pushParam': 'ABCDE12345.com.example.app.voip',
      }),
      _put: (_) => null,
    });
  });

  /// One run of the app, as iOS or the user starts it.
  Future<({ProviderContainer c, FakeCallEngine engine})> run(
    WidgetTester t, {
    VpPushTokens Function(FakeCallEngine)? push,
  }) async {
    final engine = FakeCallEngine(registerAfter: Duration.zero);
    addTearDown(engine.dispose);
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        localDataWipersProvider.overrideWithValue(const []),
        callEngineProvider.overrideWithValue(engine),
        pushTokensProvider.overrideWithValue(push?.call(engine)),
        inBackgroundProvider.overrideWithValue(() async => background),
        micPermissionProvider.overrideWithValue(FakeMic()),
        biometricsProvider.overrideWithValue(FakeBiometrics()),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(engineSessionProvider, (_, _) {});
    await _pass(t, 3);
    return (c: c, engine: engine);
  }

  void flutter(WidgetTester t, AppLifecycleState s) =>
      t.binding.handleAppLifecycleStateChanged(s);

  /// Brought to the front: iOS first, then Flutter.
  Future<void> toFront(WidgetTester t) async {
    background = false;
    flutter(t, AppLifecycleState.inactive);
    await t.pump(const Duration(milliseconds: 200));
    flutter(t, AppLifecycleState.resumed);
    await _pass(t, 3);
  }

  final iphone = TargetPlatformVariant.only(TargetPlatform.iOS);

  testWidgets(
    'suspended with the answer on its way: still signed in when it is '
    'next opened',
    (t) async {
      background = answersLost = true;
      final silent = await run(t);
      silent.c.dispose();

      background = answersLost = false;
      final opened = await run(t);
      expect(opened.c.read(authProvider), isA<SignedIn>());
      expect(revoked, isFalse);
      expect(asked(_post), 1);
    },
    variant: iphone,
  );

  // Each ends the wait by itself, with one refresh and one new password.
  final fronts = <String, Future<void> Function(WidgetTester)>{
    'Flutter hears of it': toFront,
    'inactive for a moment, back again, then in front': (t) async {
      flutter(t, AppLifecycleState.inactive);
      await _pass(t, 3);
      expect(asked(_refresh), 0, reason: 'iOS still has it in the background');
      flutter(t, AppLifecycleState.hidden);
      flutter(t, AppLifecycleState.paused);
      await _pass(t, 3);
      flutter(t, AppLifecycleState.hidden);
      await toFront(t);
    },
    'only iOS knows of it': (t) async {
      background = false;
      await _pass(t, 3);
    },
    'after a night': (t) async {
      await t.pump(const Duration(hours: 9));
      await toFront(t);
    },
  };
  for (final MapEntry(key: how, value: front) in fronts.entries) {
    testWidgets('started in the background, then opened: $how', (t) async {
      background = true;
      final r = await run(t);
      await _pass(t, 60);
      expect(api.requests, isEmpty);
      expect(r.c.read(authProvider), isA<SignedIn>());

      await front(t);
      expect(asked(_refresh), 1);
      expect(asked(_post), 1);
      expect(r.engine.registrationState, RegistrationState.ok);
    }, variant: iphone);
  }

  // What Swift answers (`AppFront.isAway`): true for inactive as well. So here
  // [background] is "not active", whatever Flutter says.
  testWidgets(
    'woken in the background and inactive for a moment, then suspended: '
    'nothing is sent, and the phone stays signed in',
    (t) async {
      background = true;
      final woken = await run(t);
      for (final s in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
      ]) {
        flutter(t, s);
        answersLost = true;
        await _pass(t, 5);
      }
      expect(api.requests, isEmpty);
      woken.c.dispose();

      answersLost = false;
      final opened = await run(t);
      await toFront(t);
      expect((asked(_refresh), revoked), (1, false));
      expect(opened.c.read(authProvider), isA<SignedIn>());
    },
    variant: iphone,
  );

  testWidgets('opened by its icon: inactive first, and the refresh goes in the '
      'moment it is active', (t) async {
    background = true;
    await run(t);
    flutter(t, AppLifecycleState.inactive);
    await t.pump(const Duration(milliseconds: 300));
    expect(asked(_refresh), 0);
    background = false;
    flutter(t, AppLifecycleState.resumed);
    // No time passes: not at the next look, up to 2 s later.
    for (var i = 0; i < 20; i++) {
      await t.pump(Duration.zero);
    }
    expect(asked(_refresh), 1);
  }, variant: iphone);

  // Face ID, Control Centre, a banner pulled down, Apple's call screen: iOS has the
  // app inactive, and the person is there.
  for (final told in [true, false]) {
    testWidgets(
      'something over the open app: the next refresh waits for it to go, '
      '${told ? 'and Flutter says so' : 'and only iOS says so'}',
      (t) async {
        final r = await run(t);
        expect(asked(_refresh), 1);
        background = true;
        if (told) flutter(t, AppLifecycleState.inactive);
        bool? done;
        unawaited(
          r.c.read(authProvider.notifier).refresh().then((ok) => done = ok),
        );
        await _pass(t, 60);
        expect((done, asked(_refresh)), (null, 1));
        background = false;
        if (told) {
          flutter(t, AppLifecycleState.resumed);
          for (var i = 0; i < 20; i++) {
            await t.pump(Duration.zero);
          }
        } else {
          await _pass(t, 2);
        }
        expect((done, asked(_refresh)), (true, 2));
      },
      variant: iphone,
    );
  }

  testWidgets('a sign-in waits for nothing, inactive or not', (t) async {
    store.session = null;
    background = true;
    api.routes['POST /auth/qr/complete'] = (_) => {
      'accessToken': 'a-new',
      'accessExpiresAt': '2099-01-01T00:00:00.000Z',
      'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
      'refreshToken': 'r-new',
      'deviceId': '7a2d3c0f-4b5e-4f60-9bac-1d2e3f4a5b6c',
      'me': fx.me(status: 'available'),
    };
    final r = await run(t);
    flutter(t, AppLifecycleState.inactive);
    unawaited(r.c.read(authProvider.notifier).completeWithQr('qr'));
    await _pass(t, 1);
    expect(r.c.read(authProvider), isA<SignedIn>());
    expect((asked(_refresh), asked(_post)), (0, 1));
    expect(r.engine.registrationState, RegistrationState.ok);
  }, variant: iphone);

  testWidgets('in front nothing waits', (t) async {
    final r = await run(t);
    expect((asked(_refresh), asked(_post)), (1, 1));
    expect(r.engine.registrationState, RegistrationState.ok);
  }, variant: iphone);

  testWidgets('with the app lock on, opened and unlocked', (t) async {
    await sp.setBool(BiometricUnlockNotifier.storageKey, true);
    background = true;
    final r = await run(t);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: r.c,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: AppLock(
            moves: ValueNotifier(0),
            location: () => '/recents',
            child: const Text('tabs'),
          ),
        ),
      ),
    );
    await _pass(t, 3);
    expect(api.requests, isEmpty);
    await toFront(t);
    expect(find.text('Unlock'), findsOneWidget);
    expect((asked(_refresh), asked(_post)), (1, 1), reason: 'still locked');
    // Face ID's own sheet makes the app inactive.
    flutter(t, AppLifecycleState.inactive);
    await t.tap(find.text('Unlock'));
    flutter(t, AppLifecycleState.resumed);
    await _pass(t, 5);
    expect(find.text('Unlock'), findsNothing);
    expect((asked(_refresh), asked(_post)), (1, 1));
  }, variant: iphone);

  testWidgets('answered on the lock screen, and opened during the call', (
    t,
  ) async {
    background = true;
    final r = await run(t);
    await r.engine.start();
    final id = r.engine.simulateIncoming(remoteNumber: '+61491570737');
    await r.engine.answer(id);
    await _pass(t, 20);
    expect(api.requests, isEmpty);

    await toFront(t);
    expect((asked(_refresh), asked(_post)), (1, 0), reason: 'the call is up');
    r.engine.remoteHangup(id);
    await _pass(t, 8);
    expect((asked(_refresh), asked(_post)), (1, 1));
  }, variant: iphone);

  testWidgets('open, and sent to the background with a refresh on its way', (
    t,
  ) async {
    final answer = Completer<Object?>();
    final usual = api.routes[_refresh]!;
    api.routes[_refresh] = (r) {
      final a = usual(r);
      return answer.future.then((_) => a);
    };
    final r = await run(t);
    background = true;
    for (final s in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      flutter(t, s);
    }
    answer.complete();
    await _pass(t, 3);
    expect(store.session!.refreshToken, 'r2', reason: 'kept as before');

    // The next one waits, and those who asked get its answer.
    api.routes[_refresh] = usual;
    bool? done;
    unawaited(
      r.c.read(authProvider.notifier).refresh().then((ok) => done = ok),
    );
    await _pass(t, 30);
    expect((done, asked(_refresh)), (null, 1));
    flutter(t, AppLifecycleState.hidden);
    await toFront(t);
    expect((done, asked(_refresh)), (true, 2));
    expect(store.session!.refreshToken, 'r3');
  }, variant: iphone);

  // The access token has run out, and the user leaves before the 401. A call is
  // then answered on the lock screen, and the app opened in it.
  for (final waits in [true, false]) {
    testWidgets(
      'no new password under a call by a request that waited: ${waits ? 'iOS and Flutter know' : 'only Flutter knows'}',
      (t) async {
        background = true;
        final r = await run(t);
        await r.engine.start();
        final first = r.engine.simulateIncoming(remoteNumber: '+61491570737');
        await r.engine.answer(first);
        await toFront(t);
        expect(
          (asked(_refresh), asked(_post)),
          (1, 0),
          reason: 'the call is up',
        );

        void away() {
          for (final s in const [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
          ]) {
            flutter(t, s);
          }
        }

        background = waits;
        away();
        await _pass(t, 20 * 60);
        r.engine.remoteHangup(first);
        await _pass(t, 5);
        expect(asked(_post), 0);

        // A look at the app: a1 has run out. The user has left before the 401.
        final usual = api.routes[_post]!;
        final slow = Completer<void>();
        var refusedOnce = false;
        api.routes[_post] = (q) {
          if (!refusedOnce) {
            refusedOnce = true;
            return slow.future.then(
              (_) => (401, {'error': 'unauthorized', 'message': 'Expired'}),
            );
          }
          return usual(q);
        };
        final was = background;
        background = false;
        flutter(t, AppLifecycleState.hidden);
        flutter(t, AppLifecycleState.inactive);
        flutter(t, AppLifecycleState.resumed);
        await t.pump(const Duration(milliseconds: 300));
        expect(asked(_post), 1);
        background = was;
        away();
        slow.complete();
        await _pass(t, 60);
        final before = asked(_post);

        // Hours later: a call, answered on the lock screen, the app opened in it.
        await t.pump(const Duration(hours: 3));
        final second = r.engine.simulateIncoming(remoteNumber: '+61491570737');
        await r.engine.answer(second);
        await _pass(t, 5);
        background = false;
        flutter(t, AppLifecycleState.hidden);
        await toFront(t);
        expect(r.engine.activeCalls, isNotEmpty);
        expect(
          asked(_post) - before,
          0,
          reason: 'a new password under the call',
        );
        if (!waits) return;
        expect(r.c.read(credentialsMissingProvider), isFalse);
        r.engine.remoteHangup(second);
        await _pass(t, 8);
        expect(asked(_post) - before, 1);
        expect(r.engine.registrationState, RegistrationState.ok);
      },
      variant: iphone,
    );
  }

  testWidgets('iOS never answers: a return to the front ends it', (t) async {
    final engine = FakeCallEngine(registerAfter: Duration.zero);
    addTearDown(engine.dispose);
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        localDataWipersProvider.overrideWithValue(const []),
        callEngineProvider.overrideWithValue(engine),
        pushTokensProvider.overrideWithValue(null),
        inBackgroundProvider.overrideWithValue(() => Completer<bool>().future),
        micPermissionProvider.overrideWithValue(FakeMic()),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(engineSessionProvider, (_, _) {});
    await _pass(t, 3);
    flutter(t, AppLifecycleState.inactive);
    await toFront(t);
    await _pass(t, 60);
    expect(asked(_refresh), 1);
  }, variant: iphone);

  testWidgets(
    'a signed_out push is asked about at once, in the background too',
    (t) async {
      background = true;
      final r = await run(t);
      revoked = true;
      unawaited(r.c.read(authProvider.notifier).onSignedOutPush());
      await _pass(t, 3);
      expect(asked(_refresh), 1);
      expect(r.c.read(authProvider), isA<SignedOutRemotely>());
      // The one that waited is over with it.
      await toFront(t);
      expect((asked(_refresh), asked(_post)), (1, 0));
    },
    variant: iphone,
  );

  testWidgets(
    'a VoIP token that changes there is sent once the app is opened',
    (t) async {
      const channel = MethodChannel(PushKitTokenSource.channelName);
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            call.method == 'voipToken' ? {'token': 'ab' * 32} : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      background = true;
      await run(
        t,
        push: (engine) {
          final push = VpPushTokens(
            engine: engine,
            source: PushKitTokenSource(),
          );
          addTearDown(push.dispose);
          return push;
        },
      );
      unawaited(
        messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(
            MethodCall('onVoipToken', {'token': 'cd' * 32}),
          ),
          (_) {},
        ),
      );
      messenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            call.method == 'voipToken' ? {'token': 'cd' * 32} : null,
      );
      await _pass(t, 3);
      expect(api.requests, isEmpty);
      await toFront(t);
      final sent = api.requests.where((r) => '$r' == _put);
      expect(sent.last.body, contains('cd' * 32));
    },
    variant: iphone,
  );

  for (final fails in [false, true]) {
    testWidgets(
      'a VoIP token that comes while the one before it is on its way: '
      'the platform has the new one last, ${fails ? 'though the old one '
                'seemed to fail' : 'whichever got there first'}',
      (t) async {
        const channel = MethodChannel(PushKitTokenSource.channelName);
        final messenger = t.binding.defaultBinaryMessenger;
        var token = 'ab' * 32;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'voipToken' ? {'token': token} : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        // What the platform keeps: the last one it is through with.
        String? kept;
        final slow = Completer<void>();
        api.routes[_put] = (r) async {
          final sent = (jsonDecode(r.body) as Map)['token'] as String;
          if (sent == 'ab' * 32) await slow.future;
          kept = sent;
          return fails && sent == 'ab' * 32 ? (503, <String, Object?>{}) : null;
        };
        await run(
          t,
          push: (engine) {
            final push = VpPushTokens(engine: engine);
            addTearDown(push.dispose);
            return push;
          },
        );
        expect(asked(_put), 1);
        token = 'cd' * 32;
        unawaited(
          messenger.handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(
              MethodCall('onVoipToken', {'token': token}),
            ),
            (_) {},
          ),
        );
        await _pass(t, 1);
        expect(kept, token);
        slow.complete();
        await _pass(t, 1);
        expect(kept, token);
        final sent = asked(_put);
        await _pass(t, 60);
        expect(asked(_put), sent, reason: 'and that is the end of it');
      },
      variant: iphone,
    );
  }

  testWidgets('Android refreshes at once, wherever it is, and never asks', (
    t,
  ) async {
    background = true;
    for (final s in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      flutter(t, s);
    }
    var questions = 0;
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        inBackgroundProvider.overrideWithValue(() async {
          questions++;
          return true;
        }),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    c.read(authProvider);
    await t.pump(const Duration(milliseconds: 1));
    expect(asked(_refresh), 1);
    await _pass(t, 1);
    expect(c.read(accessTokenProvider), 'a1');
    expect(questions, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Future<void> _pass(WidgetTester t, int seconds) async {
  for (var i = 0; i < seconds; i++) {
    await t.pump(const Duration(seconds: 1));
  }
  await t.pump();
}
