// The iPhone's push token: PushKit over a channel, no Firebase, and no push
// parameters until the platform serves an APNs one.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vp_linphone/vp_linphone.dart';

// Not a real Team ID.
const _param = 'TEAMID0000.au.com.voiceplatform.app.voip';

/// A token of the contract's shape that begins with [start].
String hex(String start) => start.padRight(64, '0');

class _Engine implements CallEngine {
  final updates = <PushParams>[];
  @override
  Future<void> updatePush(PushParams push) async => updates.add(push);
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel(PushKitTokenSource.channelName);
  final firebase = <String>[];

  void answer(Object? Function()? reply) =>
      messenger.setMockMethodCallHandler(channel, reply == null ? null : (_) async => reply());

  Future<void> native(Object? args) => messenger.handlePlatformMessage(
    channel.name,
    const StandardMethodCodec().encodeMethodCall(MethodCall('onVoipToken', args)),
    (_) {},
  );

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    firebase.clear();
    for (final name in ['plugins.flutter.io/firebase_messaging', 'plugins.flutter.io/firebase_core']) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (c) async {
        firebase.add(c.method);
        return null;
      });
    }
    for (final m in ['initializeCore', 'initializeApp', 'optionsFromResource']) {
      messenger.setMockMessageHandler('dev.flutter.pigeon.firebase_core_platform_interface.FirebaseCoreHostApi.$m', (
        _,
      ) async {
        firebase.add(m);
        return null;
      });
    }
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    answer(null);
  });

  test('a token that comes while the last one is asked for is kept', () async {
    answer(() => {'token': hex('ab12'), 'environment': 'sandbox'});
    final tokens = VpPushTokens(engine: _Engine());
    await tokens.start();
    // The next sign-in asks again, and PushKit brings a new one before the answer.
    final late = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (_) async {
      await late.future;
      return {'token': hex('ab12'), 'environment': 'sandbox'};
    });
    final asked = tokens.start();
    await native({'token': hex('cd34'), 'environment': 'sandbox'});
    await pumpEventQueue();
    late.complete();
    expect(await asked, hex('cd34'));
    expect(tokens.current, hex('cd34'));
    await tokens.dispose();
  });

  test('the token, its environment and kind; Firebase is never touched', () async {
    answer(() => {'token': hex('ab12'), 'environment': 'sandbox'});
    final tokens = VpPushTokens(engine: _Engine());
    expect(tokens.isApns, isTrue);
    expect(await tokens.start(), hex('ab12'));
    tokens.usePlatformParam(_param);
    final p = tokens.registerParams(hex('ab12'))!;
    expect([p.provider, p.prid, p.param], ['apns', hex('ab12'), _param]);
    final t = tokens.forApi(hex('ab12'))!;
    expect(
      [t.provider, t.token, t.environment, t.kind],
      [VpPushProvider.apns, hex('ab12'), VpPushEnvironment.sandbox, VpPushKind.voip],
    );
    expect('$t', isNot(contains('ab12')));
    expect(firebase, isEmpty);
    await tokens.dispose();
  });

  test('until the platform serves an APNs param: no push, and no token sent', () async {
    answer(() => {'token': hex('ab12'), 'environment': 'production'});
    final engine = _Engine();
    final tokens = VpPushTokens(engine: engine);
    await tokens.start();
    for (final param in [null, '', 'voiceplatform-app', 'TEAMID0000.au.com.voiceplatform.app']) {
      tokens.usePlatformParam(param);
      expect(tokens.registerParams(hex('ab12')), isNull, reason: '$param');
      expect(tokens.forApi(hex('ab12')), isNull, reason: '$param');
    }
    await native({'token': hex('cd34'), 'environment': 'production'});
    expect(tokens.current, hex('cd34'));
    expect(engine.updates, isEmpty);
    await tokens.dispose();
  });

  test('a token that comes late reaches the contact and the app', () async {
    answer(() => null);
    final engine = _Engine();
    final tokens = VpPushTokens(engine: engine);
    expect(await tokens.start(), isNull);
    tokens.usePlatformParam(_param);
    expect(tokens.registerParams(tokens.current), isNull);
    final got = <String>[];
    tokens.tokens.listen(got.add);
    await native({'token': hex('ef56'), 'environment': 'production'});
    await pumpEventQueue();
    expect(engine.updates.single.prid, hex('ef56'));
    expect(got, [hex('ef56')]);
    expect(tokens.forApi(hex('ef56'))!.environment, VpPushEnvironment.production);
    await tokens.dispose();
  });

  test('with no token it asks again, and what comes then is a late token', () async {
    answer(() => null);
    final engine = _Engine();
    final tokens = VpPushTokens(engine: engine);
    await tokens.start();
    tokens.usePlatformParam(_param);
    final got = <String>[];
    tokens.tokens.listen(got.add);
    await tokens.askAgain();
    expect(got, isEmpty);
    answer(() => {'token': hex('ab12'), 'environment': 'production'});
    await tokens.askAgain();
    await pumpEventQueue();
    expect(engine.updates.single.prid, hex('ab12'));
    expect(got, [hex('ab12')]);
    // It has one now.
    answer(() => throw StateError('not asked'));
    await tokens.askAgain();
    await tokens.dispose();
  });

  test('a token iOS withdrew is forgotten, and the same one may come back', () async {
    answer(() => {'token': hex('ab12'), 'environment': 'production'});
    final engine = _Engine();
    final tokens = VpPushTokens(engine: engine);
    await tokens.start();
    tokens.usePlatformParam(_param);
    await native(null);
    await pumpEventQueue();
    expect(tokens.current, isNull);
    expect(tokens.registerParams(tokens.current), isNull);
    await native({'token': hex('ab12'), 'environment': 'production'});
    await pumpEventQueue();
    expect(tokens.current, hex('ab12'));
    expect(engine.updates.single.prid, hex('ab12'));
    await tokens.dispose();
  });

  test('how many lines the user has goes over the same channel', () async {
    final told = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (c) async {
      told.add([c.method, c.arguments]);
      return null;
    });
    await VpLinphoneEngine().userHasLines(2);
    expect(told, [
      [
        'userLines',
        {'count': 2},
      ],
    ]);
    answer(null);
    await VpLinphoneEngine().userHasLines(2);
  });

  test('whether a push has a call on the screen', () async {
    answer(() => true);
    expect(await VpLinphoneEngine().hasPushedCall(), isTrue);
    answer(() => null);
    expect(await VpLinphoneEngine().hasPushedCall(), isFalse);
    // An older iOS side: no answer is no call.
    answer(null);
    expect(await VpLinphoneEngine().hasPushedCall(), isFalse);
    answer(() => throw PlatformException(code: 'x'));
    expect(await VpLinphoneEngine().hasPushedCall(), isFalse);
  });

  test('the kept account registers for the device that is signed in', () async {
    final told = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (c) async {
      told.add([c.method, c.arguments]);
      return true;
    });
    expect(await VpLinphoneEngine().registerStored('d1'), isTrue);
    expect(told, [
      [
        'registerStored',
        {'deviceId': 'd1'},
      ],
    ]);
    answer(null);
    expect(await VpLinphoneEngine().registerStored('d1'), isFalse, reason: 'an older iOS side');
  });

  test('whether iOS has the app in the background', () async {
    answer(() => true);
    expect(await VpLinphoneEngine().inBackground(), isTrue);
    for (final reply in <Object? Function()?>[() => null, null, () => throw PlatformException(code: 'x')]) {
      answer(reply);
      expect(await VpLinphoneEngine().inBackground(), isFalse, reason: 'never a reason to wait');
    }
  });

  test('a line for the call log goes over the same channel', () async {
    final told = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (c) async {
      told.add([c.method, c.arguments]);
      return null;
    });
    await VpLinphoneEngine.addToCallLog('api: GET /me failed', signingIn: true);
    expect(told, [
      [
        'logLine',
        {'line': 'api: GET /me failed', 'signingIn': true},
      ],
    ]);
    for (final reply in <Object? Function()?>[null, () => throw PlatformException(code: 'x')]) {
      answer(reply);
      await VpLinphoneEngine.addToCallLog('api: GET /me failed', signingIn: true);
    }
  });

  test('64 to 200 hex characters are a token', () async {
    for (final n in [64, 160, 200]) {
      answer(() => {'token': 'a' * n});
      final tokens = VpPushTokens(engine: _Engine());
      expect(await tokens.start(), 'a' * n);
      await tokens.dispose();
    }
  });

  test('no native side, an error or rubbish: no token, no throw', () async {
    for (final reply in <Object? Function()?>[
      null,
      () => throw PlatformException(code: 'x'),
      () => {'token': ''},
      () => {'token': 'not hex'},
      () => {'token': 'ab12'},
      () => {'token': 'a' * 63},
      () => {'token': 'a' * 201},
      () => {'token': 'g' * 64},
      () => <String, Object?>{},
    ]) {
      answer(reply);
      final tokens = VpPushTokens(engine: _Engine());
      expect(await tokens.start(), isNull);
      await native(null);
      await native('x');
      expect(tokens.current, isNull);
      await tokens.dispose();
    }
  });

  test('FirebasePushTokenSource never starts Firebase on an iPhone; on Android it does', () async {
    expect(await FirebasePushTokenSource().currentToken(), isNull);
    expect(await FirebasePushTokenSource().tokenRefresh.toList(), isEmpty);
    expect(firebase, isEmpty);
    // The same fake sees it on Android, so the check above can fail.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await FirebasePushTokenSource().currentToken();
    expect(firebase, isNotEmpty);
  });

  test('Android stays on FCM whatever the platform serves', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final tokens = VpPushTokens(engine: _Engine())..usePlatformParam(_param);
    expect(tokens.isApns, isFalse);
    final p = tokens.registerParams('t')!;
    expect([p.provider, p.prid, p.param], ['fcm', 't', 'voiceplatform-app']);
    final t = tokens.forApi('t')!;
    expect([t.provider, t.environment, t.kind], [VpPushProvider.fcm, null, null]);
    expect(tokens.registerParams(null), isNull);
  });

  test('a call its push has announced, beside the token on one channel', () async {
    final engine = VpLinphoneEngine();
    var came = 0;
    final sub = engine.callsComing.listen((_) => came++);
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('onCallComing')),
      (_) {},
    );
    await native({'token': hex('ab12')});
    expect(came, 1);
    await sub.cancel();
  });
}
