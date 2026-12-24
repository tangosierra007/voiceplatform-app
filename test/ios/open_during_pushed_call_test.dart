// iPhone: a push started the app for a call, with no Flutter. The user answers on
// the lock screen and only then opens the app, so Dart starts under a live call.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

const _post = 'POST /devices/me/sip-credentials';

class _Token extends AccessTokenNotifier {
  @override
  String? build() => 't';
}

void main() {
  for (final answered in [true, false]) {
    testWidgets(
      'opened with a pushed call ${answered ? 'answered' : 'ringing'}: '
      'no new password until it has ended, and then one',
      (t) async {
        SharedPreferences.setMockInitialValues({});
        final sp = await SharedPreferences.getInstance();
        final engine = FakeCallEngine(registerAfter: Duration.zero);
        addTearDown(engine.dispose);
        // What the push did natively, with the account it keeps.
        await engine.start();
        final id = engine.simulateIncoming(remoteNumber: '+61491570737');
        if (answered) await engine.answer(id);

        final api = FakeApi({
          _post: (_) => {
            'authUsername': 'mock-202',
            'password': 'made-up',
            'domain': 'sip.demo-co.example',
            'outboundProxy': 'sips:edge.example.test:5061',
            'displayName': 'Ava Nguyen',
            'instanceId': 'urn:uuid:60000000-0000-4000-8000-000000000001',
            'expiresSeconds': 600,
          },
        });
        int posts() => api.requests.where((r) => '$r' == _post).length;
        final c = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(sp),
            sessionStoreProvider.overrideWithValue(MemorySessionStore()),
            pendingSignOutStoreProvider.overrideWithValue(
              MemoryPendingSignOutStore(),
            ),
            deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
            authProvider.overrideWith(() => ScriptedAuth(const SignedIn('d1'))),
            accessTokenProvider.overrideWith(_Token.new),
            callEngineProvider.overrideWithValue(engine),
            pushTokensProvider.overrideWithValue(null),
            micPermissionProvider.overrideWithValue(FakeMic()),
            appResumesProvider.overrideWithValue(const Stream.empty()),
            dioProvider.overrideWith(
              (ref) => buildDio(
                const ApiConfig(
                  baseUrl: 'http://127.0.0.1:9/app/v1',
                  platform: 'ios',
                  appVersion: '1.0.0',
                ),
                accessToken: () => 't',
              )..httpClientAdapter = api,
            ),
          ],
        );
        addTearDown(c.dispose);
        c.listen(engineSessionProvider, (_, _) {});
        Future<void> pass(int seconds) async {
          for (var i = 0; i < seconds; i++) {
            await t.pump(const Duration(seconds: 1));
          }
          await t.pump();
        }

        await pass(60);

        // Each one makes a new SIP password, and the platform drops this phone's
        // contacts for it.
        expect(engine.activeCalls, hasLength(1));
        expect(posts(), 0, reason: 'not under a call');

        engine.remoteHangup(id);
        await pass(6);
        expect(posts(), 1);
        expect(engine.registrationState, RegistrationState.ok);
        await pass(60);
        expect(posts(), 1, reason: 'once');
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
