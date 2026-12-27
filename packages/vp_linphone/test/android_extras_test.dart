import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vp_linphone/src/messages.g.dart';
import 'package:vp_linphone/vp_linphone.dart';

class _Host extends VpLinphoneHostApi {
  int syncs = 0;
  List<PushMsg> pending = [];
  UiRequestMsg? ui;
  final List<String> calls = [];

  @override
  Future<void> syncState() async => syncs++;
  @override
  Future<List<PushMsg>> takePendingPushes() async => pending;
  @override
  Future<UiRequestMsg?> takeUiRequest() async => ui;
  @override
  Future<BatteryMsg> batteryStatus() async =>
      BatteryMsg(ignoringOptimizations: false, lateWakesLastWeek: 2, manufacturer: 'samsung');
  @override
  Future<bool> canUseFullScreenIntent() async => false;
  bool locked = false;
  @override
  Future<bool> isKeyguardLocked() async => locked;
  bool movedToBack = false;
  @override
  Future<bool> moveToBackAfterCall() async {
    calls.add('moveToBack');
    return movedToBack;
  }

  @override
  Future<void> openBatteryOptimizationSettings() async => calls.add('battery');
  @override
  Future<void> openFullScreenIntentSettings() async => calls.add('fsi');
  @override
  Future<void> updatePush(String provider, String prid, String param) async => calls.add('updatePush $prid');
  bool unsent = false;
  @override
  Future<bool> pushTokenUnsent() async => unsent;
  @override
  Future<void> markPushTokenSent() async {
    unsent = false;
    calls.add('markPushTokenSent');
  }
}

class _Tokens implements PushTokenSource {
  final refresh = StreamController<String>();
  @override
  Future<String?> currentToken() async => 'token-1';
  @override
  Stream<String> get tokenRefresh => refresh.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Host host;
  late VpLinphoneEngine engine;

  setUp(() {
    host = _Host();
    engine = VpLinphoneEngine(hostApi: host);
  });

  test('a new engine asks the platform side to catch up (push wake before Flutter)', () async {
    await pumpEventQueue();
    expect(host.syncs, 1);
  });

  test('app pushes reach the stream; call pushes never do', () async {
    final got = <VpPushMessage>[];
    final sub = engine.pushMessages.listen(got.add);
    engine.events.onPush(PushMsg(type: PushTypeMsg.voicemail, pushId: 'p1', sentAt: '2026-10-28T00:00:00Z'));
    engine.events.onPush(PushMsg(type: PushTypeMsg.signedOut, pushId: 'p2'));
    engine.events.onPush(PushMsg(type: PushTypeMsg.incomingCall, pushId: 'p3'));
    await pumpEventQueue();
    expect(got.map((p) => p.type), [VpPushType.voicemail, VpPushType.signedOut]);
    expect(got.first.sentAt, DateTime.utc(2026, 10, 28));
    await sub.cancel();
  });

  test('pending pushes from while the app was not running', () async {
    host.pending = [PushMsg(type: PushTypeMsg.message, pushId: 'a'), PushMsg(type: PushTypeMsg.config, pushId: 'b')];
    final p = await engine.takePendingPushes();
    expect(p.map((m) => '${m.type.name}:${m.pushId}'), ['message:a', 'config:b']);
  });

  test('UI requests: the stream and the launch request', () async {
    final got = <VpUiRequest>[];
    final sub = engine.uiRequests.listen(got.add);
    engine.events.onUiRequest(UiRequestMsg(kind: UiRequestKindMsg.showIncoming, callId: 'call-1'));
    engine.events.onUiRequest(UiRequestMsg(kind: UiRequestKindMsg.showCall, callId: 'call-1'));
    await pumpEventQueue();
    expect(got, const [
      VpUiRequest(VpUiRequestKind.showIncoming, 'call-1'),
      VpUiRequest(VpUiRequestKind.showCall, 'call-1'),
    ]);
    expect(await engine.takeUiRequest(), isNull);
    host.ui = UiRequestMsg(kind: UiRequestKindMsg.showIncoming, callId: 'call-2');
    expect(await engine.takeUiRequest(), const VpUiRequest(VpUiRequestKind.showIncoming, 'call-2'));
    await sub.cancel();
  });

  test('a tapped notice on an iPhone is never taken for a call', () async {
    host.ui = UiRequestMsg(kind: UiRequestKindMsg.showVoicemail, callId: '');
    expect(await engine.takeUiRequest(), const VpUiRequest(VpUiRequestKind.showVoicemail, ''));
    final got = <VpUiRequest>[];
    final sub = engine.uiRequests.listen(got.add);
    engine.events.onUiRequest(UiRequestMsg(kind: UiRequestKindMsg.showMessages, callId: ''));
    await pumpEventQueue();
    expect(got, const [VpUiRequest(VpUiRequestKind.showMessages, '')]);
    await sub.cancel();
  });

