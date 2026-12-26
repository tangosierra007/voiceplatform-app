// A sign-out made with no network (spec 22, "Sign out with no network"):
// signed before the device key goes, kept, and sent first on the next
// connection. The phone forgets the account without waiting for any of it,
// and nothing here can touch the next sign-in.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/fake_api.dart';
import '../support/fakes.dart';

const _online = 'POST /devices/me/sign-out';
const _late = 'POST /auth/sign-out';
const _refresh = 'POST /auth/refresh';
const _qr = 'POST /auth/qr/complete';

const _device = '6f1c2b9e-3a4d-4e5f-8a9b-0c1d2e3f4a5b';
const _token = 'held-refresh-token-0123456789abcdef0123456789';
const _held = StoredSession(deviceId: _device, refreshToken: _token);
const _newDevice = '7a2d3c0f-4b5e-4f60-9bac-1d2e3f4a5b6c';

Object? _noNetwork(SeenRequest _) => throw StateError('no network');
(int, Object?) _down(SeenRequest _) =>
    (503, {'error': 'rate_limited', 'message': 'Try again later'});
const _refused = (
  401,
  {'error': 'refresh_invalid', 'message': 'Sign in again.'},
);

Map<String, Object?> _tokens(String n) => {
  'accessToken': 'access-$n',
  'accessExpiresAt': '2099-01-01T00:00:00.000Z',
  'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
  'refreshToken': 'refresh-$n-0123456789abcdef0123456789',
};

Map<String, Object?> _session(String deviceId) => {
  ..._tokens('new'),
  'deviceId': deviceId,
  'me': fx.me(status: 'available'),
};

