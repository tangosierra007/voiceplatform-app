// Found by the independent review of IOS-62: refused sign-ins the app didn't
// count. Each counts against the network's address, so there are never more than
// two refusals in any 10 minutes.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/engine/sip_retry.dart';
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

class _Auth extends ScriptedAuth {
  _Auth() : super(const SignedIn('d1'));
  void leave() => state = const NotSignedIn();
  void enter() => state = const SignedIn('d2');
}

void main() {
  final iPhone = TargetPlatformVariant.only(TargetPlatform.iOS);
  final both = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  late DateTime now;
  late FakeCallEngine engine;
  late FakeApi api;
  late _Auth auth;
  late StreamController<void> resumes;
  late ProviderContainer c;
  late List<DateTime> refusals;
  var passwords = 0;

  int posts() => api.requests.where((r) => '$r' == _post).length;

  Future<void> pass(WidgetTester t, Duration d) async {
    for (var left = d; left > Duration.zero;) {
      final step = left < const Duration(seconds: 1)
          ? left
          : const Duration(seconds: 1);
      now = now.add(step);
      await t.pump(step);
      left -= step;
    }
    await t.pump();
    await t.pump();
  }

  /// The app starts, on what an earlier run left in its settings.
  Future<void> start(WidgetTester t) async {
    final sp = await SharedPreferences.getInstance();
    engine = FakeCallEngine(registerAfter: Duration.zero);
    api = FakeApi({
      _post: (_) => {
        'authUsername': 'mock-202',
        'password': 'p${passwords++}',
        'domain': 'sip.demo-co.example',
        'outboundProxy': 'sips:edge.example.test:5061',
        'displayName': 'Ava Nguyen',
        'instanceId': 'urn:uuid:60000000-0000-4000-8000-000000000001',
        'expiresSeconds': 600,
      },
    });
    auth = _Auth();
    resumes = StreamController<void>.broadcast();
    c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        clockProvider.overrideWithValue(() => now),
        authProvider.overrideWith(() => auth),
        accessTokenProvider.overrideWith(_Token.new),
        callEngineProvider.overrideWithValue(engine),
        pushTokensProvider.overrideWithValue(null),
        micPermissionProvider.overrideWithValue(FakeMic()),
        appResumesProvider.overrideWithValue(resumes.stream),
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
    c.listen(notConnectedProvider, (_, _) {});
    c.listen(engineSessionProvider, (_, _) {});
    await pass(t, const Duration(milliseconds: 100));
  }

  /// The platform refuses the account now registered or tried.
  Future<void> refuse(WidgetTester t) async {
    engine.simulateRefused(RegistrationFailure.badCredentials);
    refusals.add(now);
    await pass(t, const Duration(milliseconds: 100));
  }

  Future<void> refuseWhatRegisters(WidgetTester t, Duration d) async {
    for (
      var left = d;
      left > Duration.zero;
      left -= const Duration(seconds: 1)
    ) {
      if (engine.registrationState == RegistrationState.ok) await refuse(t);
      await pass(t, const Duration(seconds: 1));
    }
  }

  int worst() => [
    for (final first in refusals)
      refusals
          .where(
            (r) =>
                !r.isBefore(first) &&
                r.difference(first) < SipRetry.refusalRest,
          )
          .length,
  ].reduce((a, b) => a > b ? a : b);

  void appGoes(WidgetTester t, List<AppLifecycleState> states) =>
      states.forEach(t.binding.handleAppLifecycleStateChanged);

  setUp(() {
    now = DateTime.utc(2026, 12, 23);
    refusals = [];
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('a refusal the engine met by itself, on a push, counts too', (
    t,
  ) async {
    addTearDown(() => appGoes(t, [AppLifecycleState.resumed]));
    await start(t);
    await refuseWhatRegisters(t, const Duration(seconds: 20));
    expect(refusals, hasLength(2));
    appGoes(t, [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    await pass(t, const Duration(minutes: 11));
    // A call's push: the engine tries the account it kept.
    await refuse(t);
    await pass(t, const Duration(seconds: 10));
    appGoes(t, [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    resumes.add(null);
    await refuseWhatRegisters(t, const Duration(minutes: 5));
    expect(worst(), 2, reason: '$refusals');
    c.dispose();
  }, variant: iPhone);

  testWidgets('one refusal told twice counts once', (t) async {
    await start(t);
    await refuse(t);
    // liblinphone sends a refused password twice.
    engine.simulateRefused(RegistrationFailure.badCredentials);
    await pass(t, const Duration(seconds: 6));
    expect(posts(), 2, reason: 'new credentials, as soon as after one');
    expect(engine.registrationState, RegistrationState.ok);
    c.dispose();
  }, variant: both);

  testWidgets('the app closed and opened again does not start the count anew', (
    t,
  ) async {
    await start(t);
    await refuseWhatRegisters(t, const Duration(seconds: 20));
    for (var i = 0; i < 4; i++) {
      c.dispose();
      await start(t);
      await refuseWhatRegisters(t, const Duration(seconds: 20));
    }
    expect(worst(), 2, reason: '$refusals');
    expect(c.read(notConnectedProvider), isTrue);
    await pass(t, const Duration(minutes: 10));
    expect(engine.registrationState, RegistrationState.ok);
    expect(c.read(notConnectedProvider), isFalse);
    c.dispose();
  }, variant: both);

  /// What an earlier run kept, with this one's first registration refused.
  Future<int> refusedAfter(WidgetTester t, List<String> kept) async {
    SharedPreferences.setMockInitialValues({sipRefusalsKey: kept});
    await start(t);
    await refuseWhatRegisters(t, const Duration(seconds: 20));
    c.dispose();
    return refusals.length;
  }

  String at(Duration ago) => '${now.subtract(ago).millisecondsSinceEpoch}';

  testWidgets("a kept refusal later than now doesn't count: the clock was set "
      'back', (t) async {
    final ahead = at(const Duration(hours: -5));
    expect(await refusedAfter(t, [ahead, ahead]), 2);
  }, variant: both);

  testWidgets("one that can't be read doesn't count, and the others do", (
    t,
  ) async {
    final late = at(const Duration(minutes: 1));
    expect(
      await refusedAfter(t, [
        late,
        '',
        '9' * 17,
        '-9223372036854775808',
        'x',
        late,
      ]),
      0,
    );
  }, variant: both);

  testWidgets('signed out and in again: one try at once, and no second', (
    t,
  ) async {
    await start(t);
    await refuseWhatRegisters(t, const Duration(seconds: 20));
    expect(refusals, hasLength(2));
    auth.leave();
    await pass(t, const Duration(seconds: 5));
    auth.enter();
    await refuseWhatRegisters(t, const Duration(minutes: 5));
    expect(refusals, hasLength(3));
    c.dispose();
  }, variant: both);
}
