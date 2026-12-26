// The app is updated over an older one: what that one stored, in the real
// stores and by the names it used, still counts. Writing the names out here is
// the point: a change of one would sign everybody out.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/app_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('still signed in, registered, and with the unlock on; nothing new is '
      'asked first', () async {
    FlutterSecureStorage.setMockInitialValues({
      'vp.deviceId': 'device-a',
      'vp.refreshToken': 'refresh-a',
    });
    SharedPreferences.setMockInitialValues({
      'vp.micAskedAtSignIn': true,
      'vp.biometricUnlock': true,
    });
    final sp = await SharedPreferences.getInstance();
    final engine = FakeCallEngine(registerAfter: Duration.zero);
    final api = FakeApi({
      'GET /config': (_) => {
        'platform': 'android',
        'minimumVersion': '1.0.0',
        'recommendedVersion': '1.0.0',
        'storeUrl': 'https://play.google.com/store/apps/details?id=x',
      },
      'POST /auth/refresh': (_) => {
        'accessToken': 'access-b',
        'accessExpiresAt': '2099-01-01T00:00:00.000Z',
        'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
        'refreshToken': 'refresh-b',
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
    });
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        callEngineProvider.overrideWithValue(engine),
        pushTokensProvider.overrideWithValue(null),
        micPermissionProvider.overrideWithValue(FakeMic()),
        appResumesProvider.overrideWithValue(const Stream.empty()),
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
    unawaited(c.read(appConfigProvider.notifier).check());
    c.read(engineSessionProvider);
    c.read(authProvider);
    await pumpEventQueue(times: 120);

    expect(
      c.read(authProvider),
      isA<SignedIn>().having((s) => s.deviceId, 'device', 'device-a'),
    );
    expect(c.read(biometricUnlockProvider), isTrue);
    expect(engine.registrationState, RegistrationState.ok);
    expect(api.requests.map((r) => '$r'), [
      'GET /config',
      'POST /auth/refresh',
      'POST /devices/me/sip-credentials',
    ]);
    expect(api.requests[1].body, contains('"refreshToken":"refresh-a"'));
    expect(await const FlutterSecureStorage().readAll(), {
      'vp.deviceId': 'device-a',
      'vp.refreshToken': 'refresh-b',
      // When the platform last answered, and no more.
      'vp.keptUse': allOf(
        contains('"device":"device-a","good":true'),
        isNot(contains('not-a-real-password')),
      ),
    });
  });
}