PendingSignOut _record(String deviceId, DateTime at) => PendingSignOut(
  deviceId: deviceId,
  refreshToken: _token,
  timestamp: at.toIso8601String(),
  signature: 'MEUCIQ-fake-signature',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var now = DateTime.utc(2026, 12, 22, 9);
  late FakeApi api;
  late MemoryPendingSignOutStore pending;
  late MemorySessionStore store;
  late FakeDeviceKeys keys;
  late SharedPreferences sp;

  setUp(() async {
    now = DateTime.utc(2026, 12, 22, 9);
    pending = MemoryPendingSignOutStore();
    store = MemorySessionStore(_held);
    keys = FakeDeviceKeys();
    api = FakeApi({
      _refresh: _noNetwork,
      _online: _noNetwork,
      _late: _noNetwork,
      _qr: (_) => _session(_newDevice),
    });
    SharedPreferences.setMockInitialValues({});
    sp = await SharedPreferences.getInstance();
  });

  List<SeenRequest> sent(String route) => [
    for (final r in api.requests)
      if ('$r' == route) r,
  ];

  /// One run of the app, over the stores of the last.
  ProviderContainer open({List<Future<void> Function()>? wipers}) {
    final c = ProviderContainer(
      overrides: [
        if (wipers != null) localDataWipersProvider.overrideWithValue(wipers),
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(pending),
        deviceKeysProvider.overrideWithValue(keys),
        clockProvider.overrideWithValue(() => now),
        // The app's own Dio, so its session hooks are in the way as they are
        // in the app.
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    c.read(authProvider);
    return c;
  }

  Future<ProviderContainer> run() async {
    final c = open();
    addTearDown(c.dispose);
    await pumpEventQueue(times: 60);
    return c;
  }

  AuthController auth(ProviderContainer c) => c.read(authProvider.notifier);

  Future<ProviderContainer> signedOutOffline() async {
    final c = await run();
    expect(c.read(authProvider), isA<SignedIn>());
    await auth(c).signOut();
    await pumpEventQueue(times: 60);
    return c;
  }

  group('the record', () {
    test('is what the contract asks for, signed before the key goes, and '
        'nothing else is kept', () async {
      final c = await signedOutOffline();
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(store.session, isNull);
      expect(c.read(accessTokenProvider), isNull);
      expect(keys.deletes, 1);

      final p = pending.records.single;
      expect(p.deviceId, _device);
      expect(p.refreshToken, _token);
      expect(p.timestamp, now.toIso8601String());
      expect(keys.signed.last, 'sign-out.$_device.$_token.${p.timestamp}');
      expect('$p', isNot(contains(_token)));
      expect('$p', isNot(contains(p.signature)));
    });

    test('survives a restart, goes once on the next connection, exactly as '
        'signed, with no bearer', () async {
      await signedOutOffline();
      final p = pending.records.single;
      await run();
      expect(pending.records, hasLength(1), reason: 'still offline');

      now = now.add(const Duration(days: 3));
      api.requests.clear();
      api.routes[_late] = (_) => null;
      final c = await run();
      final r = sent(_late).single;
      expect(jsonDecode(r.body), {
        'deviceId': _device,
        'refreshToken': _token,
        'timestamp': p.timestamp,
        'signature': p.signature,
      });
      expect(r.headers.keys, isNot(contains('Authorization')));
      expect(pending.records, isEmpty);

      await auth(c).sendPendingSignOut();
      await run();
      expect(sent(_late), hasLength(1));
    });

    // IOS-49.
    test("dropped on 204 and on the platform's own refusal; kept on anything "
        'else', () async {
      const code = {'error': 'refresh_invalid', 'message': 'x'};
      const web = {'statusCode': 401, 'error': 'Not Found', 'message': 'x'};
      for (final (status, body, kept) in <(int, Object?, bool)>[
        (204, null, false),
        (400, {'error': 'validation', 'message': 'x'}, false),
        (401, code, false),
        (403, code, false),
        (410, code, false),
        (400, web, true),
        (401, web, true),
        (401, null, true),
        (401, 'Log in to the hotel network', true),
        (403, {'message': 'Forbidden'}, true),
        (404, web, true),
        (404, {'error': 'not_found', 'message': 'x'}, true),
        (408, code, true),
        (426, {'platform': 'ios', 'minimumVersion': '2.0.0'}, true),
        (429, {'error': 'rate_limited', 'message': 'x'}, true),
        (500, code, true),
        (503, {'error': 'rate_limited', 'message': 'x'}, true),
        (200, code, true),
        (302, code, true),
      ]) {
        store.session = _held;
        pending.records = [];
        api.routes[_late] = _noNetwork;
        await signedOutOffline();
        api.routes[_late] = (_) => (status, body);
        final c = await run();
        expect(pending.records.isNotEmpty, kept, reason: '$status $body');
        expect(
          c.read(authProvider),
          isA<NotSignedIn>().having((s) => s.notice, 'notice', isNull),
          reason: 'its answer is about the old session: $status',
        );
        c.dispose();
      }
    });

    test("sent whatever its age by this phone's clock, which may be wrong: the "
        'platform judges it', () async {
      for (final off in const [Duration(days: 40), Duration(days: -400)]) {
        store.session = _held;
        api.routes[_late] = _noNetwork;
        await signedOutOffline();
        api.requests.clear();
        api.routes[_late] = (_) => _refused;
        now = now.add(off);
        await run();
        expect(sent(_late), hasLength(1), reason: '$off');
        expect(pending.records, isEmpty, reason: '$off');
      }
    });

    test('a storage that is closed or broken stops neither the start nor the '
        'sign-out', () async {
      pending.broken = true;
      final c = await run();
      expect(c.read(authProvider), isA<SignedIn>());
      await auth(c).signOut();
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(store.session, isNull);
    });

    // The wipers want the real disk, which fake time can't wait for.
    for (final hangs in ['key', 'storage']) {
      testWidgets('a $hangs that never answers: the phone is cleared all the '
          'same, and a new sign-in goes through', (tester) async {
        final c = open(wipers: const []);
        await tester.pump();
        expect(c.read(authProvider), isA<SignedIn>());
        keys.signHangs = hangs == 'key';
        pending.hangs = hangs == 'storage';
        unawaited(auth(c).signOut());
        await tester.pump(signOutStepLimit);
        await tester.pump();
        expect(c.read(authProvider), isA<NotSignedIn>());
        expect(store.session, isNull);
        expect(keys.deletes, 1);

        unawaited(auth(c).completeWithQr('qr'));
        await tester.pump(signOutHeadStart);
        await tester.pump(signOutStepLimit);
        await tester.pump();
        expect(c.read(authProvider), isA<SignedIn>());
        expect(store.session!.deviceId, _newDevice);
        c.dispose();
      });
    }

    test(
      'a key that will not sign: the phone is cleared all the same',
      () async {
        final c = await run();
        keys.signError = StateError('keystore');
        await auth(c).signOut();
        expect(c.read(authProvider), isA<NotSignedIn>());
        expect(store.session, isNull);
        expect(pending.records, isEmpty);
      },
    );
  });

  group('telling the platform', () {
    test('forgetting the account never waits for it', () async {
      final slow = Completer<Object?>();
      api.routes[_refresh] = (_) => _tokens('1');
      api.routes[_online] = (_) => slow.future;
      final c = await run();
      expect(c.read(accessTokenProvider), 'access-1');

      await auth(c).signOut().timeout(const Duration(seconds: 1));
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(store.session, isNull);
      expect(keys.deletes, 1);
      await pumpEventQueue(times: 60);
      expect(sent(_online), hasLength(1));
      expect(pending.records, hasLength(1), reason: 'no answer yet');

      slow.complete(null);
      await pumpEventQueue(times: 60);
      expect(pending.records, isEmpty);
      expect(sent(_late), isEmpty);
    });

    test('with a network: the usual sign-out, with the bearer it had, and '
        'nothing left behind', () async {
      api.routes[_refresh] = (_) => _tokens('1');
      api.routes[_online] = (_) => null;
      final c = await run();
      await auth(c).signOut();
      await pumpEventQueue(times: 60);
      expect(sent(_online).single.headers['Authorization'], 'Bearer access-1');
      expect(sent(_late), isEmpty);
      expect(pending.records, isEmpty);
    });

    test('an access token that ran out, or a version too old: the record goes '
        'at once, and no refresh is asked for', () async {
      for (final status in [401, 426, 500]) {
        store.session = _held;
        api.routes[_refresh] = (_) => _tokens('1');
        api.routes[_online] = (_) => (status, {'error': 'x', 'message': 'x'});
        api.routes[_late] = (_) => null;
        final c = await run();
        api.requests.clear();
        await auth(c).signOut();
        await pumpEventQueue(times: 60);
        expect(sent(_online), hasLength(1), reason: '$status');
        expect(sent(_refresh), isEmpty, reason: '$status');
        expect(sent(_late), hasLength(1), reason: '$status');
        expect(pending.records, isEmpty, reason: '$status');
      }
    });

    test('two taps are one sign-out', () async {
      final c = await run();
      await Future.wait([auth(c).signOut(), auth(c).signOut()]);
      expect(pending.records, hasLength(1));
      expect(keys.deletes, 1);
    });

    testWidgets('tried again while the app stays open, less and less often', (
      tester,
    ) async {
      pending.records = [_record(_device, now)];
      store.session = null;
      final c = open();
      await tester.pump(const Duration(seconds: 1));
      expect(sent(_late), hasLength(1));
      await tester.pump(const Duration(seconds: 35));
      expect(sent(_late), hasLength(2));
      api.routes[_late] = (_) => null;
      await tester.pump(const Duration(minutes: 3));
      await tester.pump(const Duration(seconds: 1));
      expect(sent(_late), hasLength(3));
      expect(pending.records, isEmpty);
      await tester.pump(const Duration(hours: 5));
      expect(sent(_late), hasLength(3));
      c.dispose();
    });
  });

  group('a new sign-in on the same phone', () {
    test('the old sign-out goes first, then the sign-in', () async {
      await signedOutOffline();
      final c = await run();
      api.requests.clear();
      api.routes[_late] = (_) => null;
      await auth(c).completeWithQr('qr');
      expect([for (final r in api.requests) '$r'].take(2), [_late, _qr]);
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session!.deviceId, _newDevice);
    });

    testWidgets('is held up for no more than a moment by a platform that '
        'never answers the old one', (tester) async {
      pending.records = [_record(_device, now)];
      store.session = null;
      final slow = Completer<Object?>();
      api.routes[_late] = (_) => slow.future;
      final c = open();
      await tester.pump(const Duration(seconds: 1));
      unawaited(auth(c).completeWithQr('qr'));
      await tester.pump(signOutHeadStart);
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.read(authProvider), isA<SignedIn>());

      // The late answer is about the old session: the new one stays.
      slow.complete((401, {'error': 'device_revoked', 'message': 'x'}));
      await tester.pump(const Duration(seconds: 1));
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session!.deviceId, _newDevice);
      expect(c.read(accessTokenProvider), 'access-new');
      expect(pending.records, isEmpty);
      c.dispose();
    });

    test('while the usual sign-out still waits: that one keeps the old '
        'bearer', () async {
      final slow = Completer<Object?>();
      api.routes[_refresh] = (_) => _tokens('1');
      api.routes[_online] = (_) => slow.future;
      final c = await run();
      await auth(c).signOut();
      await auth(c).completeWithQr('qr');
      expect(c.read(authProvider), isA<SignedIn>());
      slow.complete(_refused);
      await pumpEventQueue(times: 60);
      expect(sent(_online).single.headers['Authorization'], 'Bearer access-1');
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session!.deviceId, _newDevice);
    });

    test('a platform that gives the phone its old device id back: the old '
        'sign-out is dropped, never sent', () async {
      await signedOutOffline();
      api.routes[_qr] = (_) => _session(_device);
      api.routes[_late] = _down;
      final c = await run();
      await auth(c).completeWithQr('qr');
      expect(pending.records, isEmpty);
      api.requests.clear();
      api.routes[_late] = (_) => null;
      await run();
      expect(sent(_late), isEmpty);
    });

    test('signed out again before the first was sent: both are kept, oldest '
        'first', () async {
      await signedOutOffline();
      api.routes[_late] = _down;
      final c = await run();
      await auth(c).completeWithQr('qr');
      now = now.add(const Duration(minutes: 5));
      api.routes[_online] = _down;
      await auth(c).signOut();
      await pumpEventQueue(times: 60);
      expect(
        [for (final p in pending.records) p.deviceId],
        [_device, _newDevice],
      );

      api.requests.clear();
      api.routes[_late] = (_) => null;
      await run();
      expect(
        [for (final r in sent(_late)) (jsonDecode(r.body) as Map)['deviceId']],
        [_device, _newDevice],
      );
      expect(pending.records, isEmpty);
    });
  });

  group('a refresh still on its way when the user signs out', () {
    test('its answer brings nothing back, and ends the session it '
        'renewed', () async {
      final slow = Completer<Object?>();
      api.routes[_refresh] = (_) => slow.future;
      final c = await run();
      await auth(c).signOut();
      await pumpEventQueue(times: 60);

      api.routes[_online] = (_) => null;
      slow.complete(_tokens('late'));
      await pumpEventQueue(times: 60);
      expect(store.session, isNull);
      expect(c.read(accessTokenProvider), isNull);
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(
        sent(_online).last.headers['Authorization'],
        'Bearer access-late',
        reason: 'the token in the record is the one it replaced',
      );
    });

    test('its refusal signs out nobody who signed in since', () async {
      final slow = Completer<Object?>();
      api.routes[_refresh] = (_) => slow.future;
      final c = await run();
      await auth(c).signOut();
      await auth(c).completeWithQr('qr');
      slow.complete(_refused);
      await pumpEventQueue(times: 60);
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session!.deviceId, _newDevice);

      // And the new session refreshes for itself.
      api.routes[_refresh] = (_) => _tokens('2');
      expect(await auth(c).refresh(), isTrue);
      expect(c.read(accessTokenProvider), 'access-2');
    });
  });

  group('kept in secure storage', () {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final messenger = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
    late Map<String, String> disk;
    late List<Map<Object?, Object?>> options;

    setUp(() {
      disk = {};
      options = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final a = call.arguments as Map;
        options.add(a['options'] as Map);
        final key = a['key'] as String?;
        switch (call.method) {
          case 'read':
            return disk[key];
          case 'write':
            disk[key!] = a['value'] as String;
          case 'delete':
            disk.remove(key);
        }
        return null;
      });
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    test('in one item, away from the session, so half a record is never left '
        'and no start reads it as a session', () async {
      final s = SecurePendingSignOutStore();
      await s.write([_record(_device, now), _record(_newDevice, now)]);
      expect(disk, hasLength(1));
      expect(
        [for (final p in await s.read()) p.deviceId],
        [_device, _newDevice],
      );
      expect(await SecureSessionStore().read(), isNull);
      await SecureSessionStore().clear();
      expect(await s.read(), hasLength(2));
      await s.write([]);
      expect(disk, isEmpty);
    });

    test('iPhone: this device only, readable after the first unlock', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final s = SecurePendingSignOutStore();
      await s.write([_record(_device, now)]);
      await s.read();
      expect(options, isNotEmpty);
      for (final o in options) {
        expect(o['accessibility'], 'first_unlock_this_device');
        expect(o['synchronizable'], 'false');
      }
    });

    test("something that isn't a record is nothing", () async {
      final s = SecurePendingSignOutStore();
      await s.write([_record(_device, now)]);
      final key = disk.keys.single;
      for (final bad in ['', '{', '{}', '[1]', '[{"deviceId":"d"}]']) {
        disk[key] = bad;
        expect(await s.read(), isEmpty, reason: bad);
      }
    });
  });
}
