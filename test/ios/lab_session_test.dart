// A lab session's build (VP_DIAL_ONLY): it calls the
// numbers on its list and no other, and sends no push token anywhere, even to
// a platform that is ready for them. The emergency numbers don't change.
import 'dart:async';
import 'dart:io' show HttpOverrides;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/dial_only.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/alerts.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/platform/phone.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
// ignore: implementation_imports
import 'package:vp_linphone/src/messages.g.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../../tool/mock_server/fixtures.dart';
import '../../tool/mock_server/server.dart';
import '../support/alerts_channel.dart';
import '../support/call_fakes.dart';
import '../support/fakes.dart';

const _lab = {'*43', '202'};

/// Swift's end of the engine: keeps what the REGISTER would carry.
class _Host implements VpLinphoneHostApi {
  final push = <(String?, String?, String?)>[];
  final updates = <String>[];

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
  ) async => push.add((pushProvider, pushPrid, pushParam));

  @override
  Future<void> updatePush(String provider, String prid, String param) async =>
      updates.add(prid);

  @override
  Future<bool> pushTokenUnsent() async => true;

  @override
  dynamic noSuchMethod(Invocation i) => Future<void>.value();
}

void main() {
  test('the list', () {
    expect(parseDialOnly(''), isNull);
    expect(parseDialOnly('*43,202'), _lab);
    expect(parseDialOnly(' *43 , 202,'), _lab);
    for (final typo in [',', 'abc', ' ']) {
      expect(parseDialOnly(typo), isEmpty, reason: 'nothing is allowed');
      expect(mayDial(parseDialOnly(typo), '202'), isFalse);
      expect(mayDial(parseDialOnly(typo), ''), isFalse);
    }
    expect(mayDial(null, '0355501234'), isTrue);
    for (final n in ['*43', '202', ' 2 0 2 ']) {
      expect(mayDial(_lab, n), isTrue, reason: n);
    }
    for (final n in ['201', '203', '43', '+202', '2020', '*97', '']) {
      expect(mayDial(_lab, n), isFalse, reason: n);
    }
  });

  test('off in a build without the define', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    expect(c.read(dialOnlyProvider), isNull);
  });

  group('calls', () {
    late FakeCallEngine engine;

    Future<(BuildContext, ProviderContainer)> screen(
      WidgetTester t,
      Set<String>? only,
    ) async {
      engine = FakeCallEngine(
        registerAfter: Duration.zero,
        outgoing: OutgoingScript.manual,
      );
      await engine.start();
      await engine.register(
        const SipAccount(
          authUsername: 'app1',
          password: 'made-up',
          domain: 'bench.voiceplatform.test',
          outboundProxy: 'sip:localhost:5061;transport=tls',
          displayName: 'Mia Chen',
          expiresSeconds: 3600,
          instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
        ),
      );
      await t.pump(const Duration(milliseconds: 10));
      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      late BuildContext at;
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          callEngineProvider.overrideWithValue(engine),
          micPermissionProvider.overrideWithValue(FakeMic(granted: true)),
          dialOnlyProvider.overrideWithValue(only),
          phoneLauncherProvider.overrideWithValue(FakePhone()),
        ],
      );
      addTearDown(c.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  at = context;
                  return const SizedBox();
                },
              ),
            ),
          ),
        ),
      );
      return (at, c);
    }

    testWidgets('only the list is called', (t) async {
      final (at, c) = await screen(t, _lab);
      for (final n in ['201', '203', '0355501234']) {
        expect(await startCallWith(at, c.read, n), isNull, reason: n);
        expect(engine.activeCalls, isEmpty, reason: n);
      }
      await t.pump();
      expect(
        find.text("This test build can't call that number."),
        findsOneWidget,
      );
      for (final n in _lab) {
        final id = await startCallWith(at, c.read, n);
        expect(engine.activeCalls.single.remoteNumber, n);
        await engine.hangup(id!);
      }
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    });

    testWidgets('an emergency number still opens the emergency sheet', (
      t,
    ) async {
      // Even for a list that names nothing, or names them.
      for (final only in [
        _lab,
        <String>{},
        {'000', '112', '106'},
      ]) {
        final (at, c) = await screen(t, only);
        for (final n in ['000', '112', '106', '+61 000']) {
          unawaited(startCallWith(at, c.read, n));
          await t.pump();
          await t.pump(const Duration(seconds: 1));
          expect(find.byType(EmergencySheet), findsOneWidget, reason: n);
          expect(engine.activeCalls, isEmpty, reason: n);
          await t.tap(find.text('Cancel'));
          await t.pump();
          await t.pump(const Duration(seconds: 1));
        }
        await t.pumpWidget(const SizedBox());
      }
    });
  });

  group('push', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    /// Signs in to a platform that has APNs, on a phone with both tokens.
    Future<(_Host, MockServer)> signIn(Set<String>? only) async {
      final messenger =
          TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      HttpOverrides.global = null;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      const channel = MethodChannel(PushKitTokenSource.channelName);
      messenger.setMockMethodCallHandler(channel, (call) async {
        return switch (call.method) {
          'voipToken' => {'token': apnsToken('ab12'), 'environment': 'sandbox'},
          'alertToken' => {
            'token': apnsToken('cd34'),
            'kind': 'alert',
            'environment': 'sandbox',
          },
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      final server = await MockServer.start(
        port: 0,
        sipAccount: () => {
          'authUsername': 'app1',
          'password': 'made-up',
          'domain': 'bench.voiceplatform.test',
          'outboundProxy': 'sip:localhost:5061;transport=tls',
          'displayName': 'Mia Chen',
          'expiresSeconds': 3600,
          'pushParam': 'ABCDE12345.au.com.voiceplatform.app.voip',
        },
      );
      addTearDown(server.close);
      final host = _Host();
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(MemorySessionStore()),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          callEngineProvider.overrideWithValue(VpLinphoneEngine(hostApi: host)),
          micPermissionProvider.overrideWithValue(FakeMic(granted: true)),
          appResumesProvider.overrideWithValue(const Stream.empty()),
          dialOnlyProvider.overrideWithValue(only),
          apiConfigProvider.overrideWithValue(
            ApiConfig(
              baseUrl: '${server.baseUri}',
              platform: 'ios',
              appVersion: '1.0.0',
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      c.read(engineSessionProvider);
      c.read(alertLinkProvider);
      c.read(authProvider);
      await pumpEventQueue();
      await c
          .read(authProvider.notifier)
          .completeWithQr(SignInFixtures.qrToken);
      await pumpEventQueue(times: 50);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // PushKit and Apple bring new ones while the app runs.
      for (final (method, token) in [
        ('onVoipToken', apnsToken('ab99')),
        ('onAlertToken', apnsToken('cd99')),
      ]) {
        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, {'token': token, 'kind': 'alert'}),
          ),
          (_) {},
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return (host, server);
    }

    test('a lab build registers with none and sends no token', () async {
      final (host, server) = await signIn(_lab);
      expect(host.push, [(null, null, null)]);
      expect(host.updates, isEmpty);
      expect(server.pushTokens, isEmpty);
    });

    test('the same phone and platform without the list send both', () async {
      final (host, server) = await signIn(null);
      expect(host.push.single.$1, 'apns');
      expect(host.push.single.$2, apnsToken('ab12'));
      expect(host.updates, [apnsToken('ab99')]);
      // Each of the two, and each new one, as its own kind.
      expect(
        {for (final t in server.pushTokens) (t['kind'], t['token'])},
        {
          ('voip', apnsToken('ab12')),
          ('alert', apnsToken('cd34')),
          ('voip', apnsToken('ab99')),
          ('alert', apnsToken('cd99')),
        },
      );
      expect(server.pushTokens.first['environment'], 'sandbox');
    });
  });
}
