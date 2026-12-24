// The review before the first lab session: what the
// lab build sends by itself, and what a first answer it can't read does.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/app.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/links.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/dial_only.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/retry.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/platform/phone.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/screens/signin/code_screen.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
// ignore: implementation_imports
import 'package:vp_linphone/src/messages.g.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/alerts_channel.dart';
import '../support/app_harness.dart';
import '../support/phone.dart';

/// Swift's end of the engine.
class _Host implements VpLinphoneHostApi {
  final asked = <String>[];

  @override
  Future<void> register(
    String authUsername,
    String password,
    String domain,
    String outboundProxy,
    String displayName,
    int expiresSeconds,
    String instanceId,
    String? pushProvider,
    String? pushPrid,
    String? pushParam,
  ) async => asked.add('register push: $pushProvider $pushPrid $pushParam');

  @override
  Future<void> unregister() async => asked.add('unregister');
  @override
  Future<bool> isKeyguardLocked() async => false;
  @override
  Future<bool> canUseFullScreenIntent() async => true;
  @override
  Future<UiRequestMsg?> takeUiRequest() async => null;
  @override
  Future<List<PushMsg>> takePendingPushes() async => [];
  @override
  Future<bool> pushTokenUnsent() async => true;
  @override
  Future<BatteryMsg> batteryStatus() async => BatteryMsg(
    ignoringOptimizations: true,
    lateWakesLastWeek: 0,
    manufacturer: 'Apple',
  );

  @override
  dynamic noSuchMethod(Invocation i) => Future<void>.value();
}

Map<String, Object?> _session() => {
  'accessToken': 'access-1',
  'accessExpiresAt': '2099-01-01T00:00:00.000Z',
  'refreshToken': 'refresh-1',
  'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
  'deviceId': fx.uid(0x6, 1),
  'me': fx.me(status: 'available'),
};

Map<String, Object?> _call(int n, String number) => {
  'id': 'call-$n',
  'at': '2026-12-23T02:0$n:00.000Z',
  'direction': 'outgoing',
  'outcome': 'answered',
  'number': number,
  'durationSeconds': 60,
  'mine': true,
};

FakeApi _lab() => FakeApi({
  'GET /config': (_) => {
    'platform': 'ios',
    'minimumVersion': '1.0.0',
    'recommendedVersion': '1.0.0',
    'storeUrl': 'https://example.com',
  },
  'POST /auth/email-requests': (_) => (
    202,
    {'requestId': 'r1', 'expiresInSeconds': 600, 'resendAfterSeconds': 60},
  ),
  'POST /auth/email-requests/r1/complete': (_) => _session(),
  'POST /devices/me/sip-credentials': (_) => {
    'authUsername': 'app1',
    'password': 'made-up',
    'domain': 'bench.voiceplatform.test',
    'outboundProxy': 'sip:localhost:5061;transport=tls',
    'displayName': 'Mia Chen',
    'expiresSeconds': 600,
    'instanceId': 'urn:uuid:${fx.uid(0x6, 1)}',
    // A platform that already offers APNs.
    'pushParam': 'ABCDE12345.au.com.voiceplatform.app.voip',
  },
  'GET /me': (_) => fx.me(status: 'available'),
  'GET /me/caller-ids': (_) => <Object?>[],
  'GET /me/call-settings': (_) => fx.callSettings,
  'GET /me/office-hours': (_) => [fx.officeHours('schedule')],
  'GET /me/devices': (_) => <Object?>[],
  'GET /directory/colleagues': (_) => {
    'total': 0,
    'freeNow': 0,
    'items': <Object?>[],
  },
  'GET /directory/teams': (_) => <Object?>[],
  'GET /directory/shared-contacts': (_) => <Object?>[],
  // The contract refuses an extension or a feature code as the filter.
  'GET /history': (r) => r.uri.queryParameters.containsKey('number')
      ? (400, {'error': 'validation_error', 'message': 'number'})
      : {
          'items': [_call(1, '202')],
          'counts': {'missed': 1, 'voicemail': 0},
        },
  'POST /history/seen': (_) => null,
  'GET /voicemail/boxes': (_) => fx.voicemailBoxes,
  'GET /voicemail/messages': (_) => {'items': <Object?>[]},
  'GET /voicemail/greetings': (_) => <Object?>[],
  'GET /messages/threads': (_) => {'items': <Object?>[], 'unreadTotal': 0},
  'GET /messages/lines': (_) => <Object?>[],
  'POST /devices/me/sign-out': (_) => null,
  'POST /auth/sign-out': (_) => null,
});

