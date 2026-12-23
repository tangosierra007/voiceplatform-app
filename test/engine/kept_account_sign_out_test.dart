// The SIP account the phone keeps for up to 7 days (Q356-1) and the ways a
// session ends: signed out, signed out but interrupted, a lost device key, a
// lost session, a device that was removed. An account left behind would make a
// signed-out phone ring, or register the last person's extension for the next.
// And the minimum version, below which the phone goes on registering.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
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
import 'package:voiceplatform_app/engine/kept_account.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

const _held = StoredSession(deviceId: 'device-a', refreshToken: 'refresh-a');
const _post = 'POST /devices/me/sip-credentials';

Map<String, Object?> _tokens(String n) => {
  'accessToken': 'access-$n',
  'accessExpiresAt': '2099-01-01T00:00:00.000Z',
  'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
  'refreshToken': 'refresh-$n',
};

Map<String, Object?> _credentials(String user) => {
  'authUsername': user,
  'password': 'not-a-real-password',
  'domain': 'demo-co.sip.example',
  'outboundProxy': 'sip:sip.example:5061;transport=tls',
  'displayName': 'Ava',
  'expiresSeconds': 600,
  'instanceId': 'urn:uuid:6f1c2b9e-3a4d-4e5f-8a9b-0c1d2e3f4a5b',
  'pushParam': 'voiceplatform-app',
};

Map<String, Object?> _config(String minimum) => {
  'platform': 'android',
  'minimumVersion': minimum,
  'recommendedVersion': minimum,
  'storeUrl': 'https://play.google.com/store/apps/details?id=x',
};

/// The phone's own storage of the account, which outlives a run of the app.
class _Phone {
  _Phone(this.now);
  final DateTime Function() now;

  /// Whose account is kept, and since when.
  String? kept = 'mock-old';
  late DateTime since = now().subtract(const Duration(days: 1));

  /// Nothing can be deleted.
  bool stuck = false;

  /// The platform refuses the kept account.
  bool refused = false;

  /// What was registered, in order: `kept <user>` or `fresh <user>`.
  final registers = <String>[];

  /// What was cleared, in order.
  final cleared = <String>[];

  void forget() => stuck ? throw StateError('storage') : kept = null;
}

/// Keeps a fresh account, and forgets it with `unregister()`, as the native
/// side does.
class _Engine extends FakeCallEngine {
  _Engine(this.phone) : super(registerAfter: Duration.zero);
  final _Phone phone;
  int unregisters = 0;

  @override
  Future<void> register(SipAccount account) {
    phone
      ..kept = account.authUsername
      ..since = phone.now()
      ..registers.add('fresh ${account.authUsername}');
    return super.register(account);
  }

  Future<void> registerKept(String user) {
    phone.registers.add('kept $user');
    if (phone.refused) {
      failNextRegistration(RegistrationFailure.forbidden, sipCode: 403);
    }
    return super.register(
      SipAccount(
        authUsername: user,
        password: 'not-a-real-password',
        domain: 'demo-co.sip.example',
        outboundProxy: 'sip:sip.example:5061;transport=tls',
        displayName: 'Ava',
        expiresSeconds: 600,
        instanceId: 'urn:uuid:6f1c2b9e-3a4d-4e5f-8a9b-0c1d2e3f4a5b',
      ),
    );
  }

  @override
  Future<void> unregister() async {
    unregisters++;
    await super.unregister();
    phone.forget();
  }
}

class _Kept implements KeptSipAccount {
  _Kept(this.engine);
  final _Engine engine;
  _Phone get phone => engine.phone;

  @override
  Future<DateTime?> issuedAt() async => phone.kept == null ? null : phone.since;

  @override
  Future<bool> register({PushParams? push}) async {
    final user = phone.kept;
    if (user == null) return false;
    await engine.registerKept(user);
    return true;
  }

  @override
  Future<void> wipe() async {
    phone.forget();
    phone.cleared.add('account');
  }
}

class _Store extends MemorySessionStore {
  _Store(this.phone) : super(_held);
  final _Phone phone;

  /// No answer: the app ends while it waits.
  bool hangs = false;

  @override
  Future<void> clear() async {
    if (hangs) await Completer<void>().future;
    phone.cleared.add('session');
    await super.clear();
  }
}

class _Keys extends FakeDeviceKeys {
  _Keys(this.phone);
  final _Phone phone;

