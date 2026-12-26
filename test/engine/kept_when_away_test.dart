// The platform's API gives no answer (offline, DNS, TLS, a timeout, a 5xx) while
// the SIP edge may work: the phone registers once with the account it keeps, so
// that calls ring and go out, and gets a new password once the API is back. Never
// when the platform did answer, and never twice with a password that is refused:
// the edge bans an address for those, and everyone behind it with it.
import 'dart:async';
import 'dart:io';

import 'package:call_engine/call_engine.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/first_run.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/engine/kept_account.dart';
import 'package:voiceplatform_app/engine/kept_use.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

const _refresh = 'POST /auth/refresh';
const _post = 'POST /devices/me/sip-credentials';

SipAccount _account(String password) => SipAccount(
  authUsername: 'mock-202',
  password: password,
  domain: 'sip.demo-co.example',
  outboundProxy: 'sips:edge.example.test:5061',
  displayName: 'Ava Nguyen',
  instanceId: 'urn:uuid:d1',
  expiresSeconds: 600,
);

/// What outlives a run of the app: the account the native side keeps, and the
/// platform's edge.
class _World {
  String? kept = 'p1';
  String keptDevice = 'd1';
  DateTime issued = DateTime.utc(2026, 12, 27);

  /// The password the edge takes.
  String good = 'p1';

  /// Every REGISTER with a password, in order.
  final sent = <String>[];
  int refused = 0;
}

class _Phone extends FakeCallEngine {
  _Phone(this.world, {super.registerAfter = Duration.zero});
  final _World world;

  @override
  Future<void> register(SipAccount account) async {
    world.kept = account.password;
    await _send(account);
  }

  Future<void> _send(SipAccount account) {
    world.sent.add(account.password);
    if (account.password != world.good) {
      world.refused++;
      failNextRegistration(RegistrationFailure.forbidden, sipCode: 403);
    }
    return super.register(account);
  }

  /// The native side's own: a push wake, or what the app asks for here.
  Future<bool> registerKept([String? device]) async {
    final p = world.kept;
    if (p == null || (device != null && device != world.keptDevice)) {
      return false;
    }
    if (registrationState == RegistrationState.ok) return true;
    await _send(_account(p));
    return true;
  }

  CallState? latestState(String id) =>
      activeCalls.where((c) => c.id == id).firstOrNull?.state;

  @override
  Future<void> unregister() {
    world.kept = null;
    return super.unregister();
  }
}

class _Kept implements KeptSipAccount {
  _Kept(this.phone);
  final _Phone phone;
  @override
  Future<DateTime?> issuedAt() async =>
      phone.world.kept == null ? null : phone.world.issued;
  @override
  Future<bool> register({PushParams? push}) => phone.registerKept();
  @override
  Future<void> wipe() async => phone.world.kept = null;
}

Never _io(Object cause, [DioExceptionType? type]) => throw DioException(
  requestOptions: RequestOptions(),
  type: type ?? DioExceptionType.connectionError,
  error: cause,
);

/// No answer from the platform.
final _silences = <String, Object? Function()>{
  'offline': () => _io(const SocketException('Network is unreachable')),
  'no DNS': () => _io(const SocketException('Failed host lookup')),
  'TLS': () => _io(const HandshakeException('x'), DioExceptionType.unknown),
  'a timeout': () => _io('', DioExceptionType.receiveTimeout),
  '502 of the proxy': () => (502, 'Bad gateway'),
  '503': () => (503, {'error': 'unavailable', 'message': 'x'}),
};

/// The platform, or something on the way, did answer.
final _answers = <String, Object? Function()>{
  'device revoked (signed out elsewhere, a token used twice)': () =>
      (401, {'error': 'device_revoked', 'message': 'Signed out'}),
  'the session is over': () =>
      (401, {'error': 'refresh_invalid', 'message': 'Sign in again'}),
  'the licence is refused': () =>
      (403, {'error': 'licence_basic', 'message': 'x', 'extension': '203'}),
  'the account is closed': () =>
      (403, {'error': 'account_disabled', 'message': 'x'}),
  '403 of a firewall': () => (403, '<html>'),
  'too many requests': () => (429, {'error': 'rate_limited', 'message': 'x'}),
};

