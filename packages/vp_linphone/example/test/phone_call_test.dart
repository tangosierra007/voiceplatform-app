import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vp_linphone_example/phone_call.dart';

class _Engine implements CallEngine {
  final reg = StreamController<RegistrationEvent>.broadcast(sync: true);
  final call_ = StreamController<CallSnapshot>.broadcast(sync: true);
  final audio_ = StreamController<AudioState>.broadcast(sync: true);
  final did = <String>[];

  @override
  Future<void> setMuted(bool muted) async => did.add('muted $muted');
  @override
  Future<void> hold(String callId) async => did.add('hold $callId');
  @override
  Future<void> resume(String callId) async => did.add('resume $callId');

  @override
  Stream<AudioState> get audio => audio_.stream;
  @override
  Future<void> setAudioRoute(AudioRoute route) async => did.add('route ${route.name}');
  @override
  Future<Uint8List> exportLastCallLog() async => Uint8List(3);
  @override
  Stream<RegistrationEvent> get registration => reg.stream;
  @override
  Stream<CallSnapshot> get calls => call_.stream;
  @override
  Future<void> start() async => did.add('start');
  @override
  Future<void> register(SipAccount account) async => did.add('register ${account.authUsername}');
  @override
  Future<String> call(String number, {String? callerId}) async {
    did.add('call $number');
    return 'c1';
  }