  @override
  Future<void> delete() {
    phone.cleared.add('key');
    return super.delete();
  }
}

void main() {
  // The app looks at whether it is in front before it tries again.
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late _Phone phone;
  late _Store store;
  late _Keys keys;
  late MemoryPendingSignOutStore pending;
  late SharedPreferences sp;
  late FakeApi api;
  late StreamController<void> resumes;

  /// The engine of the run that is open.
  late _Engine engine;

  setUp(() async {
    now = DateTime.utc(2026, 12, 23, 9);
    phone = _Phone(() => now);
    store = _Store(phone);
    keys = _Keys(phone);
    pending = MemoryPendingSignOutStore();
    SharedPreferences.setMockInitialValues({micAskedAtSignInKey: true});
    sp = await SharedPreferences.getInstance();
    api = FakeApi({
      'POST /auth/refresh': (_) => _tokens('b'),
      'POST /auth/qr/complete': (_) => {
        ..._tokens('new'),
        'deviceId': 'device-b',
        'me': fx.me(status: 'available'),
      },
      'GET /config': (_) => _config('1.0.0'),
      _post: (_) => _credentials('mock-new'),
    });
  });

  int posts() => api.requests.where((r) => '$r' == _post).length;

  /// One run of the app on the same phone, in fake time.
  ProviderContainer open(FakeAsync async) {
    engine = _Engine(phone);
    resumes = StreamController<void>.broadcast();
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(pending),
        deviceKeysProvider.overrideWithValue(keys),
        // The others want the real disk, which fake time can't wait for.
        localDataWipersProvider.overrideWithValue([
          () async {
            await sp.clear();
            phone.cleared.add('settings');
          },
        ]),
        callEngineProvider.overrideWithValue(engine),
        keptSipAccountProvider.overrideWithValue(_Kept(engine)),
        pushTokensProvider.overrideWithValue(null),
        micPermissionProvider.overrideWithValue(FakeMic()),
        appResumesProvider.overrideWithValue(resumes.stream),
        clockProvider.overrideWithValue(() => now),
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
    c.read(engineSessionProvider);
    c.read(authProvider);
    async.elapse(const Duration(milliseconds: 100));
    return c;
  }

  /// The app's process goes, whatever it was doing.
  void end(FakeAsync async, ProviderContainer c) {
    c.dispose();
    async.flushMicrotasks();
  }

  AuthController auth(ProviderContainer c) => c.read(authProvider.notifier);

  void resume(FakeAsync async) {
    resumes.add(null);
    async.elapse(const Duration(milliseconds: 100));
  }

  group('a sign-out', () {
    test('takes the kept account first, before the session', () {
      fakeAsync((async) {
        final c = open(async);
        expect(phone.registers, ['kept mock-old']);
        expect(posts(), 0);

        String? keptWhenItReturned = 'not yet';
        unawaited(
          auth(c).signOut().then((_) => keptWhenItReturned = phone.kept),
        );
        async.elapse(const Duration(milliseconds: 100));
        expect(keptWhenItReturned, isNull);
        expect(phone.cleared, ['account', 'session', 'key', 'settings']);
        expect(engine.unregisters, 1);
        end(async, c);
      });
    });

    test('that was cut short is finished at the next start, which registers '
        'nothing', () {
      fakeAsync((async) {
        final c = open(async);
        phone.stuck = true;
        store.hangs = true;
        unawaited(auth(c).signOut());
        async.elapse(const Duration(seconds: 1));
        expect(store.session, isNotNull);
        end(async, c);

        phone
          ..stuck = false
          ..registers.clear();
        store.hangs = false;
        expect(phone.kept, 'mock-old');
        final next = open(async);
        expect(next.read(authProvider), isA<NotSignedIn>());
        expect(phone.kept, isNull);
        expect(store.session, isNull);
        expect(phone.registers, isEmpty);
        expect(posts(), 0);
        end(async, next);
      });
    });

    test('that could not take the kept account tries again, also at the next '
        'start', () {
      fakeAsync((async) {
        final c = open(async);
        phone.stuck = true;
        unawaited(auth(c).signOut());
        async.elapse(const Duration(milliseconds: 100));
        expect(c.read(authProvider), isA<NotSignedIn>());
        expect(store.session, isNull);
        expect(sp.getString(signingOutKey), 'device-a');

        phone.stuck = false;
        async.elapse(const Duration(seconds: 1));
        expect(phone.kept, isNull);
        expect(sp.containsKey(signingOutKey), isFalse);
        end(async, c);

        // The same, and the app ends before it can.
        phone.kept = 'mock-old';
        store.session = _held;
        final again = open(async);
        phone.stuck = true;
        unawaited(auth(again).signOut());
        async.elapse(const Duration(milliseconds: 100));
        end(async, again);
        phone
          ..stuck = false
          ..registers.clear();
        final next = open(async);
        expect(next.read(authProvider), isA<NotSignedIn>());
        expect(phone.kept, isNull);
        expect(phone.registers, isEmpty);
        end(async, next);
      });
    });

    test('while new credentials are on their way: they are not used, nor '
        'kept', () {
      fakeAsync((async) {
        phone.kept = null;
        final answer = Completer<Object?>();
        api.routes[_post] = (_) => answer.future;
        final c = open(async);
        expect(posts(), 1);

        // They come between the wipe of the account and the end of the
        // sign-out, when the app still counts as signed in.
        store.hangs = true;
        unawaited(auth(c).signOut());
        async.elapse(const Duration(seconds: 1));
        expect(phone.cleared, ['account']);
        expect(c.read(authProvider), isA<SignedIn>());
        answer.complete(_credentials('mock-late'));
        async.elapse(const Duration(seconds: 1));
        expect(phone.registers, isEmpty);
        expect(phone.kept, isNull);

        // Nor does opening the app just then ask for others.
        resume(async);
        expect(posts(), 1);

        async.elapse(signOutStepLimit);
        expect(c.read(authProvider), isA<NotSignedIn>());
        expect(phone.registers, isEmpty);
        expect(phone.kept, isNull);
        end(async, c);
      });
    });
  });

  test("a new sign-in never registers with the last person's account, though "
      'nothing could delete it', () {
    fakeAsync((async) {
      final c = open(async);
      phone.stuck = true;
      unawaited(auth(c).signOut());
      async.elapse(const Duration(seconds: 1));
      expect(phone.kept, 'mock-old');
      phone.registers.clear();

      // Not even when the first request for its own fails.
      api.routes[_post] = (_) => throw StateError('no network');
      unawaited(auth(c).completeWithQr('q'));
      async.elapse(const Duration(seconds: 1));
      expect(c.read(authProvider), isA<SignedIn>());
      expect(posts(), 1);
      expect(phone.registers, isEmpty);

      api.routes[_post] = (_) => _credentials('mock-new');
      resume(async);
      expect(phone.registers, ['fresh mock-new']);
      expect(phone.kept, 'mock-new');
      end(async, c);

      // From then on the kept account is this sign-in's.
      phone.registers.clear();
      final next = open(async);
      expect(phone.registers, ['kept mock-new']);
      end(async, next);
    });
  });

  group('a device key that is missing', () {
    test('keeps the account for its minute, and takes it at the end', () {
      fakeAsync((async) {
        keys.signError = PlatformException(code: 'no_key');
        final c = open(async);
        async.elapse(const Duration(seconds: 30));
        expect(c.read(authProvider), isA<SignedIn>());
        expect(phone.kept, 'mock-old');
        expect(engine.unregisters, 0);

        async.elapse(const Duration(seconds: 40));
        expect(c.read(authProvider), isA<NotSignedIn>());
        expect(phone.kept, isNull);
        expect(phone.registers, isEmpty);
        end(async, c);
      });
    });

    test('and back within it: registers with the kept account', () {
      fakeAsync((async) {
        keys.signError = PlatformException(code: 'no_key');
        final c = open(async);
        async.elapse(const Duration(seconds: 30));
        keys.signError = null;
        async.elapse(const Duration(seconds: 40));
        expect(c.read(authProvider), isA<SignedIn>());
        expect(phone.registers, ['kept mock-old']);
        expect(posts(), 0);
        end(async, c);
      });
    });
  });

  test('a stored session that has gone takes the kept account with it', () {
    fakeAsync((async) {
      final c = open(async);
      store.session = null;
      unawaited(auth(c).refresh());
      async.elapse(sessionComesBack + const Duration(milliseconds: 100));
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(phone.kept, isNull);
      expect(engine.unregisters, 1);
      end(async, c);
    });
  });

  // Found by the independent review: signing out stops the engine, and that
  // ends every call.
  group('with a call up', () {
    for (final (what, lose) in <(String, void Function())>[
      (
        'a device key',
        () => keys.signError = PlatformException(code: 'no_key'),
      ),
      ('a stored session', () => store.session = null),
    ]) {
      test('$what that has gone waits for the end of the call', () {
        fakeAsync((async) {
          final c = open(async);
          final id = engine.simulateIncoming(remoteNumber: '0491570156');
          unawaited(engine.answer(id));
          async.elapse(const Duration(milliseconds: 100));
          expect(engine.activeCalls.single.state, CallState.connected);

          lose();
          unawaited(auth(c).refresh());
          async.elapse(const Duration(minutes: 5));
          expect(engine.activeCalls, hasLength(1), reason: 'the call was cut');
          expect(c.read(authProvider), isA<SignedIn>());

          engine.remoteHangup(id);
          async.elapse(keyMissingFor + const Duration(seconds: 10));
          expect(c.read(authProvider), isA<NotSignedIn>());
          expect(phone.kept, isNull);
          end(async, c);
        });
      });
    }
  });

  test('a device that was removed: its kept account is refused, the platform '
      'says why, and nothing is asked again', () {
    fakeAsync((async) {
      var refreshes = 0;
      api.routes['POST /auth/refresh'] = (_) => ++refreshes == 1
          ? _tokens('b')
          : (
              401,
              {
                'error': 'device_revoked',
                'message': 'This phone was signed out',
                'support': fx.support,
              },
            );
      api.routes[_post] = (_) =>
          (401, {'error': 'unauthorised', 'message': 'Sign in again'});
      phone.refused = true;
      final c = open(async);
      async.elapse(const Duration(seconds: 5));
      expect(c.read(authProvider), isA<SignedOutRemotely>());
      expect(phone.registers, ['kept mock-old']);
      expect(phone.kept, isNull);
      expect(posts(), 1);
      expect(refreshes, 2);
      end(async, c);
    });
  });

  group('below the minimum version the phone goes on registering', () {
    setUp(() {
      api.routes['GET /me'] = (_) => (426, _config('2.0.0'));
      api.routes['GET /config'] = (_) => _config('2.0.0');
      api.routes[_post] = (_) => (426, _config('2.0.0'));
    });

    test('with the kept account at a start', () {
      fakeAsync((async) {
        final c = open(async);
        unawaited(c.read(appConfigProvider.notifier).check());
        async.elapse(const Duration(milliseconds: 100));
        expect(c.read(updateRequiredProvider), isNotNull);
        expect(phone.registers, ['kept mock-old']);
        expect(engine.registrationState, RegistrationState.ok);
        expect(phone.kept, 'mock-old');
        expect(engine.unregisters, 0);
        end(async, c);
      });
    });

    // A start has no registration to keep, so it asks, as main does at every
    // start. The platform refuses, and only a push registers the phone.
    test('but an account that is 7 days old at a start is asked for, and '
        'refused', () {
      fakeAsync((async) {
        phone.since = now.subtract(keptAccountMaxAge);
        final c = open(async);
        unawaited(c.read(appConfigProvider.notifier).check());
        async.elapse(const Duration(milliseconds: 100));
        expect(c.read(updateRequiredProvider), isNotNull);
        expect(posts(), 1);
        expect(phone.registers, isEmpty);
        expect(phone.kept, 'mock-old');
        end(async, c);
      });
    });

    test('and the account turns 7 days old: no other is asked for until the '
        'minimum is lowered', () {
      fakeAsync((async) {
        final c = open(async);
        unawaited(c.read(appConfigProvider.notifier).check());
        async.elapse(const Duration(milliseconds: 100));
        now = now.add(keptAccountMaxAge);
        resume(async);
        expect(c.read(updateRequiredProvider), isNotNull);
        expect(posts(), 0);
        expect(engine.registrationState, RegistrationState.ok);

        api.routes['GET /config'] = (_) => _config('1.0.0');
        api.routes[_post] = (_) => _credentials('mock-new');
        // The first look lifts the update screen, the next one sees the age.
        resume(async);
        expect(c.read(updateRequiredProvider), isNull);
        resume(async);
        expect(posts(), 1);
        expect(phone.registers, ['kept mock-old', 'fresh mock-new']);
        end(async, c);
      });
    });
  });
}