void main() {
  late FakeApi api;
  late _Host host;
  late MemorySessionStore store;
  late ProviderContainer app;

  setUpAll(loadAppFonts);

  Future<void> settle(WidgetTester t, [int ms = 1500]) async {
    for (var i = 0; i < ms ~/ 100; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  /// The whole app as the lab build has it, on an iPhone that has both of
  /// Apple's tokens.
  Future<void> open(WidgetTester t) async {
    usePhone(t);
    api = _lab();
    host = _Host();
    store = MemorySessionStore();
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    const channel = MethodChannel('voiceplatform/push');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'voipToken' => {'token': apnsToken('ab12'), 'environment': 'sandbox'},
        'alertToken' => {'token': apnsToken('cd34'), 'kind': 'alert'},
        _ => null,
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await t.pumpWidget(
      ProviderScope(
        retry: retryRequest,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(
            MemoryPendingSignOutStore(),
          ),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          callEngineProvider.overrideWithValue(VpLinphoneEngine(hostApi: host)),
          dialOnlyProvider.overrideWithValue(const {'*43', '202'}),
          micPermissionProvider.overrideWithValue(FakeMic()),
          biometricsProvider.overrideWithValue(FakeBiometrics()),
          phoneLauncherProvider.overrideWithValue(FakePhone()),
          incomingLinksProvider.overrideWithValue(const Stream.empty()),
          phoneContactsSourceProvider.overrideWithValue(
            FixedPhoneContacts(const []),
          ),
          greetingLeftoversProvider.overrideWithValue(() async {}),
          localDataWipersProvider.overrideWithValue(const []),
          apiConfigProvider.overrideWithValue(
            const ApiConfig(
              baseUrl: 'https://lab.test/app/v1',
              platform: 'ios',
              appVersion: '1.0.7',
              deviceModel: 'iPhone 13',
            ),
          ),
          dioProvider.overrideWith(
            (ref) => buildSessionDio(ref)..httpClientAdapter = api,
          ),
        ],
        child: const VoicePlatformApp(),
      ),
    );
    await settle(t);
    app = ProviderScope.containerOf(t.element(find.byType(VoicePlatformApp)));
  }

  /// What the app has asked for since the last call, without repeats.
  List<String> since() {
    final seen = {for (final r in api.requests) '$r'}.toList()..sort();
    api.requests.clear();
    return seen;
  }

  Future<void> typeCode(WidgetTester t) async {
    await t.enterText(find.byType(TextField), 'ava@example.test');
    await t.tap(find.text('Email me a sign-in link'));
    await settle(t);
    expect(find.byType(CodeScreen), findsOneWidget);
    await t.enterText(find.byType(TextField).last, '123456');
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 15));
    debugDefaultTargetPlatformOverride = null;
  }

  testWidgets('every request of the planned steps, and no push token', (
    t,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await open(t);
      expect(since(), ['GET /config']);

      await typeCode(t);
      expect(find.byType(KeypadScreen), findsOneWidget);
      final signIn = since();
      expect(signIn, [
        'GET /directory/colleagues',
        'GET /directory/shared-contacts',
        'GET /events',
        'GET /me',
        'GET /me/caller-ids',
        'POST /auth/email-requests',
        'POST /auth/email-requests/r1/complete',
        'POST /devices/me/sip-credentials',
      ]);
      expect(host.asked.where((a) => a.startsWith('register')), [
        'register push: null null null',
      ]);

      await t.tap(find.bySemanticsLabel(RegExp('^Recents')).last);
      await settle(t);
      final recents = since();
      expect(recents, ['GET /history', 'GET /me', 'POST /history/seen']);

      // The contract's 400 for an extension: the app then uses what it has.
      await t.tap(find.bySemanticsLabel(RegExp('^Details for')).first);
      await settle(t);
      final detail = [
        for (final r in api.requests)
          if (r.uri.queryParameters['number'] case final n?) '$r $n',
      ];
      expect(detail, ['GET /history 202']);
      since();
      app.read(pickedRecentProvider.notifier).pick(null);
      await settle(t);
      since();

      await t.tap(find.text('Voicemail').first);
      await settle(t);
      final voicemail = since();
      expect(voicemail, [
        'GET /history',
        'GET /voicemail/boxes',
        'GET /voicemail/messages',
      ]);

      for (final tab in ['Contacts', 'Me']) {
        await t.tap(find.bySemanticsLabel(RegExp('^$tab')).last);
        await settle(t);
        final asked = since();
        expect(asked.where((r) => !r.startsWith('GET')), isEmpty);
      }

      unawaited(app.read(authProvider.notifier).signOut());
      await settle(t);
      final out = since();
      expect(out, ['POST /devices/me/sign-out']);
      expect(host.asked.last, 'unregister');
    } finally {
      await close(t);
    }
  });

  // Riverpod's own retries were ten, over about 40 seconds.
  testWidgets('a list the platform refuses is asked for once', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await open(t);
      await typeCode(t);
      api.routes['GET /directory/teams'] = (_) =>
          (403, {'error': 'no_permission', 'message': 'No'});
      api.requests.clear();
      app.invalidate(teamsProvider);
      final sub = app.listen(teamsProvider, (_, _) {});
      await settle(t, 60000);
      sub.close();
      final times = api.requests
          .where((r) => '$r' == 'GET /directory/teams')
          .length;
      expect(times, 1);
    } finally {
      await close(t);
    }
  });

  // The code is used up and the platform counts a signed-in device, which only
  // the portal can sign out. The screen only knows SignInFailure.
  test('an answer to the code that the app cannot read is explained', () async {
    final api = _lab()
      ..routes['POST /auth/email-requests/r1/complete'] = (_) =>
          _session()..['me'] = (fx.me(status: 'available')..remove('support'));
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    final auth = c.read(authProvider.notifier);
    await pumpEventQueue();
    await auth.requestEmail('ava@example.test');
    Object? why;
    try {
      await auth.completeWithCode('123456');
    } catch (e) {
      why = e;
    }
    await pumpEventQueue();
    expect(c.read(authProvider), isA<NotSignedIn>());
    expect(
      why,
      isA<SignInFailure>().having(
        (f) => f.message,
        'message',
        SignInFailure.unexpected,
      ),
    );
  });
}
