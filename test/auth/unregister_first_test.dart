// A sign-out revokes the phone's SIP password, so the platform hears of it only
// once the engine's un-REGISTER has its answer. Sent side by side, the
// un-REGISTER's second try (every REGISTER is challenged once) met a password
// just revoked, and a refused sign-in counts against the network's address.
import 'dart:async';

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

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

const _online = 'POST /devices/me/sign-out';
const _late = 'POST /auth/sign-out';
const _refresh = 'POST /auth/refresh';
const _qr = 'POST /auth/qr/complete';
const _sip = 'POST /devices/me/sip-credentials';

const _held = StoredSession(
  deviceId: '6f1c2b9e-3a4d-4e5f-8a9b-0c1d2e3f4a5b',
  refreshToken: 'held-refresh-token-0123456789abcdef0123456789',
);
const _newDevice = '7a2d3c0f-4b5e-4f60-9bac-1d2e3f4a5b6c';

Map<String, Object?> _tokens(String n) => {
  'accessToken': 'access-$n',
  'accessExpiresAt': '2099-01-01T00:00:00.000Z',
  'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
  'refreshToken': 'refresh-$n-0123456789abcdef0123456789',
};

/// An engine whose un-REGISTER is answered when the test says so. Android's and
/// the iPhone's both return from `unregister()` with the platform's answer.
class _Engine extends FakeCallEngine {
  _Engine() : super(registerAfter: Duration.zero);

  Completer<void>? answered;
  int unregisters = 0;

  @override
  Future<void> unregister() async {
    unregisters++;
    await answered?.future;
    await super.unregister();
  }
}

