// Faults found by the independent review of the iPhone's push and notification
// paths, now fixed.
import 'dart:async';
import 'dart:io' show HttpOverrides;

import 'package:dio/dio.dart';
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
import 'package:voiceplatform_app/engine/push_handler.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
import 'package:vp_linphone/src/messages.g.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../../tool/mock_server/fixtures.dart';
import '../../tool/mock_server/server.dart';
import '../support/alerts_channel.dart';
import '../support/call_fakes.dart';
import '../support/fakes.dart';

/// The Swift side as LinphoneEngine.swift has it today: `register` needs a
/// started Core, and `signed_out` forgets the account, stops the Core, and says
/// `cleared` and then the notice.
class _Swift extends VpLinphoneHostApi {
  bool core = false;
  bool account = false;
  int starts = 0;
  int registers = 0;
  String? prid;
  final updates = <String>[];

  @override
  Future<void> syncState() async {}
  @override
  Future<void> start() async {
    starts++;
    core = true;
  }

  @override
  Future<void> stop() async => core = account = false;
  @override
  Future<void> unregister() async => account = false;
  @override
  Future<void> updatePush(String provider, String prid, String param) async {
    if (!account) throw PlatformException(code: 'not_registered');
    updates.add([provider, prid, param].join(' '));
  }

  @override
  Future<bool> pushTokenUnsent() async => false;
  @override
  Future<void> markPushTokenSent() async {}
  @override
  Future<List<PushMsg>> takePendingPushes() async => [];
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
  ) async {
    if (!core) {
      throw PlatformException(
        code: 'invalid_state',
        message: 'Engine not started',
      );
    }
    account = true;
    registers++;
    prid = pushPrid;
  }

  void signedOutPush(VpLinphoneEngine engine) {
    core = account = false;
    engine.events.onRegistration(RegistrationMsg(state: RegStateMsg.cleared));
    engine.events.onPush(PushMsg(type: PushTypeMsg.signedOut, pushId: 'late'));
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel(PushKitTokenSource.channelName);
  late _Swift swift;
  late VpLinphoneEngine engine;
  late StreamController<void> resumes;
  late ProviderContainer c;
  late MockServer server;
  late _Phones phones;
  var tokenAsks = 0;
  final lines = <int>[];

  /// PushKit's, as Swift answers it.
  String? token;

  Future<void> settle() async {
    await pumpEventQueue(times: 50);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await pumpEventQueue(times: 50);
  }

  setUp(() async {
    HttpOverrides.global = null;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tokenAsks = 0;
    token = null;
    lines.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'userLines') {
        lines.add((call.arguments as Map)['count'] as int);
      }
      if (call.method != 'voipToken') return null;
      tokenAsks++;
      return token == null ? null : {'token': token};
    });
    SharedPreferences.setMockInitialValues({});
    server = await MockServer.start(port: 0);
    addTearDown(server.close);
    swift = _Swift();
    engine = VpLinphoneEngine(hostApi: swift);
    resumes = StreamController<void>.broadcast();
    addTearDown(resumes.close);
    c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        callEngineProvider.overrideWithValue(engine),
        micPermissionProvider.overrideWithValue(FakeMic(granted: true)),
        appResumesProvider.overrideWithValue(resumes.stream),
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
    phones = _Phones();
    c.read(dioProvider).interceptors.add(phones);
    c.read(engineSessionProvider);
    c.read(pushHandlerProvider);
    c.read(authProvider);
    await pumpEventQueue();
    await c.read(authProvider.notifier).completeWithQr(SignInFixtures.qrToken);
    await settle();
    expect(swift.account, isTrue, reason: 'signed in and registered');
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  // A `signed_out` for an earlier sign-in, with no deviceId (today's platform).
  // The server says this session is good, so the phone must ring again.
  test(
    'a late signed_out: the signed-in phone registers again by itself',
    () async {
      lines.clear();
      swift.signedOutPush(engine);
      await settle();
      expect(c.read(authProvider), isA<SignedIn>());
      expect(swift.core && swift.account, isTrue);
      expect(swift.registers, 2, reason: 'once, not once for each event');
      expect(lines, isNotEmpty, reason: 'the engine forgot those too');
    },
  );

  test('the same with no network: at the next return to the front', () async {
    phones.offline = true;
    swift.signedOutPush(engine);
    await settle();
    expect(swift.account, isFalse);
    phones.offline = false;
    resumes.add(null);
    await settle();
    expect(c.read(authProvider), isA<SignedIn>());
    expect(swift.account, isTrue);
  });

  // A run that is signing in: the notice lands after start() and before
  // register(), so register finds the engine stopped.
  test('a signed_out in the middle of a sign-in', () async {
    phones.onCredentials = () => swift.signedOutPush(engine);
    // Starts the run, as a new sign-in does.
    swift.signedOutPush(engine);
    await settle();
    await settle();
    expect(phones.onCredentials, isNull, reason: 'it did land there');
    expect(c.read(authProvider), isA<SignedIn>());
    expect(swift.core && swift.account, isTrue);
  });

  test('a real sign-out does not register again', () async {
    final before = swift.registers;
    await c.read(authProvider.notifier).signOut();
    engine.events.onRegistration(RegistrationMsg(state: RegStateMsg.cleared));
    await settle();
    expect(swift.registers, before);
    expect(swift.account, isFalse);
  });

  // The first sign-in got no VoIP token. The phone looks registered, and once
  // it is in the background nothing can ring it.
  test('a phone with no VoIP token asks again at the front, and a late one '
      'goes into the contact and to the platform', () async {
    final before = tokenAsks;
    expect(before, greaterThan(0));
    expect(swift.prid, isNull);
    token = apnsToken('ab12');
    phones.refusePut = true;
    resumes.add(null);
    await settle();
    expect(tokenAsks, before + 1);
    expect(swift.updates, ['apns ${apnsToken('ab12')} $_param']);
    expect(swift.registers, 1, reason: 'the same account, registered again');
    expect(server.lastPushToken, isNull);
    // The platform couldn't be reached with it: sent again.
    phones.refusePut = false;
    resumes.add(null);
    await settle();
    expect(server.lastPushToken, apnsToken('ab12'));
    expect(tokenAsks, before + 1, reason: 'it has one');
  });

  // The API answers 400: the same token would get the same answer each time.
  test('a VoIP token the platform refuses is sent once, and the phone stays '
      'registered', () async {
    token = apnsToken('ab12');
    phones.puts = 0;
    phones.refusePutWith = 400;
    resumes.add(null);
    await settle();
    expect(phones.puts, 1);
    for (var i = 0; i < 3; i++) {
      resumes.add(null);
      await settle();
    }
    expect(phones.puts, 1);
    expect(swift.registers, 1);
    expect(swift.account, isTrue);
  });

  // The first person's PUT is slow, and its answer comes after the second has
  // signed in. It says nothing about the second one's.
  test(
    "the first person's late answer doesn't count as the second's token",
    () async {
      token = apnsToken('ab12');
      phones.puts = 0;
      final late = phones.holdPut = Completer<void>();
      resumes.add(null);
      await settle();
      expect(phones.puts, 1);
      await c.read(authProvider.notifier).signOut();
      phones.refusePut = true;
      final again = c.read(authProvider.notifier);
      await again.requestEmail(SignInFixtures.advancedEmail);
      await again.completeWithCode(SignInFixtures.code);
      await settle();
      expect(swift.account, isTrue);
      final before = phones.puts;
      expect(
        before,
        greaterThan(1),
        reason: "the second one's didn't get through",
      );
      late.complete();
      await settle();
      phones.refusePut = false;
      resumes.add(null);
      await settle();
      expect(phones.puts, before + 1);
    },
  );

  // IOS-29. Caller IDs, without the entry that hides the number.
  test('the engine is told how many numbers the user has', () async {
    expect(lines, isNotEmpty);
    expect(lines.toSet(), {phones.callerIds});
  });
}