void main() {
  late _World world;
  late MemorySessionStore store;
  late MemoryPendingSignOutStore signOuts;
  late SharedPreferences sp;
  late FakeApi api;
  late DateTime time;
  late bool pushed;
  late bool background;

  /// What `/auth/refresh` and the request for credentials say; null: they work.
  Object? Function()? refresh;
  Object? Function()? credentials;

  int asked(String what) => api.requests.where((r) => '$r' == what).length;

  setUp(() async {
    world = _World();
    time = DateTime.utc(2026, 12, 28, 1);
    pushed = background = false;
    refresh = credentials = null;
    SharedPreferences.setMockInitialValues({installedKey: true});
    sp = await SharedPreferences.getInstance();
    store = MemorySessionStore(
      const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
    );
    // The platform answered an hour ago.
    final hourAgo = time.subtract(const Duration(hours: 1));
    store.kept = KeptUse(
      deviceId: 'd1',
      good: true,
      answeredAt: hourAgo,
      seenAt: hourAgo,
    );
    signOuts = MemoryPendingSignOutStore();
    var n = 1;
    api = FakeApi({
      _refresh: (_) => refresh != null
          ? refresh!()
          : {
              'accessToken': 'a$n',
              'accessExpiresAt': '2099-01-01T00:00:00.000Z',
              'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
              'refreshToken': 'r${++n}',
            },
      _post: (_) {
        if (credentials != null) return credentials!();
        world.good = 'p${++n}';
        return {
          'authUsername': 'mock-202',
          'password': world.good,
          'domain': 'sip.demo-co.example',
          'outboundProxy': 'sips:edge.example.test:5061',
          'displayName': 'Ava Nguyen',
          'instanceId': 'urn:uuid:d1',
          'expiresSeconds': 600,
        };
      },
    });
  });

  Future<void> pass(WidgetTester t, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      time = time.add(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
    }
    await t.pump();
  }

  Future<({ProviderContainer c, _Phone phone})> open(
    WidgetTester t, {
    int seconds = 3,
    Duration registerAfter = Duration.zero,
  }) async {
    final phone = _Phone(world, registerAfter: registerAfter);
    addTearDown(phone.dispose);
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(signOuts),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        localDataWipersProvider.overrideWithValue(const []),
        clockProvider.overrideWithValue(() => time),
        callEngineProvider.overrideWithValue(phone),
        pushTokensProvider.overrideWithValue(null),
        pushedCallProvider.overrideWithValue(() async => pushed),
        inBackgroundProvider.overrideWithValue(() async => background),
        // The iPhone's native side never says that it keeps one.
        keptSipAccountProvider.overrideWithValue(
          defaultTargetPlatform == TargetPlatform.iOS ? null : _Kept(phone),
        ),
        registerStoredProvider.overrideWithValue(phone.registerKept),
        micPermissionProvider.overrideWithValue(FakeMic()),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(engineSessionProvider, (_, _) {});
    c.listen(notConnectedProvider, (_, _) {});
    await pass(t, seconds);
    return (c: c, phone: phone);
  }

  const phones = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.android,
  });

  for (final MapEntry(key: why, value: silence) in _silences.entries) {
    testWidgets('no answer to the refresh ($why): the kept account, once', (
      t,
    ) async {
      refresh = silence;
      final r = await open(t);
      expect(world.sent, ['p1']);
      expect(r.phone.registrationState, RegistrationState.ok);
      await pass(t, 20 * 60);
      expect(world.sent, ['p1'], reason: 'once, however long it takes');
      expect(asked(_post), 0);
      expect(r.c.read(notConnectedProvider), isFalse, reason: 'it rings');
      expect(r.c.read(authProvider), isA<SignedIn>());
    }, variant: phones);

    testWidgets('no answer to the request for a password ($why)', (t) async {
      credentials = silence;
      // Android asks only when what it keeps is a week old.
      world.issued = time.subtract(const Duration(days: 8));
      final r = await open(t);
      expect(asked(_post), greaterThan(0));
      expect(world.sent, ['p1']);
      await pass(t, 5 * 60);
      expect(world.sent, ['p1']);
      expect(r.c.read(notConnectedProvider), isFalse);
    }, variant: phones);
  }

  for (final MapEntry(key: what, value: answer) in _answers.entries) {
    testWidgets('an answer to the refresh ($what): never', (t) async {
      refresh = answer;
      await open(t);
      await pass(t, 60);
      expect(world.sent, isEmpty);
      // Nor when the platform then falls silent.
      refresh = _silences['offline'];
      await pass(t, 5 * 60);
      expect(world.sent, isEmpty);
    }, variant: phones);
  }

  testWidgets('the licence refused with the credentials, then silence', (
    t,
  ) async {
    world.issued = time.subtract(const Duration(days: 8));
    credentials = _answers['the licence is refused'];
    final r = await open(t);
    credentials = refresh = _silences['offline'];
    await pass(t, 5 * 60);
    expect(world.sent, isEmpty);
    expect(r.c.read(notConnectedProvider), isTrue);
  }, variant: phones);

  testWidgets('the API back after a minute: registered as at any start', (
    t,
  ) async {
    refresh = _silences['offline'];
    final r = await open(t);
    await pass(t, 60);
    expect(world.sent, ['p1']);
    refresh = null;
    await pass(t, 150);
    expect(r.phone.registrationState, RegistrationState.ok);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      expect(asked(_post), 1);
      expect(world.sent, ['p1', world.good]);
    } else {
      expect(asked(_post), 0, reason: 'under 7 days old');
    }
    expect(world.refused, 0);
    expect(r.c.read(notConnectedProvider), isFalse);
    await pass(t, 300);
    expect(asked(_post), lessThan(2));
  }, variant: phones);

  for (final when in ['up', 'on its way']) {
    testWidgets('a call $when as the API comes back: no new password until it '
        'is over', (t) async {
      world.issued = time.subtract(const Duration(days: 8));
      refresh = _silences['offline'];
      final r = await open(t);
      expect(world.sent, ['p1']);
      var id = '';
      if (when == 'up') {
        id = r.phone.simulateIncoming(remoteNumber: '+61491570737');
        await r.phone.answer(id);
      } else {
        // Only the iPhone can say so.
        pushed = true;
        if (defaultTargetPlatform != TargetPlatform.iOS) return;
      }
      refresh = null;
      // Any screen's request brings the token as well.
      unawaited(r.c.read(authProvider.notifier).refresh());
      await pass(t, 180);
      expect(asked(_post), 0);
      expect(world.sent.toSet(), {'p1'});
      if (when == 'up') {
        expect(r.phone.activeCalls, hasLength(1));
        r.phone.remoteHangup(id);
      }
      pushed = false;
      await pass(t, 150);
      expect(asked(_post), 1);
      expect(r.phone.registrationState, RegistrationState.ok);
    }, variant: phones);
  }

  testWidgets('a push registered it already: nothing is sent', (t) async {
    refresh = _silences['offline'];
    final r = await open(t, seconds: 0);
    await r.phone.start();
    await r.phone.registerKept();
    final id = r.phone.simulateIncoming(remoteNumber: '+61491570737');
    await r.phone.answer(id);
    await pass(t, 60);
    expect(world.sent, ['p1']);
    expect(r.phone.activeCalls, hasLength(1));
  }, variant: phones);

  testWidgets('the kept password is out of date: one try, then the rest', (
    t,
  ) async {
    world.good = 'other';
    refresh = _silences['offline'];
    final r = await open(t);
    expect(world.refused, 1);
    await pass(t, 30 * 60);
    expect(world.refused, 1, reason: 'only a new password goes out now');
    expect(r.c.read(notConnectedProvider), isTrue);
    // Closed and opened again and again: a ban takes more than these.
    r.c.dispose();
    final from = time;
    for (var i = 0; i < 8; i++) {
      final again = await open(t, seconds: 30);
      again.c.dispose();
    }
    expect(time.difference(from), lessThan(const Duration(minutes: 10)));
    expect(world.refused, lessThanOrEqualTo(2));
    // The API back: a new password, and it rings.
    refresh = null;
    final last = await open(t, seconds: 20 * 60);
    expect(last.phone.registrationState, RegistrationState.ok);
    expect(world.refused, lessThanOrEqualTo(3));
  }, variant: phones);

  testWidgets('signed out while the platform is silent: never again', (
    t,
  ) async {
    refresh = _silences['offline'];
    final r = await open(t);
    expect(world.sent, ['p1']);
    unawaited(r.c.read(authProvider.notifier).signOut());
    await pass(t, 5 * 60);
    expect(world.sent, ['p1']);
    expect(world.kept, isNull);
    r.c.dispose();
    await open(t, seconds: 60);
    expect(world.sent, ['p1']);
  }, variant: phones);

  testWidgets('a new sign-in: not with the account from before it', (t) async {
    refresh = credentials = _silences['offline'];
    // One that would not be wiped.
    final r = await open(t, seconds: 0);
    r.c.read(signInCountProvider).value++;
    await pass(t, 5 * 60);
    expect(world.sent, isEmpty);
  }, variant: phones);

  testWidgets('kept for another device id: not this sign-in', (t) async {
    world.keptDevice = 'd0';
    refresh = _silences['offline'];
    await open(t, seconds: 60);
    expect(world.sent, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('nothing kept: not connected, as before', (t) async {
    world.kept = null;
    refresh = _silences['offline'];
    final r = await open(t, seconds: 60);
    expect(world.sent, isEmpty);
    expect(r.c.read(notConnectedProvider), isTrue);
  }, variant: phones);

  testWidgets('below the minimum version: never', (t) async {
    refresh = _silences['offline'];
    final r = await open(t, seconds: 0);
    r.c
        .read(updateRequiredProvider.notifier)
        .set(
          AppConfig.fromJson({
            'platform': 'android',
            'minimumVersion': '9.0.0',
            'recommendedVersion': '9.0.0',
            'storeUrl': 'https://play.google.com/store/apps/details?id=x',
          }),
        );
    await pass(t, 5 * 60);
    expect(world.sent, isEmpty);
  }, variant: phones);

  testWidgets('refused once: never again, however often it is opened', (
    t,
  ) async {
    world.good = 'other';
    refresh = _silences['offline'];
    var r = await open(t);
    expect(world.refused, 1);
    for (var i = 0; i < 5; i++) {
      r.c.dispose();
      await pass(t, 11 * 60);
      r = await open(t, seconds: 30);
    }
    expect(world.refused, 1);
  }, variant: phones);

  testWidgets('the credentials refused, closed, opened with no answer', (
    t,
  ) async {
    world.issued = time.subtract(const Duration(days: 8));
    credentials = _answers['the licence is refused'];
    final r = await open(t);
    expect(world.sent, isEmpty);
    r.c.dispose();
    refresh = _silences['offline'];
    await open(t, seconds: 60);
    expect(world.sent, isEmpty);
  }, variant: phones);

  testWidgets('a call that comes while the password is on its way', (t) async {
    world.issued = time.subtract(const Duration(days: 8));
    refresh = _silences['offline'];
    final r = await open(t);
    expect(world.sent, ['p1']);
    refresh = null;
    final answer = Completer<Object?>();
    final usual = api.routes[_post]!;
    api.routes[_post] = (q) {
      final a = usual(q);
      return answer.future.then((_) => a);
    };
    await pass(t, 150);
    expect(asked(_post), 1);
    final id = r.phone.simulateIncoming(remoteNumber: '+61491570737');
    await r.phone.answer(id);
    answer.complete();
    await pass(t, 3);
    expect(r.phone.activeCalls, hasLength(1));
    expect(world.sent, ['p1'], reason: 'a new password under the call');
  }, variant: phones);

  testWidgets('a password that came under a call: used once the call is over', (
    t,
  ) async {
    world.issued = time.subtract(const Duration(days: 8));
    final answer = Completer<Object?>();
    final usual = api.routes[_post]!;
    api.routes[_post] = (q) {
      final a = usual(q);
      return answer.future.then((_) => a);
    };
    final r = await open(t);
    expect(asked(_post), 1);
    final id = r.phone.simulateIncoming(remoteNumber: '+61491570737');
    await r.phone.answer(id);
    answer.complete();
    await pass(t, 10 * 60);
    expect(r.phone.latestState(id), CallState.connected);
    expect(world.sent, isEmpty);
    expect(store.kept!.good, isFalse, reason: 'the old one is out of date');
    r.phone.remoteHangup(id);
    await pass(t, 3);
    expect(world.sent, [world.good]);
    expect(r.phone.registrationState, RegistrationState.ok);
    expect(asked(_post), 1);
    expect(store.kept!.good, isTrue);
  }, variant: phones);

  testWidgets('the app ended under that call: the old password is not tried', (
    t,
  ) async {
    world.issued = time.subtract(const Duration(days: 8));
    final answer = Completer<Object?>();
    final usual = api.routes[_post]!;
    api.routes[_post] = (q) {
      final a = usual(q);
      return answer.future.then((_) => a);
    };
    final r = await open(t);
    r.phone.simulateIncoming(remoteNumber: '+61491570737');
    answer.complete();
    await pass(t, 3);
    r.c.dispose();
    api.routes[_post] = usual;
    refresh = _silences['offline'];
    final silent = await open(t, seconds: 60);
    expect(world.sent, isEmpty);
    silent.c.dispose();
    refresh = null;
    final back = await open(t, seconds: 60);
    expect(world.sent, [world.good]);
    expect(back.phone.registrationState, RegistrationState.ok);
  }, variant: phones);

  group('the time limit', () {
    Future<List<String>> openedAt(WidgetTester t, DateTime when) async {
      time = when;
      refresh = _silences['offline'];
      final r = await open(t, seconds: 30);
      expect(
        r.c.read(notConnectedProvider),
        world.sent.isEmpty,
        reason: 'and it says so, as today',
      );
      r.c.dispose();
      return world.sent;
    }

    late DateTime answered;
    setUp(() => answered = store.kept!.answeredAt);

    testWidgets('just before it', (t) async {
      final at = answered.add(KeptUse.limit - const Duration(minutes: 2));
      expect(await openedAt(t, at), ['p1']);
    }, variant: phones);

    testWidgets('past it: not used, and it says so', (t) async {
      expect(await openedAt(t, answered.add(KeptUse.limit)), isEmpty);
    }, variant: phones);

    testWidgets('the clock put back does not make it longer', (t) async {
      expect(await openedAt(t, answered.add(KeptUse.limit * 2)), isEmpty);
      expect(
        await openedAt(t, answered.add(const Duration(hours: 1))),
        isEmpty,
        reason: 'it has been later than that',
      );
      expect(
        await openedAt(t, answered.subtract(const Duration(minutes: 5))),
        isEmpty,
        reason: 'before the answer itself',
      );
    }, variant: phones);

    testWidgets('an answered refresh starts it again', (t) async {
      time = answered.add(KeptUse.limit * 2);
      final r = await open(t);
      expect(store.kept!.answeredAt.isAfter(answered), isTrue);
      r.c.dispose();
      final before = world.sent.length;
      expect(
        (await openedAt(t, time.add(const Duration(hours: 23)))).length,
        before + 1,
      );
    }, variant: phones);
  });

  group('the platform hangs', () {
    late Completer<Object?> answer;
    setUp(() {
      // Made inside the test, for its own time.
      refresh = () => (answer = Completer()).future;
    });
    Map<String, Object?> tokens() => {
      'accessToken': 'a',
      'accessExpiresAt': '2099-01-01T00:00:00.000Z',
      'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
      'refreshToken': 'r9',
    };

    testWidgets('5 s, and the kept account; the request goes on', (t) async {
      final r = await open(t, seconds: 4);
      expect(world.sent, isEmpty);
      await pass(t, 2);
      expect(world.sent, ['p1']);
      expect(r.phone.registrationState, RegistrationState.ok);
      expect(asked(_refresh), 1, reason: 'the same one');

      answer.complete(tokens());
      await pass(t, 5);
      expect(store.session!.refreshToken, 'r9');
      final iphone = defaultTargetPlatform == TargetPlatform.iOS;
      expect(asked(_post), iphone ? 1 : 0);
      expect(world.sent, ['p1', if (iphone) world.good]);
      expect(world.refused, 0);
      expect(r.phone.registrationState, RegistrationState.ok);
    }, variant: phones);

    testWidgets('answered just after: no new password until the kept one has '
        'arrived', (t) async {
      world.issued = time.subtract(const Duration(days: 8));
      final r = await open(
        t,
        seconds: 5,
        registerAfter: const Duration(seconds: 2),
      );
      expect(world.sent, ['p1']);
      answer.complete(tokens());
      await pass(t, 1);
      expect(asked(_post), 0, reason: 'p1 is on its way');
      await pass(t, 5);
      expect(asked(_post), 1);
      expect(world.sent, ['p1', world.good]);
      expect(world.refused, 0);
      expect(r.phone.registrationState, RegistrationState.ok);
    }, variant: phones);

    testWidgets('and then says no: signed out, and off the air', (t) async {
      final r = await open(t, seconds: 6);
      expect(world.sent, ['p1']);
      answer.complete((
        401,
        {'error': 'device_revoked', 'message': 'Signed out'},
      ));
      await pass(t, 3);
      expect(r.c.read(authProvider), isA<SignedOutRemotely>());
      expect(r.phone.registrationState, isNot(RegistrationState.ok));
      expect(world.kept, isNull);
    }, variant: phones);

    testWidgets('the request for a password hangs: nothing beside it', (
      t,
    ) async {
      refresh = null;
      world.issued = time.subtract(const Duration(days: 8));
      final late = Completer<Object?>();
      final usual = api.routes[_post]!;
      api.routes[_post] = (q) {
        final a = usual(q);
        return late.future.then((_) => a);
      };
      await open(t, seconds: 15);
      expect(asked(_post), 1);
      expect(world.sent, isEmpty);
      late.complete();
      await pass(t, 3);
      expect(world.sent, [world.good]);
    }, variant: phones);

    testWidgets('in the background nothing is out, so nothing hangs', (
      t,
    ) async {
      background = true;
      await open(t, seconds: 60);
      expect(asked(_refresh), 0);
      expect(world.sent, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });

  testWidgets('nothing known of the last answer: not used', (t) async {
    store.kept = null;
    refresh = _silences['offline'];
    await open(t, seconds: 60);
    expect(world.sent, isEmpty);
  }, variant: phones);

  testWidgets(
    'a store that takes nothing: not used, or a refusal would be lost',
    (t) async {
      store = _ReadOnly(store);
      refresh = _silences['offline'];
      await open(t, seconds: 60);
      expect(world.sent, isEmpty);
    },
    variant: phones,
  );

  testWidgets('a new sign-in, closed before it had a password', (t) async {
    await KeptUseBook(() => store, () => time).answered('d1', signedIn: true);
    refresh = _silences['offline'];
    await open(t, seconds: 60);
    expect(world.sent, isEmpty);
  }, variant: phones);

  testWidgets('"not so fast" is no refusal: opened again, it may be used', (
    t,
  ) async {
    world.issued = time.subtract(const Duration(days: 8));
    credentials = _answers['too many requests'];
    final r = await open(t);
    r.c.dispose();
    credentials = refresh = _silences['offline'];
    await open(t, seconds: 30);
    expect(world.sent, ['p1']);
  }, variant: phones);

  for (final hangs in [true, false]) {
    testWidgets('the kept password is out of date and still on its way '
        'as the answer comes (hangs: $hangs): tried once', (t) async {
      world.good = 'other';
      late Completer<Object?> answer;
      final tokens = {
        'accessToken': 'a',
        'accessExpiresAt': '2099-01-01T00:00:00.000Z',
        'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
        'refreshToken': 'r9',
      };
      refresh = hangs
          ? () => (answer = Completer()).future
          : _silences['offline'];
      final r = await open(
        t,
        seconds: 0,
        registerAfter: const Duration(seconds: 3),
      );
      for (var i = 0; i < 20 && world.sent.isEmpty; i++) {
        await pass(t, 1);
      }
      expect(world.sent, ['p1']);
      if (hangs) {
        answer.complete(tokens);
      } else {
        refresh = null;
        unawaited(r.c.read(authProvider.notifier).refresh());
      }
      await pass(t, 60);
      expect(world.sent.where((p) => p == 'p1'), hasLength(1));
      expect(r.phone.registrationState, RegistrationState.ok);
    }, variant: phones);
  }

  testWidgets('update from 1.0.10, the API there: as before', (t) async {
    store.kept = null;
    final r = await open(t, seconds: 30);
    expect(r.phone.registrationState, RegistrationState.ok);
    r.c.dispose();
    time = time.add(const Duration(hours: 2));
    refresh = _silences['offline'];
    final n = world.sent.length;
    final again = await open(t, seconds: 30);
    expect(world.sent.length, n + 1, reason: 'serves after one answer');
    expect(again.phone.registrationState, RegistrationState.ok);
  }, variant: phones);

  testWidgets('refused by mistake: one start with the API heals it', (t) async {
    await KeptUseBook(() => store, () => time).refused('d1');
    var r = await open(t, seconds: 30);
    expect(r.phone.registrationState, RegistrationState.ok);
    expect(asked(_post), 1);
    r.c.dispose();
    refresh = _silences['offline'];
    r = await open(t, seconds: 30);
    expect(r.phone.registrationState, RegistrationState.ok);
  }, variant: phones);

  testWidgets('the clock was years ahead once: one answer heals it', (t) async {
    final real = time;
    refresh = _silences['offline'];
    time = DateTime.utc(2031);
    var r = await open(t, seconds: 10);
    r.c.dispose();
    expect(world.sent, isEmpty);
    time = real;
    refresh = null;
    r = await open(t, seconds: 10);
    r.c.dispose();
    refresh = _silences['offline'];
    final n = world.sent.length;
    await open(t, seconds: 30);
    expect(world.sent.length, n + 1);
  }, variant: phones);
}

class _ReadOnly extends MemorySessionStore {
  _ReadOnly(MemorySessionStore of) : super(of.session) {
    kept = of.kept;
  }
  @override
  Future<void> writeKept(KeptUse use) async => throw StateError('full');
}