  @override
  Future<void> hangup(String callId) async => did.add('hangup $callId');
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

const _users =
    '{"domain": "bench.voiceplatform.test", "outboundProxy": "sip:localhost:5061;transport=tls", "users": ['
    '{"name": "app1", "authUsername": "app1", "password": "planted-password-1", "displayName": "Mia Chen", '
    '"instanceId": "urn:uuid:11111111-2222-4333-8444-555555555555", "expiresSeconds": 3600}]}';

CallSnapshot _snapshot(
  CallState state, {
  String id = 'c1',
  CallDirection direction = CallDirection.outgoing,
  bool muted = false,
  EndReason? end,
}) => CallSnapshot(
  id: id,
  direction: direction,
  state: state,
  muted: muted,
  remoteNumber: echoNumber,
  encrypted: state == CallState.connected,
  endReason: end,
);

void main() {
  late _Engine engine;
  late List<String> notes;
  setUp(() {
    engine = _Engine();
    notes = [];
  });

  Future<void> open(
    WidgetTester tester, {
    String? users = _users,
    bool microphone = true,
    Map<String, bool>? inSystem,
    Object? refusal,
  }) async {
    await tester.pumpWidget(
      PhoneCallApp(
        engine: engine,
        readUser: () async => users == null ? null : parseBenchUser(users),
        askMicrophone: () async {
          engine.did.add('microphone');
          return microphone;
        },
        keepLog: (log) async => engine.did.add('log of ${log.length} bytes'),
        note: notes.add,
        systemHolds: inSystem == null ? null : () async => Map.of(inSystem),
        askSystem: inSystem == null
            ? null
            : (what, calls) async {
                if (refusal != null) throw refusal;
                engine.did.add('ask iOS: $what ${calls.join(' ')}');
              },
      ),
    );
    await tester.pump();
  }

  bool enabled(WidgetTester tester) => tester.widget<FilledButton>(find.byType(FilledButton)).onPressed != null;

  testWidgets('asks for the microphone, registers, calls the echo number and hangs up', (tester) async {
    await open(tester);
    expect(engine.did, ['microphone', 'start', 'register app1']);
    expect(enabled(tester), isFalse);

    engine.reg.add(const RegistrationEvent(RegistrationState.ok));
    await tester.pump();
    expect(find.text('Ready'), findsOneWidget);

    await tester.tap(find.text('Call $echoNumber'));
    engine.call_.add(_snapshot(CallState.connected));
    await tester.pump();
    expect(find.text('Call connected, encrypted'), findsOneWidget);

    await tester.tap(find.text('Sound: earpiece'));
    engine.audio_.add(
      const AudioState(route: AudioRoute.speaker, available: {AudioRoute.earpiece, AudioRoute.speaker}),
    );
    await tester.pump();
    await tester.tap(find.text('Sound: speaker'));

    await tester.tap(find.text('Hang up'));
    engine.call_.add(_snapshot(CallState.ended, end: EndReason.local));
    await tester.pump();
    expect(find.text('Call ended (local)'), findsOneWidget);
    expect(engine.did.skip(3), ['call 720', 'route speaker', 'route earpiece', 'hangup c1', 'log of 3 bytes']);
  });

  testWidgets('shows a call the bench makes', (tester) async {
    await open(tester);
    engine.call_.add(_snapshot(CallState.incoming, direction: CallDirection.incoming));
    await tester.pump();
    expect(find.text('Call incoming'), findsOneWidget);
    expect(find.text('Hang up'), findsOneWidget);
  });

  // Facts.swift reads this line, and its own check has the same text.
  testWidgets('tells the UI tests what every call is doing, in one line', (tester) async {
    await open(tester);
    expect(find.text('facts ready=no route=earpiece calls=0'), findsOneWidget);
    engine.reg.add(const RegistrationEvent(RegistrationState.ok));
    engine.call_
      ..add(_snapshot(CallState.heldByMe, direction: CallDirection.incoming))
      ..add(_snapshot(CallState.connected, id: 'c2', muted: true));
    await tester.pump();
    expect(
      find.text(
        'facts ready=yes route=earpiece calls=2 1:incoming:heldByMe:open:ios-none 2:outgoing:connected:muted:ios-none',
      ),
      findsOneWidget,
    );
    engine.call_.add(_snapshot(CallState.ended, end: EndReason.remote));
    await tester.pump();
    expect(find.text('facts ready=yes route=earpiece calls=1 2:outgoing:connected:muted:ios-none'), findsOneWidget);
    expect(notes, contains('call 1:outgoing:ended:open:ios-none:remote'));
    expect(notes.join(), isNot(contains(echoNumber)));
  });

  testWidgets('mutes and holds the call you can hear, and swaps two', (tester) async {
    await open(tester);
    for (final name in ['Mute', 'Hold', 'Swap']) {
      expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, name)).onPressed, isNull, reason: name);
    }
    engine.call_.add(_snapshot(CallState.connected));
    await tester.pump();
    await tester.tap(find.text('Mute'));
    engine.call_.add(_snapshot(CallState.connected, muted: true));
    await tester.pump();
    await tester.tap(find.text('Unmute'));
    await tester.tap(find.text('Hold'));
    engine.call_.add(_snapshot(CallState.heldByMe));
    await tester.pump();
    await tester.tap(find.text('Resume'));
    engine.call_.add(_snapshot(CallState.connected, id: 'c2'));
    await tester.pump();
    await tester.tap(find.text('Swap'));
    await tester.tap(find.text('Hang up'));
    await tester.pump();
    expect(engine.did.skip(3), [
      'muted true', 'muted false', 'hold c1', 'resume c1', 'hold c2', 'resume c1', 'hangup c2', //
    ]);
  });

  testWidgets("asks iOS for what Apple's buttons do, and shows what iOS has on hold", (tester) async {
    final inSystem = {'c1': false};
    await open(tester, inSystem: inSystem);
    engine.call_.add(_snapshot(CallState.connected));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.textContaining('1:outgoing:connected:open:ios-live'), findsOneWidget);
    await tester.tap(find.text('iOS mute'));
    await tester.tap(find.text('iOS hold'));
    inSystem['c1'] = true;
    engine.call_.add(_snapshot(CallState.heldByMe, muted: true));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.textContaining('1:outgoing:heldByMe:muted:ios-held'), findsOneWidget);
    await tester.tap(find.text('iOS unmute'));
    await tester.tap(find.text('iOS resume'));
    engine.call_.add(_snapshot(CallState.connected, id: 'c2'));
    await tester.pump();
    await tester.tap(find.text('iOS swap'));
    await tester.tap(find.text('iOS end'));
    expect(engine.did.skip(3), [
      'ask iOS: mute c1', 'ask iOS: hold c1', 'ask iOS: unmute c1', 'ask iOS: resume c1', //
      'ask iOS: swap c2 c1', 'ask iOS: end c2',
    ]);
    for (final id in ['c1', 'c2']) {
      engine.call_.add(_snapshot(CallState.ended, id: id, end: EndReason.local));
    }
    await tester.pump();
  });

  testWidgets('says so when iOS refuses', (tester) async {
    await open(
      tester,
      inSystem: {},
      refusal: PlatformException(code: 'iOS refused: 4'),
    );
    engine.call_.add(_snapshot(CallState.connected));
    await tester.pump();
    await tester.tap(find.text('iOS mute'));
    await tester.pump();
    expect(find.text('iOS mute failed (iOS refused: 4)'), findsOneWidget);
    expect(notes, contains('iOS mute failed (iOS refused: 4)'));
    engine.call_.add(_snapshot(CallState.ended, end: EndReason.local));
    await tester.pump();
  });

  testWidgets('without a bench user nothing starts', (tester) async {
    await open(tester, users: null);
    expect(engine.did, isEmpty);
    expect(find.text('No bench user on this phone'), findsOneWidget);
  });

  testWidgets('a broken user file is not quoted', (tester) async {
    await open(tester, users: _users.replaceFirst('"authUsername"', '"wrong"'));
    expect(find.textContaining('Could not start'), findsOneWidget);
    expect(find.textContaining('planted'), findsNothing);
  });

  testWidgets('without the microphone nothing starts', (tester) async {
    await open(tester, microphone: false);
    expect(engine.did, ['microphone']);
    expect(enabled(tester), isFalse);
  });

  testWidgets("an account for any server but the bench's is refused", (tester) async {
    await open(tester, users: _users.replaceFirst('bench.voiceplatform.test', 'democo.sip.voiceplatform.com.au'));
    expect(engine.did, isEmpty);
    expect(find.textContaining('Could not start'), findsOneWidget);
  });

  test("it can call the bench's numbers only, and none is an emergency number", () {
    expect(benchNumbers, {'720'});
    expect(benchNumbers.where(isEmergencyNumber), isEmpty);
  });
}