// Not a real Team ID.
const _param = 'TEAMID0000.au.com.voiceplatform.app.voip';

/// The platform once it has APNs, and a network that comes and goes.
class _Phones extends Interceptor {
  bool offline = false;
  bool refusePut = false;

  /// The API's own answer to each push token, when set.
  int? refusePutWith;
  int puts = 0;
  int callerIds = -1;

  /// Holds back the answer to the next push token.
  Completer<void>? holdPut;

  /// Once, as the next credentials arrive.
  void Function()? onCredentials;

  @override
  void onRequest(RequestOptions o, RequestInterceptorHandler h) {
    final put = o.path.endsWith('push-token');
    if (put) puts++;
    if (put && refusePutWith != null) {
      return h.reject(
        DioException.badResponse(
          statusCode: refusePutWith!,
          requestOptions: o,
          response: Response(requestOptions: o, statusCode: refusePutWith),
        ),
      );
    }
    if (offline || (refusePut && o.path.endsWith('push-token'))) {
      return h.reject(
        DioException.connectionError(requestOptions: o, reason: 'test'),
      );
    }
    h.next(o);
  }

  @override
  void onResponse(Response<Object?> r, ResponseInterceptorHandler h) {
    final data = r.data;
    final hold = holdPut;
    if (hold != null && r.requestOptions.path.endsWith('push-token')) {
      holdPut = null;
      hold.future.then((_) => h.next(r));
      return;
    }
    if (r.requestOptions.path.endsWith('sip-credentials') && data is Map) {
      data['pushParam'] = _param;
      final now = onCredentials;
      onCredentials = null;
      now?.call();
    }
    if (r.requestOptions.path.endsWith('caller-ids') && data is List) {
      callerIds = data.where((e) => (e as Map)['value'] != 'withheld').length;
    }
    h.next(r);
  }
}
