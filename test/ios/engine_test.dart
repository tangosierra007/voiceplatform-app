// iPhone: registering with no push until the platform has APNs, and none of
// the Android-only questions, cards or prompts.
import 'dart:async';
import 'dart:io' show HttpOverrides;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/engine/full_screen_access.dart';
import 'package:voiceplatform_app/engine/phone_extras.dart';
import 'package:voiceplatform_app/engine/push_token_input.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../../tool/mock_server/fixtures.dart';
import '../../tool/mock_server/server.dart';
import '../support/alerts_channel.dart';
import '../support/call_fakes.dart';
import '../support/fakes.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  setUp(() {
    HttpOverrides.global = null;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('today: PushKit has a token, the platform has no APNs, and the phone '
      'registers with no push and sends no token', () async {
    messenger.setMockMethodCallHandler(
      const MethodChannel(PushKitTokenSource.channelName),
      (_) async => {'token': apnsToken('ab12'), 'environment': 'sandbox'},
    );
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    final server = await MockServer.start(port: 0);
    addTearDown(server.close);
    final engine = _Engine();
    final push = VpPushTokens(engine: engine);
    final mic = FakeMic(granted: false);
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        callEngineProvider.overrideWithValue(engine),
        pushTokensProvider.overrideWithValue(push),
        micPermissionProvider.overrideWithValue(mic),
        appResumesProvider.overrideWithValue(const Stream.empty()),
        apiConfigProvider.overrideWithValue(
          ApiConfig(
            baseUrl: server.baseUri.toString(),
            platform: 'ios',
            appVersion: '1.0.0',
            deviceModel: 'iPhone 15 Pro',
          ),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.read(engineSessionProvider);
    c.read(authProvider);
    await pumpEventQueue();
    await c.read(authProvider.notifier).completeWithQr(SignInFixtures.qrToken);
    await pumpEventQueue(times: 50);
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(engine.registrationState, RegistrationState.ok);
    expect(push.current, apnsToken('ab12'));
    expect(engine.accounts.single.push, isNull);
    expect(server.lastPushToken, isNull);
    expect(mic.notificationAsks, 0, reason: 'asked later, not at sign-in');
    expect(mic.requests, 1);
    await engine.dispose();
  });

  test('the engine is never asked about battery, full screen, the lock '
      'screen or going to the back', () async {
    final asked = <String>[];
    const prefix = 'dev.flutter.pigeon.vp_linphone.VpLinphoneHostApi.';
    for (final m in [
      'batteryStatus',
      'openBatteryOptimizationSettings',
      'canUseFullScreenIntent',
      'openFullScreenIntentSettings',
      'isKeyguardLocked',
      'moveToBackAfterCall',
    ]) {
      messenger.setMockMessageHandler('$prefix$m', (_) async {
        asked.add(m);
        return null;
      });
      addTearDown(() => messenger.setMockMessageHandler('$prefix$m', null));
    }
    final c = ProviderContainer(
      overrides: [
        callEngineProvider.overrideWithValue(VpLinphoneEngine()),
        appResumesProvider.overrideWithValue(const Stream.empty()),
      ],
    );
    addTearDown(c.dispose);
    final x = c.read(phoneExtrasProvider);
    expect(await x.battery(), isNull);
    expect(await x.canUseFullScreen(), isTrue);
    expect(await x.isLocked(), isFalse);
    expect(await x.moveToBackAfterCall(), isFalse);
    await x.openBatterySettings();
    await x.openFullScreenSettings();
    expect(await c.read(batteryCardProvider.future), isNull);
    expect(await c.read(fullScreenAccessProvider.notifier).check(), isTrue);
    expect(await x.takePendingPushes(), isEmpty);
    expect(asked, isEmpty);
  });

  test('the contract input: environment and kind for APNs, never for FCM', () {
    Map<String, Object?> sent(
      VpPushProvider provider, [
      VpPushEnvironment? environment,
      VpPushKind? kind,
    ]) => pushTokenInput(
      VpPushToken(
        provider: provider,
        token: 't',
        environment: environment,
        kind: kind,
      ),
    ).toJson();

    const apns = {'provider': 'apns', 'token': 't'};
    expect(
      sent(VpPushProvider.apns, VpPushEnvironment.sandbox, VpPushKind.voip),
      {...apns, 'environment': 'sandbox', 'kind': 'voip'},
    );
    expect(
      sent(VpPushProvider.apns, VpPushEnvironment.production, VpPushKind.alert),
      {...apns, 'environment': 'production', 'kind': 'alert'},
    );
    // A profile that can't be read: left out, not guessed.
    expect(sent(VpPushProvider.apns, null, VpPushKind.voip), {
      ...apns,
      'kind': 'voip',
    });
    const fcm = {'provider': 'fcm', 'token': 't'};
    expect(sent(VpPushProvider.fcm), fcm);
    expect(
      sent(VpPushProvider.fcm, VpPushEnvironment.sandbox, VpPushKind.voip),
      fcm,
      reason: 'the API refuses them with fcm',
    );
  });

  test('no Bluetooth permission is asked for', () async {
    final asked = <String>[];
    const channel = MethodChannel('flutter.baseflow.com/permissions/methods');
    messenger.setMockMethodCallHandler(channel, (c) async {
      asked.add(c.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await const DeviceMicPermission().requestBluetooth();
    expect(asked, isEmpty);
  });
}

/// Keeps the accounts it was registered with.
class _Engine extends FakeCallEngine {
  _Engine() : super(registerAfter: Duration.zero);
  final accounts = <SipAccount>[];

  @override
  Future<void> register(SipAccount account) {
    accounts.add(account);
    return super.register(account);
  }
}
