// Ordinary notifications on an iPhone: the `voiceplatform/push` methods of
// docs/ios/NOTIFICATIONS.md section 8, beside PushKit's on the same channel.
import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vp_linphone/vp_linphone.dart';

/// A token of the contract's shape that begins with [start].
String hex(String start) => start.padRight(64, '0');

class _Engine implements CallEngine {
  @override
  Future<void> updatePush(PushParams push) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel(PushKitTokenSource.channelName);
  final asked = <MethodCall>[];

  void answer(Map<String, Object? Function()> replies) {
    for (final c in [channel, VpAlerts.microphoneChannel]) {
      messenger.setMockMethodCallHandler(c, (call) async {
        // Swift has the microphone's method on its own channel, and only there.
        expect(call.method == 'takeMicrophoneRequest', c.name == 'voiceplatform/microphone');
        asked.add(call);
        final reply = replies[call.method];
        if (reply == null) throw MissingPluginException();
        return reply();
      });
    }
  }

  Future<void> native(String method, Object? args, [MethodChannel on = channel]) => messenger.handlePlatformMessage(
    on.name,
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
    (_) {},
  );

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    asked.clear();
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(VpAlerts.microphoneChannel, null);
  });

  test('each method, its arguments and its answer', () async {
    answer({
      'alertToken': () => {'token': hex('ab12'), 'environment': 'sandbox', 'kind': 'alert'},
      'alertStep': () => 'explain',
      'alertStatus': () => 'refused',
      'askAlerts': () => true,
      'openAlertSettings': () => null,
      'setBadge': () => null,
      'takeMicrophoneRequest': () => true,
    });
    final alerts = VpAlerts();
    addTearDown(alerts.close);
    final t = (await alerts.token())!;
    expect(
      [t.provider, t.token, t.environment, t.kind],
      [VpPushProvider.apns, hex('ab12'), VpPushEnvironment.sandbox, VpPushKind.alert],
    );
    expect('$t', isNot(contains('ab12')));
    expect(await alerts.step(VpAlertMoment.recents, callUp: false), VpAlertStep.explain);
    expect(await alerts.status(), VpAlertStatus.refused);
    expect(await alerts.ask(), isTrue);
    await alerts.openSettings();
    await alerts.setBadge(recents: 2, messages: 1, showsMessages: false);
    expect(await alerts.takeMicrophoneRequest(), isTrue);
    expect(
      asked.map((c) => (c.method, c.arguments)).toList().toString(),
      [
        ('alertToken', null),
        ('alertStep', {'moment': 'recents', 'callUp': false}),
        ('alertStatus', null),
        ('askAlerts', null),
        ('openAlertSettings', null),
        ('setBadge', {'recents': 2, 'messages': 1, 'showsMessages': false}),
        ('takeMicrophoneRequest', null),
      ].toString(),
    );
  });

  test('Swift says the microphone is needed', () async {
    final alerts = VpAlerts();
    var told = 0;
    alerts.microphoneNeeded.listen((_) => told++);
    await native('onMicrophoneNeeded', null, VpAlerts.microphoneChannel);
    await pumpEventQueue();
    expect(told, 1);
    await alerts.close();
  });

  test('the names Swift knows', () {
    expect(VpAlertMoment.values.map((m) => m.name), ['recents', 'messages', 'turnOn']);
    expect(VpAlertStep.values.map((m) => m.name), ['nothing', 'explain', 'systemPrompt', 'openSettings']);
    expect(VpAlertStatus.values.map((m) => m.name), ['notAsked', 'refused', 'allowed']);
  });

  test('no native side, an error or rubbish: nothing is shown, no throw', () async {
    for (final replies in <Map<String, Object? Function()>>[
      {},
      {
        for (final m in ['alertToken', 'alertStep', 'alertStatus', 'askAlerts', 'takeMicrophoneRequest'])
          m: () => throw PlatformException(code: 'x'),
      },
      {
        'alertToken': () => {'token': 'not hex'},
        'alertStep': () => 'later',
        'alertStatus': () => 'later',
        'askAlerts': () => null,
        'takeMicrophoneRequest': () => null,
      },
    ]) {
      answer(replies);
      final alerts = VpAlerts();
      expect(await alerts.token(), isNull);
      expect(await alerts.step(VpAlertMoment.messages, callUp: false), VpAlertStep.nothing);
      expect(await alerts.status(), isNull);
      expect(await alerts.ask(), isFalse);
      expect(await alerts.takeMicrophoneRequest(), isFalse);
      await alerts.openSettings();
      await alerts.setBadge(recents: 0, messages: 0, showsMessages: true);
      await alerts.close();
    }
  });

  for (final alertsFirst in [true, false]) {
    test('both tokens share the channel, ${alertsFirst ? 'alerts' : 'PushKit'} first', () async {
      answer({'voipToken': () => null, 'alertToken': () => null});
      late VpAlerts alerts;
      late VpPushTokens calls;
      if (alertsFirst) {
        alerts = VpAlerts();
        calls = VpPushTokens(engine: _Engine());
      } else {
        calls = VpPushTokens(engine: _Engine());
        alerts = VpAlerts();
      }
      await calls.start();
      final alertTokens = <String>[], callTokens = <String>[];
      alerts.tokens.listen((t) => alertTokens.add(t.token));
      calls.tokens.listen(callTokens.add);
      await native('onAlertToken', {'token': hex('aa11'), 'kind': 'alert'});
      await native('onVoipToken', {'token': hex('bb22')});
      await native('onAlertToken', 'rubbish');
      await pumpEventQueue();
      expect(alertTokens, [hex('aa11')]);
      expect(callTokens, [hex('bb22')], reason: "the alert token never reaches the calls' side");
      expect(calls.current, hex('bb22'));
      // One going away leaves the other listening.
      await alerts.close();
      await native('onVoipToken', {'token': hex('cc33')});
      await pumpEventQueue();
      expect(calls.current, hex('cc33'));
      await calls.dispose();
    });
  }

  test("the engine's own two on the microphone's channel", () async {
    final engine = VpLinphoneEngine();
    final asked = <MethodCall>[];
    // Android has nobody there.
    await engine.refuseNewCalls(true);
    expect(await engine.hasOtherCall(), isFalse);
    messenger.setMockMethodCallHandler(VpAlerts.microphoneChannel, (call) async {
      asked.add(call);
      return null;
    });
    await engine.refuseNewCalls(true);
    await engine.refuseNewCalls(false);
    expect([for (final c in asked) (c.method, c.arguments)], [('refuseNewCalls', true), ('refuseNewCalls', false)]);

    // A call that isn't ours: not known counts as one.
    for (final (Object? answer, bool other) in [
      (true, true),
      (false, false),
      (null, false),
      (PlatformException(code: 'x'), true),
    ]) {
      messenger.setMockMethodCallHandler(
        VpAlerts.microphoneChannel,
        (call) async => answer is PlatformException ? throw answer : answer,
      );
      expect(await engine.hasOtherCall(), other, reason: '$answer');
    }

    final alerts = VpAlerts();
    final failures = <VpCommandFailure>[];
    final sub = engine.commandFailures.listen(failures.add);
    var microphone = 0;
    alerts.microphoneNeeded.listen((_) => microphone++);
    await native('onCommandFailed', {'callId': 'call-1', 'command': 'resume'}, VpAlerts.microphoneChannel);
    await native('onCommandFailed', {
      'callId': 'call-2',
      'command': 'merge',
      'reason': 'merge_same_number',
    }, VpAlerts.microphoneChannel);
    await native('onCommandFailed', {'callId': 'call-1', 'command': 'dance'}, VpAlerts.microphoneChannel);
    await native('onMicrophoneNeeded', null, VpAlerts.microphoneChannel);
    await pumpEventQueue();
    expect(
      [for (final f in failures) (f.callId, f.command, f.reason)],
      [('call-1', VpCommand.resume, null), ('call-2', VpCommand.merge, VpMergeRefusal.sameNumber)],
    );
    expect(microphone, 1, reason: 'both listen on one channel');
    await sub.cancel();
    await alerts.close();
  });
}