  test('a call and a tapped notice, both waiting: the call first, then the tap', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const call = VpUiRequest(VpUiRequestKind.showCall, 'call-5');
    const tap = VpUiRequest(VpUiRequestKind.showVoicemail, '');
    final callMsg = UiRequestMsg(kind: UiRequestKindMsg.showCall, callId: 'call-5');
    final tapMsg = UiRequestMsg(kind: UiRequestKindMsg.showVoicemail, callId: '');
    // Both told before anything listens, whichever came last; or one told and
    // the other still with the native side.
    for (final (told, kept) in [
      ([callMsg, tapMsg], null),
      ([tapMsg, callMsg], null),
      ([callMsg], tapMsg),
      ([tapMsg], callMsg),
    ]) {
      told.forEach(engine.events.onUiRequest);
      host.ui = kept;
      final got = <VpUiRequest>[];
      final sub = engine.uiRequests.listen(got.add);
      expect(await engine.takeUiRequest(), call);
      expect(got, isEmpty, reason: 'the call is dealt with first');
      await pumpEventQueue();
      expect(got, const [tap]);
      host.ui = null;
      expect(await engine.takeUiRequest(), isNull);
      await sub.cancel();
    }
  });

  test('a cold start: a request before anything listens is kept for takeUiRequest', () async {
    // The full-screen intent brought the app up; the screens haven't subscribed yet.
    engine.events.onUiRequest(UiRequestMsg(kind: UiRequestKindMsg.showIncoming, callId: 'call-3'));
    await pumpEventQueue();
    host.ui = null;
    expect(await engine.takeUiRequest(), const VpUiRequest(VpUiRequestKind.showIncoming, 'call-3'));
    // Once only.
    expect(await engine.takeUiRequest(), isNull);
    // With a listener it goes live and isn't kept.
    final got = <VpUiRequest>[];
    final sub = engine.uiRequests.listen(got.add);
    engine.events.onUiRequest(UiRequestMsg(kind: UiRequestKindMsg.showIncoming, callId: 'call-4'));
    await pumpEventQueue();
    expect(got, const [VpUiRequest(VpUiRequestKind.showIncoming, 'call-4')]);
    expect(await engine.takeUiRequest(), isNull);
    await sub.cancel();
  });

  test('full-screen intent refused: stream, check and settings', () async {
    final got = <String>[];
    final sub = engine.fullScreenIntentDenied.listen(got.add);
    engine.events.onFullScreenIntentDenied('call-1');
    await pumpEventQueue();
    expect(got, ['call-1']);
    expect(await engine.canUseFullScreenIntent(), isFalse);
    await engine.openFullScreenIntentSettings();
    expect(host.calls, ['fsi']);
    await sub.cancel();
  });

  test('the lock screen as the platform side reports it (FU69)', () async {
    expect(await engine.isKeyguardLocked(), isFalse);
    host.locked = true;
    expect(await engine.isKeyguardLocked(), isTrue);
  });

  test('back to the app in front when the call rang: the platform side decides (B989)', () async {
    expect(await engine.moveToBackAfterCall(), isFalse);
    host.movedToBack = true;
    expect(await engine.moveToBackAfterCall(), isTrue);
    expect(host.calls.where((c) => c == 'moveToBack'), hasLength(2));
  });

  test('battery status for the Me card, and the settings link', () async {
    final b = await engine.batteryStatus();
    expect(b.ignoringOptimizations, isFalse);
    expect(b.lateWakesLastWeek, 2);
    expect(b.manufacturer, 'samsung');
    await engine.openBatteryOptimizationSettings();
    expect(host.calls, ['battery']);
  });

  group('push tokens', () {
    test('start gives the token and the RFC 8599 params', () async {
      final tokens = VpPushTokens(engine: engine, source: _Tokens());
      expect(await tokens.start(), 'token-1');
      final p = VpPushTokens.paramsFor('token-1');
      expect([p.provider, p.prid, p.param], ['fcm', 'token-1', 'voiceplatform-app']);
    });

    test('a refresh updates the engine without dropping calls and tells the app', () async {
      final source = _Tokens();
      final tokens = VpPushTokens(engine: engine, source: source);
      await tokens.start();
      final got = <String>[];
      final sub = tokens.tokens.listen(got.add);
      source.refresh
        ..add('token-1') // same as now: nothing
        ..add('token-2');
      await pumpEventQueue();
      expect(host.calls, ['updatePush token-2']);
      expect(got, ['token-2']);
      expect(tokens.current, 'token-2');
      await sub.cancel();
      await tokens.dispose();
    });

    test('not registered yet: the token is still passed on for the API', () async {
      final source = _Tokens();
      final failing = _FailingEngine();
      final tokens = VpPushTokens(engine: failing, source: source);
      await tokens.start();
      final got = <String>[];
      final sub = tokens.tokens.listen(got.add);
      source.refresh.add('token-3');
      await pumpEventQueue();
      expect(got, ['token-3']);
      await sub.cancel();
    });
  });

  test('the token ledger is the native "not yet sent to the API" flag', () async {
    final tokens = VpPushTokens(engine: engine, source: _Tokens());
    expect(await tokens.tokenUnsent(), isFalse);
    host.unsent = true;
    expect(await tokens.tokenUnsent(), isTrue);
    await tokens.markTokenSent();
    expect(host.calls, contains('markPushTokenSent'));
    expect(await tokens.tokenUnsent(), isFalse);
    await tokens.dispose();
  });

  test('without the Linphone engine there is no ledger: nothing is unsent', () async {
    final tokens = VpPushTokens(engine: _FailingEngine(), source: _Tokens());
    expect(await tokens.tokenUnsent(), isFalse);
    await tokens.markTokenSent();
    await tokens.dispose();
  });
}

class _FailingEngine implements CallEngine {
  @override
  Future<void> updatePush(PushParams push) async => throw const NotRegistered();
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
