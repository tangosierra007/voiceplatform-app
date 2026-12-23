// AppMicrophone on its own, against fakes only: the desk phone fallback
// (ringing and unreachable), Open Settings, and coming back from Settings
// for an incoming call (answered only once the microphone is on).
import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/screens/calls/microphone_sheet.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';

import '../support/call_fakes.dart';
import '../support/phone.dart';

/// A button that opens the sheet, as the keypad and Incoming do.
Widget _host({
  required FakeMic mic,
  required DeskPhoneCall desk,
  CallEngine? engine,
  String number = '206',
  String? answerCallId,
}) => ProviderScope(
  overrides: [
    micPermissionProvider.overrideWithValue(mic),
    deskPhoneCallProvider.overrideWithValue(desk),
    callEngineProvider.overrideWithValue(
      engine ?? FakeCallEngine(outgoing: OutgoingScript.manual),
    ),
  ],
  child: MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => showMicrophoneSheet(
              context,
              number: number,
              answerCallId: answerCallId,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _open(WidgetTester t) async {
  await t.tap(find.text('open'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

/// Back from Settings: the app goes inactive, then resumes.
Future<void> _backFromSettings(WidgetTester t) async {
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await _settle(t);
}

void main() {
  testWidgets('the copy, and Open Settings opens the app settings', (
    tester,
  ) async {
    usePhone(tester);
    final mic = FakeMic(granted: false, grantOnRequest: false);
    await tester.pumpWidget(
      _host(mic: mic, desk: (n, id) async => 'Desk phone 202'),
    );
    await _open(tester);
    expect(find.text('Let the app use the microphone'), findsOneWidget);
    expect(find.text('Call from my desk phone instead'), findsOneWidget);
    await tester.tap(find.text('Open Settings'));
    await tester.pump();
    expect(mic.settingsOpened, 1);
  });

  testWidgets('Call from my desk phone: the desk phone rings for that '
      'number', (tester) async {
    usePhone(tester);
    final asked = <String>[];
    await tester.pumpWidget(
      _host(
        mic: FakeMic(granted: false, grantOnRequest: false),
        desk: (n, id) async {
          asked.add(n);
          return 'Desk phone 202';
        },
      ),
    );
    await _open(tester);
    await tester.tap(find.text('Call from my desk phone instead'));
    await _settle(tester);
    expect(asked, ['206']);
    expect(
      find.text('Desk phone 202 is ringing. Pick it up to call 206.'),
      findsOneWidget,
    );
  });

  testWidgets("an unreachable desk phone says so, and it can be tried "
      'again', (tester) async {
    usePhone(tester);
    var tries = 0;
    await tester.pumpWidget(
      _host(
        mic: FakeMic(granted: false, grantOnRequest: false),
        desk: (n, id) async {
          tries++;
          if (tries == 1) throw StateError('no desk phone');
          return 'Desk phone 202';
        },
      ),
    );
    await _open(tester);
    await tester.tap(find.text('Call from my desk phone instead'));
    await _settle(tester);
    expect(
      find.text(
        "Couldn't reach your desk phone. Check it's plugged in, then try again.",
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Call from my desk phone instead'));
    await _settle(tester);
    expect(tries, 2);
    expect(find.textContaining("Couldn't reach"), findsNothing);
    expect(find.textContaining('is ringing'), findsOneWidget);
  });

  testWidgets('back from Settings still without the microphone: the sheet '
      'stays and nothing is called', (tester) async {
    usePhone(tester);
    final engine = FakeCallEngine(outgoing: OutgoingScript.manual);
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      _host(
        mic: FakeMic(granted: false, grantOnRequest: false),
        desk: (n, id) async => 'Desk phone 202',
        engine: engine,
      ),
    );
    await _open(tester);
    await _backFromSettings(tester);
    expect(find.byType(MicrophoneSheet), findsOneWidget);
    expect(engine.activeCalls, isEmpty);
  });

  group('for an incoming call', () {
    testWidgets('no desk phone option', (tester) async {
      usePhone(tester);
      final engine = FakeCallEngine(outgoing: OutgoingScript.manual);
      addTearDown(engine.dispose);
      final id = engine.simulateIncoming(remoteNumber: '206');
      await tester.pumpWidget(
        _host(
          mic: FakeMic(granted: false, grantOnRequest: false),
          desk: (n, id) async => 'Desk phone 202',
          engine: engine,
          answerCallId: id,
        ),
      );
      await _open(tester);
      expect(find.text('Let the app use the microphone'), findsOneWidget);
      expect(find.text('Call from my desk phone instead'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('back from Settings with the microphone on: the sheet goes '
        'and the ringing call is answered', (tester) async {
      usePhone(tester);
      final engine = FakeCallEngine(outgoing: OutgoingScript.manual);
      final mic = FakeMic(granted: false, grantOnRequest: false);
      final id = engine.simulateIncoming(remoteNumber: '206');
      await tester.pumpWidget(
        _host(
          mic: mic,
          desk: (n, id) async => 'Desk phone 202',
          engine: engine,
          answerCallId: id,
        ),
      );
      await _open(tester);
      mic.granted = true;
      await _backFromSettings(tester);
      expect(find.byType(MicrophoneSheet), findsNothing);
      expect(engine.activeCalls.single.state, CallState.connected);
      await tester.pumpWidget(const SizedBox());
      await engine.dispose();
    });

    testWidgets('a call that stopped ringing meanwhile is not answered', (
      tester,
    ) async {
      usePhone(tester);
      final engine = FakeCallEngine(outgoing: OutgoingScript.manual);
      addTearDown(engine.dispose);
      final mic = FakeMic(granted: false, grantOnRequest: false);
      final id = engine.simulateIncoming(remoteNumber: '206');
      await tester.pumpWidget(
        _host(
          mic: mic,
          desk: (n, id) async => 'Desk phone 202',
          engine: engine,
          answerCallId: id,
        ),
      );
      await _open(tester);
      await tester.runAsync(() => engine.decline(id));
      mic.granted = true;
      await _backFromSettings(tester);
      expect(find.byType(MicrophoneSheet), findsNothing);
      expect(engine.activeCalls, isEmpty);
    });
  });
}