void main() {
  late FakeApi api;
  late MemoryPendingSignOutStore pending;
  late MemorySessionStore store;
  late SharedPreferences sp;
  late _Engine engine;
  late StreamController<void> resumes;

  setUp(() async {
    pending = MemoryPendingSignOutStore();
    store = MemorySessionStore(_held);
    engine = _Engine();
    resumes = StreamController<void>.broadcast();
    api = FakeApi({
      _refresh: (_) => _tokens('1'),
      _online: (_) => null,
      _late: (_) => null,
      _qr: (_) => {
        ..._tokens('new'),
        'deviceId': _newDevice,
        'me': fx.me(status: 'available'),
      },
      _sip: (_) => {
        'authUsername': 'mock-202',
        'password': 'p',
        'domain': 'sip.demo-co.example',
        'outboundProxy': 'sips:edge.example.test:5061',
        'displayName': 'Ava Nguyen',
        'instanceId': 'urn:uuid:60000000-0000-4000-8000-000000000001',
        'expiresSeconds': 600,
      },
    });
    SharedPreferences.setMockInitialValues({});
    sp = await SharedPreferences.getInstance();
  });

  int sent(String route) => api.requests.where((r) => '$r' == route).length;
  int signOuts() => sent(_online) + sent(_late);

  /// What is due now runs before the time goes on, or a wait would begin only
  /// after it. With a duration each time, or Dio's zero timers never come due.
  Future<void> pass(WidgetTester t, [Duration d = Duration.zero]) async {
    Future<void> settle() async {
      for (var i = 0; i < 30; i++) {
        await t.pump(Duration.zero);
      }
    }

    await settle();
    await t.pump(d);
    await settle();
  }

  /// One run of the app, over the stores of the last.
  Future<ProviderContainer> open(
    WidgetTester t, {
    List<Future<void> Function()> wipers = const [],
  }) async {
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        // The app's own do real file work, which a widget test never finishes.
        localDataWipersProvider.overrideWithValue(wipers),
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(pending),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        callEngineProvider.overrideWithValue(engine),
        pushTokensProvider.overrideWithValue(null),
        micPermissionProvider.overrideWithValue(FakeMic()),
        appResumesProvider.overrideWithValue(resumes.stream),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(engineSessionProvider, (_, _) {});
    await pass(t, const Duration(milliseconds: 10));
    return c;
  }

  Future<ProviderContainer> signedIn(
    WidgetTester t, {
    List<Future<void> Function()> wipers = const [],
  }) async {
    final c = await open(t, wipers: wipers);
    expect(c.read(authProvider), isA<SignedIn>());
    expect(engine.registeredAs, isNotNull);
    engine.answered = Completer<void>();
    return c;
  }

  AuthController auth(ProviderContainer c) => c.read(authProvider.notifier);

  testWidgets('the platform hears of the sign-out after the un-REGISTER has '
      'its answer, and nothing else waits for it', (t) async {
    final c = await signedIn(t);
    var done = false;
    unawaited(auth(c).signOut().then((_) => done = true));
    await pass(t);
    expect(done, isTrue, reason: 'the screen goes on');
    expect(c.read(authProvider), isA<NotSignedIn>());
    expect(store.session, isNull);
    expect(c.read(accessTokenProvider), isNull);
    expect(engine.unregisters, 1);
    expect(pending.records, hasLength(1), reason: 'should the app end now');
    await pass(t, const Duration(milliseconds: 500));
    expect(signOuts(), 0);

    engine.answered!.complete();
    await pass(t);
    expect(sent(_online), 1);
    expect(sent(_late), 0);
    expect(pending.records, isEmpty);
  });

  testWidgets('no answer: it goes after 2 seconds', (t) async {
    final c = await signedIn(t);
    await auth(c).signOut();
    await pass(t, const Duration(milliseconds: 1900));
    expect(signOuts(), 0);
    await pass(t, const Duration(milliseconds: 200));
    expect(sent(_online), 1);
    engine.answered!.complete();
    await pass(t);
    expect(signOuts(), 1);
  });

  testWidgets('an engine that returns as soon as it has sent it holds nothing '
      'up', (t) async {
    final c = await signedIn(t);
    engine.answered = null;
    await auth(c).signOut();
    await pass(t);
    expect(engine.unregisters, 1);
    expect(sent(_online), 1);
    expect(pending.records, isEmpty);
  });

  testWidgets('not registered: nothing to wait for', (t) async {
    api.routes[_sip] = (_) => (503, {'error': 'x', 'message': 'x'});
    final c = await open(t);
    expect(c.read(authProvider), isA<SignedIn>());
    expect(engine.registeredAs, isNull);
    await auth(c).signOut();
    await pass(t);
    expect(sent(_online), 1);
  });

  testWidgets('an un-REGISTER that fails is an answer', (t) async {
    final c = await signedIn(t);
    await auth(c).signOut();
    await pass(t);
    engine.answered!.completeError(StateError('engine'));
    await pass(t);
    expect(sent(_online), 1);
  });

  testWidgets('no network: the record stays, and goes later as before', (
    t,
  ) async {
    final c = await signedIn(t);
    api.routes[_online] = api.routes[_late] = (_) => throw StateError('down');
    await auth(c).signOut();
    await pass(t, const Duration(seconds: 3));
    expect(sent(_online), 1);
    expect(pending.records, hasLength(1));
    engine.answered!.complete();
    api.routes[_late] = (_) => null;
    await pass(t, const Duration(seconds: 30));
    expect(sent(_late), 1);
    expect(pending.records, isEmpty);
  });

  testWidgets('the app ends while it waits: the next start tells the '
      'platform', (t) async {
    final c = await signedIn(t);
    await auth(c).signOut();
    await pass(t, const Duration(milliseconds: 500));
    c.dispose();
    await pass(t, const Duration(seconds: 5));
    expect(signOuts(), 0);
    expect(pending.records, hasLength(1));

    engine = _Engine();
    final next = await open(t);
    expect(next.read(authProvider), isA<NotSignedIn>());
    expect(sent(_late), 1);
    expect(pending.records, isEmpty);
  });

  testWidgets("a return to the front doesn't send it early", (t) async {
    final c = await signedIn(t);
    await auth(c).signOut();
    await pass(t);
    resumes.add(null);
    await pass(t, const Duration(milliseconds: 500));
    expect(signOuts(), 0);
    engine.answered!.complete();
    await pass(t);
    expect(signOuts(), 1);
  });

  testWidgets('nor while the phone is still being cleared, and nor does a '
      'refresh that comes back then', (t) async {
    final wiping = Completer<void>();
    final c = await signedIn(t, wipers: [() => wiping.future]);
    final refreshed = Completer<Object?>();
    api.routes[_refresh] = (_) => refreshed.future;
    unawaited(auth(c).refresh());
    await pass(t);
    unawaited(auth(c).signOut());
    await pass(t);
    refreshed.complete(_tokens('2'));
    await pass(t);
    resumes.add(null);
    await pass(t, const Duration(seconds: 1));
    expect(engine.unregisters, 0, reason: 'still being cleared');
    expect(signOuts(), 0);
    wiping.complete();
    await pass(t);
    expect(engine.unregisters, 1);
    expect(signOuts(), 0);
    engine.answered!.complete();
    await pass(t);
    expect(signOuts(), greaterThan(0));
    expect(pending.records, isEmpty);
  });

  testWidgets('a new sign-in at once still comes after the old sign-out, and '
      'is not held up for longer than before', (t) async {
    final c = await signedIn(t);
    await auth(c).signOut();
    unawaited(auth(c).completeWithQr('qr'));
    await pass(t, const Duration(milliseconds: 1900));
    expect(signOuts() + sent(_qr), 0);
    await pass(t, const Duration(milliseconds: 200));
    expect(
      api.requests.map((r) => '$r').where((r) => r != _refresh && r != _sip),
      [_online, _qr],
    );
    expect(c.read(authProvider), isA<SignedIn>());
    engine.answered!.complete();
    await pass(t);
    expect(engine.registeredAs, isNotNull, reason: 'after the un-REGISTER');
    expect(signOuts(), 1);
  });
}
