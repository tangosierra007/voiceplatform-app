// The app gets SIP credentials by itself, and seldom enough: a refused sign-in
// counts against the network's address, which a whole office may share.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/engine/kept_account.dart';
import 'package:voiceplatform_app/engine/sip_retry.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

const _post = 'POST /devices/me/sip-credentials';

class _Token extends AccessTokenNotifier {
  _Token(this.first);
  final String? first;
  @override
  String? build() => first;
}

/// The SIP account the engine keeps for 7 days (#79).
class _Kept implements KeptSipAccount {
  _Kept(this.engine, this.issued);
  final FakeCallEngine engine;
  DateTime issued;
  int registers = 0;

  @override
  Future<DateTime?> issuedAt() async => issued;

  @override
  Future<bool> register({PushParams? push}) async {
    registers++;
    await engine.register(_account('kept'));
    return true;
  }

  @override
  Future<void> wipe() async {}
}

SipAccount _account(String password) => SipAccount(
  authUsername: 'mock-202',
  password: password,
  domain: 'sip.demo-co.example',
  outboundProxy: 'sips:edge.example.test:5061',
  displayName: 'Ava Nguyen',
  expiresSeconds: 600,
  instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
);

/// Its register() returns when the test says so: the platform's answer can come
/// first.
class _Engine extends FakeCallEngine {
  _Engine() : super(registerAfter: Duration.zero);
  Completer<void>? returns;

  @override
  Future<void> register(SipAccount account) async {
    await super.register(account);
    await returns?.future;
  }
}

class _PushToken implements PushTokenSource {
  @override
  Future<String?> currentToken() async => 'token';
  @override
  Stream<String> get tokenRefresh => const Stream.empty();
}

class _Auth extends ScriptedAuth {
  _Auth(this.works) : super(const SignedIn('d1'));
  bool works;
  int refreshes = 0;

  @override
  Future<bool> refresh() async {
    refreshes++;
    if (works) ref.read(accessTokenProvider.notifier).set('t');
    return works;
  }

  void leave() => state = const NotSignedIn();
}

final bothPhones = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void main() {
  group('SipRetry', () {
    late DateTime now;
    late SipRetry r;
    setUp(() {
      now = DateTime.utc(2026, 12, 23);
      r = SipRetry(() => now);
    });

    test('a fetch that fails waits longer each time, up to 2 minutes', () {
      for (final s in [10, 30, 60, 120, 120, 120]) {
        r.failed();
        expect(r.mayTry, isTrue);
        expect(r.next.inMilliseconds, inInclusiveRange(s * 800, s * 1200));
      }
      r.worked();
      r.failed();
      expect(r.next.inSeconds, lessThanOrEqualTo(12));
    });

    test('refused once: soon. Twice: not until 10 minutes after the first', () {
      r.refused();
      expect(r.mayTry, isTrue);
      expect(r.next, SipRetry.afterRefusal);
      now = now.add(const Duration(minutes: 1));
      r.worked();
      r.refused();
      expect(r.mayTry, isFalse);
      expect(r.next, const Duration(minutes: 9));
      now = now.add(const Duration(minutes: 8, seconds: 59));
      expect(r.mayTry, isFalse);
      now = now.add(const Duration(seconds: 1));
      expect(r.mayTry, isTrue);
    });

    test("a clock set back doesn't hold the phone for hours", () {
      r
        ..refused()
        ..refused();
      now = now.subtract(const Duration(hours: 5));
      expect(r.mayTry, isTrue);
    });
  });

  group('the app', () {
    late _Engine engine;
    late FakeApi api;
    late _Auth auth;
    _Kept? keptAccount;
    late StreamController<void> resumes;
    late ProviderContainer c;
    late DateTime now;
    var passwords = 0;

    int posts() => api.requests.where((r) => '$r' == _post).length;

    Object? credentials() => {
      'authUsername': 'mock-202',
      'password': 'p${passwords++}',
      'domain': 'sip.demo-co.example',
      'outboundProxy': 'sips:edge.example.test:5061',
      'displayName': 'Ava Nguyen',
      'instanceId': 'urn:uuid:60000000-0000-4000-8000-000000000001',
      'expiresSeconds': 600,
      'pushProvider': 'fcm',
      'pushParam': 'voiceplatform-app',
    };

    /// The app's clock goes with the test's.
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

    Future<void> start(
      WidgetTester t, {
      Object? Function()? answer,
      bool token = true,
      bool kept = false,
      void Function()? first,
      Object? Function(SeenRequest)? pushToken,
    }) async {
      now = DateTime.utc(2026, 12, 23);
      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      engine = _Engine();
      first?.call();
      keptAccount = kept
          ? _Kept(engine, now.subtract(const Duration(days: 1)))
          : null;
      api = FakeApi({
        _post: (_) => (answer ?? credentials)(),
        'PUT /devices/me/push-token': ?pushToken,
      });
      auth = _Auth(token);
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
          accessTokenProvider.overrideWith(() => _Token(token ? 't' : null)),
          callEngineProvider.overrideWithValue(engine),
          pushTokensProvider.overrideWithValue(
            pushToken == null
                ? null
                : VpPushTokens(engine: engine, source: _PushToken()),
          ),
          keptSipAccountProvider.overrideWithValue(keptAccount),
          micPermissionProvider.overrideWithValue(FakeMic()),
          appResumesProvider.overrideWithValue(resumes.stream),
          dioProvider.overrideWith(
            (ref) =>
                buildDio(
                    const ApiConfig(
                      baseUrl: 'http://127.0.0.1:9/app/v1',
                      platform: 'android',
                      appVersion: '1.0.0',
                    ),
                    accessToken: () => 't',
                  )
                  ..httpClientAdapter = api,
          ),
        ],
      );
      addTearDown(c.dispose);
      addTearDown(engine.dispose);
      c.listen(notConnectedProvider, (_, _) {});
      c.listen(engineSessionProvider, (_, _) {});
      await pass(t, const Duration(milliseconds: 100));
    }

    testWidgets('credentials that cannot be fetched: "Not connected" after 5 s, '
        'and the app tries by itself until it registers', (t) async {
      var down = true;
      await start(t, answer: () => down ? (503, {}) : credentials());
      expect(posts(), 1);
      await pass(t, const Duration(seconds: 4));
      expect(c.read(notConnectedProvider), isFalse);
      await pass(t, const Duration(seconds: 2));
      expect(c.read(notConnectedProvider), isTrue);
      await pass(t, const Duration(seconds: 60));
      expect(posts(), 3, reason: 'after about 10 s, then 30 s more');
      expect(c.read(notConnectedProvider), isTrue);
      down = false;
      await pass(t, const Duration(seconds: 75));
      expect(engine.registrationState, RegistrationState.ok);
      expect(c.read(notConnectedProvider), isFalse);
      final done = posts();
      await pass(t, const Duration(minutes: 30));
      expect(posts(), done, reason: 'each one makes a new password');
    });

    testWidgets('no access token: the same', (t) async {
      await start(t, token: false);
      expect(auth.refreshes, 1);
      await pass(t, const Duration(seconds: 6));
      expect(c.read(notConnectedProvider), isTrue);
      expect(posts(), 0);
      auth.works = true;
      await pass(t, const Duration(seconds: 10));
      expect(auth.refreshes, 2);
      expect(engine.registrationState, RegistrationState.ok);
      expect(c.read(notConnectedProvider), isFalse);
    });

    testWidgets('nothing is tried in the background, and the return to the '
        'front tries at once', (t) async {
      addTearDown(
        () =>
            t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );
      await start(t, answer: () => (503, {}));
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await pass(t, const Duration(minutes: 10));
      expect(posts(), 1);
      for (final s in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      resumes.add(null);
      await pass(t, const Duration(seconds: 1));
      expect(posts(), 2);
      // With its timers.
      c.dispose();
    });

    testWidgets('signed out, it stops', (t) async {
      await start(t, answer: () => (503, {}));
      await pass(t, const Duration(seconds: 6));
      expect(c.read(notConnectedProvider), isTrue);
      auth.leave();
      await pass(t, const Duration(minutes: 10));
      expect(posts(), 1);
      expect(c.read(notConnectedProvider), isFalse);
    });

    testWidgets('an engine that goes on sending the refused account: one '
        'refusal, and one new account', (t) async {
      await start(t);
      for (var i = 0; i < 4; i++) {
        engine.simulateRefused(RegistrationFailure.badCredentials);
        await pass(t, const Duration(seconds: 1));
      }
      expect(posts(), 1);
      await pass(t, const Duration(seconds: 2));
      expect(posts(), 2);
      expect(engine.registrationState, RegistrationState.ok);
      // Had each counted, this one would wait 10 minutes.
      engine.simulateRefused(RegistrationFailure.badCredentials);
      await pass(t, const Duration(minutes: 11));
      expect(posts(), 3);
      expect(engine.registrationState, RegistrationState.ok);
    });

    testWidgets('an engine that gets the refused account through by itself '
        'keeps it', (t) async {
      await start(t);
      engine.simulateRefused(RegistrationFailure.forbidden);
      await pass(t, const Duration(seconds: 2));
      // Its own next try, with the same account.
      await engine.register(_account('p0'));
      await pass(t, const Duration(minutes: 20));
      resumes.add(null);
      await pass(t, const Duration(minutes: 1));
      expect(posts(), 1);
      expect(c.read(notConnectedProvider), isFalse);
      // The next refusal still gets new credentials.
      engine.simulateRefused(RegistrationFailure.forbidden);
      await pass(t, const Duration(seconds: 6));
      expect(posts(), 2);
    });

    testWidgets('refused with a call up: new credentials once it has ended', (
      t,
    ) async {
      await start(t);
      final id = engine.simulateIncoming(remoteNumber: '+61491570737');
      engine.simulateRefused(RegistrationFailure.forbidden);
      await pass(t, const Duration(minutes: 1));
      expect(posts(), 1);
      engine.remoteHangup(id);
      await pass(t, const Duration(seconds: 6));
      expect(posts(), 2);
      expect(engine.registrationState, RegistrationState.ok);
    }, variant: bothPhones);

    testWidgets('refused with a call up: opening the app again in the call '
        'waits for its end too', (t) async {
      await start(t);
      final id = engine.simulateIncoming(remoteNumber: '+61491570737');
      engine.simulateRefused(RegistrationFailure.forbidden);
      resumes.add(null);
      await pass(t, const Duration(seconds: 1));
      expect(posts(), 1);
      engine.remoteHangup(id);
      await pass(t, const Duration(seconds: 6));
      expect(posts(), 2);
      expect(engine.registrationState, RegistrationState.ok);
    }, variant: bothPhones);

    testWidgets('iPhone, refused with a call up: a minimum version taken back '
        'in the call waits for its end too', (t) async {
      await start(t);
      final id = engine.simulateIncoming(remoteNumber: '+61491570737');
      await pass(t, const Duration(seconds: 1));
      final required = c.read(updateRequiredProvider.notifier);
      required.set(configWithMinimum('9.0.0'));
      await pass(t, const Duration(seconds: 1));
      engine.simulateRefused(RegistrationFailure.forbidden);
      await pass(t, const Duration(seconds: 1));
      required.set(null);
      await pass(t, const Duration(seconds: 30));
      expect(posts(), 1);
      expect(engine.activeCalls, hasLength(1));
      engine.remoteHangup(id);
      await pass(t, const Duration(seconds: 6));
      expect(posts(), 2);
      expect(engine.registrationState, RegistrationState.ok);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('below the minimum version it asks for nothing by itself', (
      t,
    ) async {
      await start(t, answer: () => (503, {}));
      c
          .read(updateRequiredProvider.notifier)
          .set(configWithMinimum('9.0.0'));
      await pass(t, const Duration(minutes: 10));
      expect(posts(), 1);
    });

    testWidgets('and once the minimum is taken back, with the app open, it '
        'does', (t) async {
      var down = true;
      await start(t, answer: () => down ? (503, {}) : credentials());
      final update = c.read(updateRequiredProvider.notifier)
        ..set(configWithMinimum('9.0.0'));
      await pass(t, const Duration(minutes: 1));
      down = false;
      update.set(null);
      await pass(t, const Duration(seconds: 15));
      expect(engine.registrationState, RegistrationState.ok);
      expect(c.read(notConnectedProvider), isFalse);
    }, variant: bothPhones);

    testWidgets('the kept account refused: new credentials at once, and it is '
        'the first of the two refusals in 10 minutes', (t) async {
      await start(t, kept: true);
      expect(posts(), 0);
      expect(engine.registrationState, RegistrationState.ok);
      engine.simulateRefused(RegistrationFailure.badCredentials);
      await pass(t, const Duration(seconds: 1));
      expect(posts(), 1);
      expect(engine.registrationState, RegistrationState.ok);

      engine.simulateRefused(RegistrationFailure.badCredentials);
      for (var i = 0; i < 9; i++) {
        resumes.add(null);
        c.read(registerNowProvider)();
        await pass(t, const Duration(minutes: 1));
      }
      expect(posts(), 1);
      expect(c.read(notConnectedProvider), isTrue);
      await pass(t, const Duration(minutes: 1));
      expect(posts(), 2);
      expect(engine.registrationState, RegistrationState.ok);
      // The engine keeps the last account it was given, the refused one: that
      // one is never tried again.
      expect(keptAccount!.registers, 1);
    });

    testWidgets('the kept account refused on a push, before the app had its '
        'turn: new credentials, never that account again', (t) async {
      await start(t, kept: true, token: false);
      engine.simulateRefused(RegistrationFailure.badCredentials);
      auth.works = true;
      resumes.add(null);
      await pass(t, const Duration(seconds: 30));
      expect(keptAccount!.registers, 0);
      expect(posts(), 1);
      expect(engine.registrationState, RegistrationState.ok);
    });

    testWidgets('the kept account refused on a push, and then taken after all: '
        'it is used', (t) async {
      await start(t, kept: true, token: false);
      engine.simulateRefused(RegistrationFailure.badCredentials);
      await pass(t, const Duration(seconds: 1));
      // The engine again, by itself.
      await engine.start();
      await engine.register(_account('kept'));
      auth.works = true;
      resumes.add(null);
      await pass(t, const Duration(seconds: 30));
      expect(keptAccount!.registers, 1);
      expect(posts(), 0);
    });

    testWidgets('the kept account refused with a call up: new credentials once '
        'it has ended', (t) async {
      await start(t, kept: true);
      final id = engine.simulateIncoming(remoteNumber: '+61491570737');
      engine.simulateRefused(RegistrationFailure.badCredentials);
      resumes.add(null);
      await pass(t, const Duration(minutes: 1));
      expect(posts(), 0);
      engine.remoteHangup(id);
      await pass(t, const Duration(seconds: 6));
      expect(posts(), 1);
      expect(engine.registrationState, RegistrationState.ok);
      expect(keptAccount!.registers, 1);
    }, variant: bothPhones);

    // Found by the independent review.
    testWidgets('the kept account refused while its push token is still on the '
        'way to the platform, and then a call: that is waited for too', (
      t,
    ) async {
      final sent = Completer<void>();
      await start(t, kept: true, pushToken: (_) => sent.future);
      engine.simulateRefused(RegistrationFailure.badCredentials);
      await pass(t, const Duration(milliseconds: 100));
      expect(posts(), 0);
      final id = engine.simulateIncoming(remoteNumber: '+61491570737');
      sent.complete();
      await pass(t, const Duration(minutes: 1));
      expect(posts(), 0);
      engine.remoteHangup(id);
      await pass(t, const Duration(seconds: 6));
      expect(posts(), 1);
      expect(engine.registrationState, RegistrationState.ok);
      expect(keptAccount!.registers, 1);
    });

    testWidgets('new credentials refused while the push token is still on its '
        'way to the platform: others after it', (t) async {
      final sent = Completer<void>();
      await start(t, pushToken: (_) => sent.future);
      expect(posts(), 1);
      engine.simulateRefused(RegistrationFailure.badCredentials);
      await pass(t, const Duration(seconds: 10));
      sent.complete();
      await pass(t, const Duration(seconds: 6));
      expect(posts(), 2);
      expect(engine.registrationState, RegistrationState.ok);
    });

    // The answer can overtake register()'s own return.
    for (final kept in [false, true]) {
      final which = kept ? 'the kept account' : 'new credentials';
      testWidgets('$which refused before register() returns: others by itself, '
          'and it counts', (t) async {
        final returns = Completer<void>();
        await start(
          t,
          kept: kept,
          first: () => engine
            ..returns = returns
            ..failNextRegistration(RegistrationFailure.badCredentials),
        );
        expect(engine.registrationState, RegistrationState.failed);
        final before = posts();
        expect(before, kept ? 0 : 1);
        // The engine sends it once more by itself: that is the same refusal.
        engine.simulateRefused(RegistrationFailure.badCredentials);
        await pass(t, const Duration(seconds: 1));
        engine.returns = null;
        returns.complete();
        await pass(t, const Duration(seconds: 6));
        expect(posts(), before + 1);
        expect(engine.registrationState, RegistrationState.ok);
        expect(c.read(notConnectedProvider), isFalse);

        // The second in 10 minutes: now it waits.
        engine.simulateRefused(RegistrationFailure.badCredentials);
        await pass(t, const Duration(minutes: 9));
        expect(posts(), before + 1);
        expect(c.read(notConnectedProvider), isTrue);
        await pass(t, const Duration(minutes: 1));
        expect(posts(), before + 2);
        expect(engine.registrationState, RegistrationState.ok);
        expect(keptAccount?.registers ?? 0, kept ? 1 : 0);
      });

      testWidgets('$which refused before register() returns, and signed out '
          'meanwhile: nothing more is asked for', (t) async {
        final returns = Completer<void>();
        await start(
          t,
          kept: kept,
          first: () => engine
            ..returns = returns
            ..failNextRegistration(RegistrationFailure.badCredentials),
        );
        final before = posts();
        auth.leave();
        await pass(t, const Duration(seconds: 1));
        returns.complete();
        await pass(t, const Duration(minutes: 11));
        expect(posts(), before);
        expect(engine.registrationState, isNot(RegistrationState.ok));
        expect(c.read(notConnectedProvider), isFalse);
      });
    }

    testWidgets('new credentials refused before register() returns: the engine '
        'keeps them, and they never go out again', (t) async {
      final returns = Completer<void>();
      await start(
        t,
        kept: true,
        first: () => engine
          ..returns = returns
          ..failNextRegistration(RegistrationFailure.badCredentials),
      );
      // The one it had is refused, and the new one too.
      engine.failNextRegistration(RegistrationFailure.badCredentials);
      final second = engine.returns = Completer<void>();
      returns.complete();
      await pass(t, const Duration(seconds: 1));
      expect(posts(), 1);
      expect(engine.registrationState, RegistrationState.failed);
      keptAccount!.issued = now;
      engine.returns = null;
      second.complete();
      await pass(t, const Duration(minutes: 11));
      expect(keptAccount!.registers, 1);
      expect(posts(), 2);
      expect(engine.registrationState, RegistrationState.ok);
    });

    testWidgets('new credentials refused twice, each time before register() '
        'returns: the app waits', (t) async {
      await start(
        t,
        first: () => engine
          ..returns = Completer<void>()
          ..failNextRegistration(RegistrationFailure.forbidden),
      );
      final first = engine.returns!;
      engine.returns = Completer<void>();
      first.complete();
      await pass(t, const Duration(seconds: 1));
      engine.failNextRegistration(RegistrationFailure.forbidden);
      await pass(t, const Duration(seconds: 6));
      expect(posts(), 2);
      engine.returns!.complete();
      engine.returns = null;
      await pass(t, const Duration(minutes: 9));
      expect(posts(), 2);
      expect(c.read(notConnectedProvider), isTrue);
      await pass(t, const Duration(minutes: 1));
      expect(posts(), 3);
      expect(engine.registrationState, RegistrationState.ok);
    });

    testWidgets('a tap on "Not connected" tries at once, and not after two '
        'refusals or under a call', (t) async {
      var down = true;
      await start(t, answer: () => down ? (503, {}) : credentials());
      down = false;
      c.read(registerNowProvider)();
      await pass(t, const Duration(seconds: 1));
      expect(posts(), 2);
      expect(engine.registrationState, RegistrationState.ok);

      engine.simulateRefused(RegistrationFailure.forbidden);
      final id = engine.simulateIncoming(remoteNumber: '+61491570737');
      c.read(registerNowProvider)();
      await pass(t, const Duration(seconds: 1));
      expect(posts(), 2);
      engine.remoteHangup(id);
      c.read(registerNowProvider)();
      await pass(t, const Duration(seconds: 1));
      expect(posts(), 3);

      engine.simulateRefused(RegistrationFailure.forbidden);
      for (var i = 0; i < 5; i++) {
        c.read(registerNowProvider)();
        await pass(t, const Duration(minutes: 1));
      }
      expect(posts(), 3);
      c.dispose();
    });

    testWidgets('an account the platform goes on refusing: at most two new '
        'ones in 10 minutes, however often the app is opened', (t) async {
      await start(t);
      final refusals = <DateTime>[];
      var shown = false;
      // One new registration, refused, and the app opened every 15 s.
      for (var i = 0; i < 4 * 60; i++) {
        if (engine.registrationState == RegistrationState.ok) {
          engine.simulateRefused(RegistrationFailure.forbidden);
          refusals.add(now);
        }
        resumes.add(null);
        await pass(t, const Duration(seconds: 15));
        shown |= c.read(notConnectedProvider);
      }
      expect(refusals.length, greaterThan(3), reason: 'it goes on trying');
      for (final first in refusals) {
        final window = refusals.where(
          (r) =>
              !r.isBefore(first) &&
              r.difference(first) < const Duration(minutes: 10),
        );
        expect(window.length, lessThanOrEqualTo(2), reason: '$refusals');
      }
      expect(shown, isTrue);
      c.dispose();
    });
  });
}
