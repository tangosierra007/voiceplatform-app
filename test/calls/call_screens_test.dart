// Keypad, Incoming, In call, Transfer, Microphone and Offline against a
// scripted FakeCallEngine: every state the screens go through.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';
import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/screens/recents/voicemail_view.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:voiceplatform_app/widgets/vp_controls.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpUiRequest, VpUiRequestKind;

import '../support/app_harness.dart';
import '../support/phone.dart';

const _account = SipAccount(
  authUsername: 'mock-202-pixel8',
  password: 'test-password',
  domain: 'sip.demo-co.example',
  outboundProxy: 'sip:sip.voiceplatform.example:5061;transport=tls',
  displayName: 'Ava Nguyen',
  expiresSeconds: 600,
  instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
);

/// Records what the screens ask of the engine.
class SpyEngine extends FakeCallEngine {
  SpyEngine()
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);
  final called = <(String, String?)>[];

  @override
  Future<String> call(String number, {String? callerId}) {
    called.add((number, callerId));
    return super.call(number, callerId: callerId);
  }
}

/// A call comes in the moment another is taken off hold.
class _RingsAsItSwaps extends SpyEngine {
  String? ringing;

  @override
  Future<void> resume(String callId) async {
    await super.resume(callId);
    ringing = simulateIncoming(remoteNumber: '+61491570737');
    // The app hears of that one first, and no frame is drawn in between.
    for (var i = 0; i < 20; i++) {
      await null;
    }
  }
}

final _engines = <SpyEngine>[];

Future<SpyEngine> _engine() => _ready(SpyEngine());

Future<E> _ready<E extends SpyEngine>(E e) async {
  _engines.add(e);
  await e.start();
  await e.register(_account);
  return e;
}

/// Leaves the screens and stops every engine timer (the input level runs at
/// 20 Hz while a call is connected).
Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  for (final e in _engines) {
    await e.dispose();
  }
  _engines.clear();
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> _type(WidgetTester t, String digits) async {
  for (final d in digits.split('')) {
    final key = const {'*': 'Star', '#': 'Hash'}[d] ?? d;
    final re = RegExp('^${RegExp.escape(key)}( |\$|,)');
    await t.tap(
      find
          .byWidgetPredicate(
            (w) =>
                w is Semantics &&
                w.properties.button == true &&
                re.hasMatch(w.properties.label ?? ''),
          )
          .first,
    );
    await t.pump();
  }
}

GoRouter _router(WidgetTester t) =>
    ProviderScope.containerOf(t.element(find.byType(Navigator).first))
        .read(routerProvider);

const _westgate = IncomingInfo(
  calledNumber: '+61355501201',
  calledLabel: 'Sales group',
  alsoRinging: ["Mia's desk phone"],
  repeatCount: 3,
  lastAnsweredBy: 'Tom Walsh',
);

void main() {
  setUpAll(loadAppFonts);

  group('Keypad', () {
    testWidgets(
      'typing shows the number and its contact; delete; hold 0 for +',
      (tester) async {
        usePhone(tester);
        await tester.pumpWidget(await appUnderTest(engine: await _engine()));
        await _settle(tester);
        expect(find.byType(KeypadScreen), findsOneWidget);
        expect(find.text('Available'), findsOneWidget);
        expect(find.text('Calls show 03 5550 1200'), findsOneWidget);
        await _type(tester, '0491570737');
        expect(find.text('0491 570 737'), findsOneWidget);
        expect(find.text('Jordan Price, Harbour Cafe'), findsOneWidget);
        await tester.tap(find.bySemanticsLabel('Delete'));
        await tester.pump();
        expect(find.text('049157073'), findsOneWidget);
        await tester.longPress(find.bySemanticsLabel('Delete'));
        await tester.pump();
        expect(find.text('049157073'), findsNothing);
        await tester.longPress(find.bySemanticsLabel(RegExp('^0, hold')));
        await tester.pump();
        expect(find.text('+'), findsWidgets);
      },
    );

    testWidgets(
      'call: microphone asked now, then the engine with the picked caller ID',
      (tester) async {
        usePhone(tester);
        final e = await _engine();
        final mic = FakeMic(granted: false);
        await tester.pumpWidget(await appUnderTest(engine: e, mic: mic));
        await _settle(tester);
        expect(mic.requests, 0, reason: 'never asked before a call');

        await tester.tap(find.bySemanticsLabel(RegExp('^Calls show')));
        await _settle(tester);
        await tester.tap(find.text('Sales mobile 0491 571 266'));
        await _settle(tester);
        expect(find.text('Calls show 0491 571 266'), findsOneWidget);

        await _type(tester, '0491570737');
        await tester.tap(find.bySemanticsLabel('Call'));
        await _settle(tester);
        expect(mic.requests, 1);
        expect(e.called.single, ('0491570737', '+61491571266'));
        expect(find.byType(InCallScreen), findsOneWidget);
        expect(find.text('Jordan Price'), findsOneWidget);
        expect(find.text('Calling'), findsOneWidget);
        // The line shows what the platform presented, once it says (its 180,
        // X-VP-Caller-Applied; follow-up 51), never the pick alone.
        expect(find.text('SALES MOBILE · 0491 571 266'), findsNothing);
        expect(find.text('CALLING'), findsOneWidget);
        await tester.runAsync(
          () async => e.remoteRinging(e.activeCalls.single.id),
        );
        await _settle(tester);
        expect(find.text('SALES MOBILE · 0491 571 266'), findsOneWidget);
        await _end(tester);
      },
    );

    testWidgets('the default caller ID goes as null (the extension default)', (
      tester,
    ) async {
      usePhone(tester);
      final e = await _engine();
      await tester.pumpWidget(await appUnderTest(engine: e));
      await _settle(tester);
      await _type(tester, '206');
      expect(find.text('Mia Rossi, ext 206'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Call'));
      await _settle(tester);
      expect(e.called.single, ('206', null));
      await _end(tester);
    });

    for (final n in ['000', '112', '106', '0000']) {
      testWidgets(
        '$n goes to AppEmergency before the microphone or the engine',
        (tester) async {
          usePhone(tester);
          final e = await _engine();
          final mic = FakeMic(granted: false);
          await tester.pumpWidget(await appUnderTest(engine: e, mic: mic));
          await _settle(tester);
          await _type(tester, n);
          await tester.tap(find.bySemanticsLabel('Call'));
          await _settle(tester);
          expect(
            find.text("Emergency calls use your phone's own network"),
            findsOneWidget,
          );
          expect(e.called, isEmpty);
          expect(mic.requests, 0);
        },
      );
    }

    // APP6: the one rule reads +61, 61, 0061 and 0011 61 on the keypad too,
    // and the phone's dialler gets the three digits.
    for (final (typed, dial) in [
      ('+61000', '000'),
      ('61000', '000'),
      ('+610000', '000'),
      ('0061000', '000'),
      ('001161000', '000'),
      ('+61112', '112'),
      ('0011610112', '112'),
      ('+6100', '000'),
      ('1831000', '000'),
      ('#31#112', '112'),
      ('*31#61106', '106'),
      ('61106', '106'),
      ('0061106', '106'),
    ]) {
      testWidgets('$typed goes to AppEmergency and dials $dial, never the '
          'engine', (tester) async {
        usePhone(tester);
        final e = await _engine();
        final phone = FakePhone();
        final mic = FakeMic(granted: false);
        await tester.pumpWidget(
          await appUnderTest(engine: e, mic: mic, phone: phone),
        );
        await _settle(tester);
        if (typed.startsWith('+')) {
          await tester.longPress(find.bySemanticsLabel(RegExp('^0, hold')));
          await tester.pump();
        }
        await _type(tester, typed.replaceAll('+', ''));
        await tester.tap(find.bySemanticsLabel('Call'));
        await _settle(tester);
        expect(
          find.text("Emergency calls use your phone's own network"),
          findsOneWidget,
        );
        expect(e.called, isEmpty);
        expect(mic.requests, 0);
        await tester.tap(find.text('Call $dial now'));
        await _settle(tester);
        expect(phone.dialled, [dial]);
        expect(e.called, isEmpty);
      });
    }

    testWidgets('status chip opens the status sheet', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(await appUnderTest(engine: await _engine()));
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Status: Available'));
      await _settle(tester);
      expect(
        find.text('Your desk phone shows the same status.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Do not disturb'));
      await _settle(tester);
      expect(find.bySemanticsLabel('Status: Do not disturb'), findsOneWidget);
    });

    testWidgets('a phone contact matches only from the device list', (
      tester,
    ) async {
      usePhone(tester);
      await tester.pumpWidget(
        await appUnderTest(
          engine: await _engine(),
          phoneContacts: const [
            PhoneContact('Sam at home', ['0491 579 455']),
          ],
        ),
      );
      await _settle(tester);
      await _type(tester, '0491579455');
      expect(find.text('Sam at home'), findsOneWidget);
    });
  });

  group('Offline', () {
    testWidgets('banner, Offline chip, call off, the 000 note', (tester) async {
      usePhone(tester);
      final e = await _engine();
      await tester.pumpWidget(await appUnderTest(engine: e, offline: true));
      await _settle(tester);
      expect(
        find.textContaining('No internet on this phone', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('Offline'), findsOneWidget);
      expect(
        find.text(
          "For 000, use your phone's own dialler.\nIt works without the app.",
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel('Call, unavailable while offline'),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel(RegExp('^5 JKL')));
      await tester.pump();
      expect(e.called, isEmpty);
    });
  });

  // Android's tests for FU464: signed in but not registered never says
  // "Available". A lost network is "Offline"; every other way is "Not
  // connected".
  group('Not registered', () {
    Finder available() => find.bySemanticsLabel('Status: Available');
    Finder notConnected() =>
        find.bySemanticsLabel('Not connected. Status: Available');

    Future<SpyEngine> open(WidgetTester tester) async {
      usePhone(tester);
      final e = await _engine();
      await tester.pumpWidget(await appUnderTest(engine: e));
      await _settle(tester);
      expect(available(), findsOneWidget);
      return e;
    }

    testWidgets('registration cleared (the engine stopped)', (tester) async {
      final e = await open(tester);
      await e.stop();
      await _settle(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(notConnected(), findsOneWidget);
      expect(available(), findsNothing);
      // Registered again: the status is back.
      await e.start();
      await e.register(_account);
      await _settle(tester);
      expect(available(), findsOneWidget);
      await _end(tester);
    });

    for (final failure in RegistrationFailure.values) {
      final network = failure == RegistrationFailure.network;
      testWidgets('a ${failure.name} failure', (tester) async {
        final e = await open(tester);
        e.failNextRegistration(failure);
        await e.register(_account);
        await _settle(tester);
        await tester.pump(const Duration(seconds: 5));
        expect(notConnected(), network ? findsNothing : findsOneWidget);
        expect(find.text('Offline'), network ? findsOneWidget : findsNothing);
        expect(available(), findsNothing);
        await _end(tester);
      });
    }

    testWidgets('still connecting after 10 s, then registered', (tester) async {
      final e = await open(tester);
      e.registerAfter = const Duration(minutes: 1);
      await e.register(_account);
      await _settle(tester);
      // A start or a refresh has its moment first.
      await tester.pump(const Duration(seconds: 5));
      expect(available(), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      expect(notConnected(), findsOneWidget);
      await tester.pump(const Duration(minutes: 1));
      await _settle(tester);
      expect(available(), findsOneWidget);
      await _end(tester);
    });
  });

  group('Microphone', () {
    testWidgets('refused: AppMicrophone; Open Settings; desk phone instead', (
      tester,
    ) async {
      usePhone(tester);
      final e = await _engine();
      final mic = FakeMic(granted: false, grantOnRequest: false);
      final desk = <(String, String?)>[];
      await tester.pumpWidget(
        await appUnderTest(
          engine: e,
          mic: mic,
          deskPhone: (n, id) async {
            desk.add((n, id?.value));
            return 'Desk phone 202';
          },
        ),
      );
      await _settle(tester);
      await _type(tester, '0491570737');
      await tester.tap(find.bySemanticsLabel('Call'));
      await _settle(tester);
      expect(find.text('Let the app use the microphone'), findsOneWidget);
      expect(e.called, isEmpty);
      await tester.tap(find.text('Open Settings'));
      await tester.pump();
      expect(mic.settingsOpened, 1);
      await tester.tap(find.text('Call from my desk phone instead'));
      await _settle(tester);
      expect(desk.single.$1, '0491570737');
      expect(
        find.text(
          'Desk phone 202 is ringing. Pick it up to call 0491 570 737.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('back from Settings with it on: the call starts', (
      tester,
    ) async {
      usePhone(tester);
      final e = await _engine();
      final mic = FakeMic(granted: false, grantOnRequest: false);
      await tester.pumpWidget(await appUnderTest(engine: e, mic: mic));
      await _settle(tester);
      await _type(tester, '0491570737');
      await tester.tap(find.bySemanticsLabel('Call'));
      await _settle(tester);
      mic.granted = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(tester);
      await _settle(tester);
      expect(e.called.single.$1, '0491570737');
      await _end(tester);
    });
  });

  group('Incoming', () {
    testWidgets(
      'as the artboard: group, also ringing, repeat pill, last answered',
      (tester) async {
        usePhone(tester);
        final e = await _engine();
        await tester.pumpWidget(
          await appUnderTest(engine: e, clock: () => DateTime.now()),
        );
        await _settle(tester);
        await tester.runAsync(() async {
          e.simulateIncoming(
            remoteNumber: '+61355501987',
            remoteName: 'Westgate Supplies',
            info: IncomingInfo(
              calledNumber: _westgate.calledNumber,
              calledLabel: _westgate.calledLabel,
              alsoRinging: _westgate.alsoRinging,
              repeatCount: 3,
              lastAnsweredBy: 'Tom Walsh',
              lastAnsweredAt: DateTime.now(),
            ),
          );
        });
        await _settle(tester);
        expect(find.byType(IncomingScreen), findsOneWidget);
        expect(find.text('INCOMING · SALES GROUP'), findsOneWidget);
        expect(find.text('WS'), findsOneWidget);
        expect(find.text('Westgate Supplies'), findsOneWidget);
        expect(find.text('03 5550 1987'), findsOneWidget);
        expect(
          find.text(
            "Called 03 5550 1201 Sales. Also ringing Mia's desk phone.",
          ),
          findsOneWidget,
        );
        expect(find.text('3rd call this week'), findsOneWidget);
        expect(
          find.textContaining('Last answered by Tom Walsh, '),
          findsOneWidget,
        );
        for (final l in ['Decline', 'To voicemail', 'Answer']) {
          expect(find.bySemanticsLabel(l), findsOneWidget);
        }
      },
    );

    for (final (label, reason) in [
      ('Decline', EndReason.declined),
      ('To voicemail', EndReason.toVoicemail),
    ]) {
      testWidgets('$label ends it and goes back', (tester) async {
        usePhone(tester);
        final e = await _engine();
        final ended = <EndReason>[];
        e.calls
            .where((c) => c.state == CallState.ended)
            .listen((c) => ended.add(c.endReason!));
        await tester.pumpWidget(await appUnderTest(engine: e));
        await _settle(tester);
        await tester.runAsync(
          () async =>
              e.simulateIncoming(remoteNumber: '+61491570737', info: _westgate),
        );
        await _settle(tester);
        await tester.tap(find.bySemanticsLabel(label));
        await _settle(tester);
        expect(ended, [reason]);
        expect(find.byType(IncomingScreen), findsNothing);
        expect(find.byType(VpTabBar), findsOneWidget);
      });
    }

    testWidgets(
      'no name from the platform: a phone contact on this device names it',
      (tester) async {
        usePhone(tester);
        final e = await _engine();
        await tester.pumpWidget(
          await appUnderTest(
            engine: e,
            phoneContacts: const [
              PhoneContact('Sam at home', ['0491 579 455']),
            ],
          ),
        );
        await _settle(tester);
        await tester.runAsync(
          () async => e.simulateIncoming(remoteNumber: '+61491579455'),
        );
        await _settle(tester);
        expect(find.text('Sam at home'), findsOneWidget);
        expect(find.text('0491 579 455'), findsOneWidget);
        expect(find.text('INCOMING CALL'), findsOneWidget);
        expect(find.textContaining('call this week'), findsNothing);
      },
    );

    testWidgets('answered elsewhere clears the screen', (tester) async {
      usePhone(tester);
      final e = await _engine();
      await tester.pumpWidget(await appUnderTest(engine: e));
      await _settle(tester);
      late String id;
      await tester.runAsync(
        () async => id = e.simulateIncoming(remoteNumber: '+61491570737'),
      );
      await _settle(tester);
      await tester.runAsync(() async => e.simulateAnsweredElsewhere(id));
      await _settle(tester);
      expect(find.byType(IncomingScreen), findsNothing);
    });
  });

  group('In call', () {
    Future<(SpyEngine, String)> answered(
      WidgetTester tester, {
      Set<AudioRoute>? routes,
    }) async {
      usePhone(tester);
      final e = await _engine();
      await tester.pumpWidget(await appUnderTest(engine: e));
      await _settle(tester);
      late String id;
      await tester.runAsync(() async {
        id = e.simulateIncoming(remoteNumber: '+61491570737', info: _westgate);
      });
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Answer'));
      await _settle(tester);
      if (routes != null) {
        // A Bluetooth headset connects during the call.
        await tester.runAsync(() async => e.simulateAudioDevices(routes));
        await _settle(tester);
      }
      return (e, id);
    }

    testWidgets('line called, timer, tags, waveform; ink in both themes', (
      tester,
    ) async {
      final (_, _) = await answered(tester);
      expect(find.byType(InCallScreen), findsOneWidget);
      expect(find.text('SALES · 03 5550 1201'), findsOneWidget);
      expect(find.text('Jordan Price'), findsOneWidget);
      expect(find.text('ENCRYPTED'), findsOneWidget);
      expect(find.text('HD'), findsOneWidget);
      expect(find.text('00:00'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      expect(scaffold.backgroundColor, const Color(0xFF14110F));
      await _end(tester);
    });

    testWidgets(
      'Mute, Hold and Speaker toggle; DTMF from the keypad; hang up',
      (tester) async {
        final (e, id) = await answered(tester);
        await tester.tap(find.bySemanticsLabel('Mute'));
        await _settle(tester);
        expect(e.muted, isTrue);
        await tester.tap(find.bySemanticsLabel('Mute'));
        await _settle(tester);
        expect(e.muted, isFalse);

        await tester.tap(find.bySemanticsLabel('Speaker'));
        await _settle(tester);
        expect(e.audioState.route, AudioRoute.speaker);

        await tester.tap(find.bySemanticsLabel('Hold'));
        await _settle(tester);
        expect(e.activeCalls.single.state, CallState.heldByMe);
        expect(find.text('On hold'), findsOneWidget);
        await tester.tap(find.bySemanticsLabel('Hold'));
        await _settle(tester);
        expect(e.activeCalls.single.state, CallState.connected);

        await tester.tap(find.bySemanticsLabel('Keypad'));
        await _settle(tester);
        await tester.tap(find.bySemanticsLabel('1'));
        await tester.tap(find.bySemanticsLabel('Hash'));
        await _settle(tester);
        expect(e.dtmfSent[id], '1#');
        await tester.tap(find.text('Hide keypad'));
        await _settle(tester);

        await tester.tap(find.bySemanticsLabel('Hang up'));
        await _settle(tester);
        expect(e.activeCalls, isEmpty);
        expect(find.byType(InCallScreen), findsNothing);
      },
    );

    // 23 Dec, on the iPhone: of a key pressed twice the app showed one. The UI test had put
    // its second tap on the digits above the keys; no pause may lose one here.
    for (final pause in const [50, 100, 200, 300, 400]) {
      testWidgets('the same key twice, $pause ms apart, is two tones', (
        tester,
      ) async {
        final (e, id) = await answered(tester);
        await tester.tap(find.bySemanticsLabel('Keypad'));
        // Not settled: a finger can be on a key in the next frame.
        await tester.pump();
        final four = find.widgetWithText(InkWell, '4');
        final at = tester.getCenter(four);
        for (final key in ['4', '4', '7', '#']) {
          final finger = await tester.startGesture(
            tester.getCenter(find.widgetWithText(InkWell, key)),
          );
          await tester.pump(const Duration(milliseconds: 40));
          // A finger is never quite still.
          await finger.moveBy(const Offset(3, 4));
          await tester.pump(const Duration(milliseconds: 40));
          await finger.up();
          await tester.pump(Duration(milliseconds: pause));
          expect(tester.getCenter(four), at, reason: 'the keys moved');
        }
        expect(e.dtmfSent[id], '447#');
        expect(find.text('447#'), findsOneWidget);
        await _end(tester);
      });
    }

    testWidgets('with Bluetooth, Speaker opens the route sheet', (
      tester,
    ) async {
      final (e, _) = await answered(
        tester,
        routes: {AudioRoute.earpiece, AudioRoute.speaker, AudioRoute.bluetooth},
      );
      await tester.tap(find.bySemanticsLabel(RegExp('^Audio: ')));
      await _settle(tester);
      await tester.tap(find.text('Bluetooth'));
      await _settle(tester);
      expect(e.audioState.route, AudioRoute.bluetooth);
      await _end(tester);
    });

    testWidgets('Add call: first on hold, second call, then Merge', (
      tester,
    ) async {
      final (e, first) = await answered(tester);
      await tester.tap(find.bySemanticsLabel('Add call'));
      await _settle(tester);
      expect(find.byType(KeypadScreen), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Back to the call')), findsOneWidget);
      await _type(tester, '206');
      await tester.tap(find.bySemanticsLabel('Call'));
      await _settle(tester);
      final second = e.called.single;
      expect(second.$1, '206');
      expect(
        e.activeCalls.firstWhere((c) => c.id == first).state,
        CallState.heldByMe,
      );
      final secondId = e.activeCalls.firstWhere((c) => c.id != first).id;
      await tester.runAsync(() async => e.remoteAnswer(secondId));
      await _settle(tester);
      expect(find.bySemanticsLabel(RegExp('on hold. Swap')), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Merge'));
      await _settle(tester);
      expect(e.merged, {first, secondId});
      await _end(tester);
    });
  });

  group('Transfer', () {
    Future<(SpyEngine, String)> toTransfer(
      WidgetTester tester, {
      FakePhone? phone,
      FakeMic? mic,
    }) async {
      usePhone(tester);
      final e = await _engine();
      await tester.pumpWidget(
        await appUnderTest(engine: e, phone: phone, mic: mic ?? FakeMic()),
      );
      await _settle(tester);
      late String id;
      await tester.runAsync(() async {
        id = e.simulateIncoming(remoteNumber: '+61491570737', info: _westgate);
      });
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Answer'));
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Transfer'));
      await _settle(tester);
      return (e, id);
    }

    testWidgets(
      'caller on hold; colleagues with team and presence; Cancel resumes',
      (tester) async {
        final (e, id) = await toTransfer(tester);
        expect(find.byType(TransferScreen), findsOneWidget);
        expect(e.activeCalls.single.state, CallState.heldByMe);
        expect(find.text('Transfer Jordan to'), findsOneWidget);
        expect(find.text('206 · Sales · Available'), findsOneWidget);
        expect(
          find.text('301 · Management · Available on mobile'),
          findsOneWidget,
        );
        expect(find.text('205 · Sales · Do not disturb'), findsOneWidget);
        expect(
          find.text(
            'Talk first lets you introduce the call before handing over.',
          ),
          findsOneWidget,
        );
        await tester.enterText(find.byType(TextField), 'pri');
        await tester.pump();
        expect(find.text('Priya Shah'), findsOneWidget);
        expect(find.text('Mia Rossi'), findsNothing);
        await tester.tap(find.bySemanticsLabel('Cancel'));
        await _settle(tester);
        expect(find.byType(TransferScreen), findsNothing);
        expect(e.activeCalls.single.state, CallState.connected);
        await _end(tester);
      },
    );

    testWidgets('Back takes the caller off hold, as Cancel does', (
      tester,
    ) async {
      final (e, id) = await toTransfer(tester);
      expect(e.activeCalls.single.state, CallState.heldByMe);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.byType(TransferScreen), findsNothing);
      expect(
        _router(tester).routerDelegate.currentConfiguration.uri.path,
        Routes.inCall(id),
      );
      expect(e.activeCalls.single.state, CallState.connected);
      await _end(tester);
    });

    testWidgets('another call ringing over it leaves the caller on hold', (
      tester,
    ) async {
      final (e, id) = await toTransfer(tester);
      await tester.runAsync(() async {
        e.simulateIncoming(remoteNumber: '+61491579455');
      });
      await _settle(tester);
      expect(find.byType(IncomingScreen), findsOneWidget);
      expect(
        e.activeCalls.firstWhere((c) => c.id == id).state,
        CallState.heldByMe,
      );
      await _end(tester);
    });

    testWidgets('Send now: blind transfer to the picked colleague', (
      tester,
    ) async {
      final (e, id) = await toTransfer(tester);
      await tester.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
      await tester.pump();
      expect(find.text('Talk to Mia first'), findsOneWidget);
      await tester.tap(find.text('Send now'));
      await _settle(tester);
      expect(e.transferredTo[id], '206');
      expect(e.activeCalls, isEmpty);
      expect(find.byType(VpTabBar), findsOneWidget);
    });

    // Typed targets (TJ's A53, 2 Nov): an extension with no user or an
    // outside number can be picked; emergency numbers never transfer.
    testWidgets('an extension with no colleague: "Transfer to 101", then '
        'Send now', (tester) async {
      final (e, id) = await toTransfer(tester);
      await tester.enterText(find.byType(TextField), '101');
      await tester.pump();
      expect(find.text('Transfer to 101'), findsOneWidget);
      expect(find.text('Send now'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Transfer to 101'));
      await tester.pump();
      expect(find.text('Talk to 101 first'), findsOneWidget);
      await tester.tap(find.text('Send now'));
      await _settle(tester);
      expect(e.transferredTo[id], '101');
      await _end(tester);
    });

    testWidgets('an extension with no colleague: "Talk to 101 first" calls '
        '101', (tester) async {
      final (e, id) = await toTransfer(tester);
      await tester.enterText(find.byType(TextField), '101');
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Transfer to 101'));
      await tester.pump();
      expect(find.bySemanticsLabel('Talk to 101 first'), findsOneWidget);
      await tester.tap(find.text('Talk to 101 first'));
      await _settle(tester);
      expect(e.called.single.$1, '101');
      expect(e.transferredTo[id], isNull);
      await _end(tester);
    });

    testWidgets('a colleague\'s extension shows the colleague, not a typed '
        'row', (tester) async {
      await toTransfer(tester);
      await tester.enterText(find.byType(TextField), '206');
      await tester.pump();
      expect(find.text('Mia Rossi'), findsOneWidget);
      expect(find.textContaining('Transfer to'), findsNothing);
      await _end(tester);
    });

    testWidgets(
      'an outside number: formatted, and "Talk to 0491 571 266 first" '
      'calls it',
      (tester) async {
        final (e, id) = await toTransfer(tester);
        await tester.enterText(find.byType(TextField), '0491 571 266');
        await tester.pump();
        expect(find.text('Transfer to 0491 571 266'), findsOneWidget);
        await tester.tap(find.bySemanticsLabel('Transfer to 0491 571 266'));
        await tester.pump();
        expect(find.text('Talk first'), findsNothing);
        expect(find.text('Send now'), findsOneWidget);
        await tester.tap(find.text('Talk to 0491 571 266 first'));
        await _settle(tester);
        expect(e.called.last.$1, '0491571266');
        await _end(tester);
      },
    );

    testWidgets('changing the search after picking a typed target unpicks '
        'it', (tester) async {
      final (e, id) = await toTransfer(tester);
      await tester.enterText(find.byType(TextField), '101');
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Transfer to 101'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '1012');
      await tester.pump();
      await tester.tap(find.text('Send now'));
      await _settle(tester);
      expect(e.transferredTo[id], isNull, reason: 'nothing picked');
      await _end(tester);
    });

    // WS6 on #44, then APP6: every written form of 000, 112 and 106 is
    // refused by the one shared rule, and the phone's dialler gets the three
    // digits.
    for (final (n, dial) in [
      ('+61 000', '000'),
      ('61 000', '000'),
      ('+61 0 000', '000'),
      ('+61 (0) 000', '000'),
      ('+61 112', '112'),
      ('61 112', '112'),
      ('+61 (0) 112', '112'),
      ('+61 106', '106'),
      ('61 106', '106'),
      ('+61 0 106', '106'),
      ('0061 000', '000'),
      ('0061000', '000'),
      ('0011 61 000', '000'),
      ('0061 112', '112'),
      ('0011 61 112', '112'),
      ('0061 106', '106'),
      ('0011 61 106', '106'),
      ('+61 00', '000'),
      ('0061 00', '000'),
      ('61000', '000'),
      ('610106', '106'),
      ('1831 000', '000'),
    ]) {
      for (final action in ['Send now', 'Talk to <number> first']) {
        testWidgets('$n, $action: refused; the phone\'s dialler sheet', (
          tester,
        ) async {
          final phone = FakePhone();
          final mic = FakeMic();
          final (e, id) = await toTransfer(tester, phone: phone, mic: mic);
          // From here a call would have to ask for the microphone.
          mic
            ..granted = false
            ..requests = 0;
          await tester.enterText(find.byType(TextField), n);
          await tester.pump();
          await tester.tap(find.bySemanticsLabel(RegExp('^Transfer to ')));
          await tester.pump();
          await tester.tap(
            action == 'Send now'
                ? find.text(action)
                : find.textContaining(RegExp(r'^Talk to .+ first$')),
          );
          await _settle(tester);
          expect(e.transferredTo[id], isNull);
          expect(e.called, hasLength(0), reason: 'no consult call');
          expect(mic.requests, 0, reason: 'before the microphone');
          expect(
            find.text("Emergency calls use your phone's own network"),
            findsOneWidget,
          );
          expect(e.activeCalls.single.state, CallState.heldByMe);
          await tester.tap(find.text('Call $dial now'));
          await _settle(tester);
          expect(phone.dialled, [dial]);
          expect(e.transferredTo[id], isNull);
          expect(e.called, hasLength(0));
          await _end(tester);
        });
      }
    }

    for (final n in ['000', '112', '106']) {
      testWidgets('$n: refused as a transfer; the phone\'s dialler sheet', (
        tester,
      ) async {
        final (e, id) = await toTransfer(tester);
        await tester.enterText(find.byType(TextField), n);
        await tester.pump();
        await tester.tap(find.bySemanticsLabel('Transfer to $n'));
        await tester.pump();
        await tester.tap(find.text('Send now'));
        await _settle(tester);
        expect(e.transferredTo[id], isNull);
        expect(
          find.text("Emergency calls use your phone's own network"),
          findsOneWidget,
        );
        expect(
          e.activeCalls.single.state,
          CallState.heldByMe,
          reason: 'the caller stays on hold',
        );
        await _end(tester);
      });
    }

    testWidgets('Talk to Mia first: consult call, then Complete transfer', (
      tester,
    ) async {
      final (e, id) = await toTransfer(tester);
      await tester.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
      await tester.pump();
      await tester.tap(find.text('Talk to Mia first'));
      await _settle(tester);
      expect(e.called.single.$1, '206');
      final consult = e.activeCalls.firstWhere((c) => c.id != id).id;
      await tester.runAsync(() async => e.remoteAnswer(consult));
      await _settle(tester);
      expect(find.byType(InCallScreen), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('on hold, to transfer')),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel('Complete transfer'));
      await _settle(tester);
      expect(e.transferredTo[id], '206');
      expect(e.activeCalls, isEmpty);
    });

    testWidgets('live presence from the event stream updates a row', (
      tester,
    ) async {
      usePhone(tester);
      final events = StreamController<ServerEvent>.broadcast();
      addTearDown(events.close);
      final live = LiveEvents(
        connect: () => events.stream,
        poll: (_) async => (items: null, etag: null),
      );
      // Tear-downs run last first, so this stops LiveEvents before the
      // stream closes. Otherwise the close starts its 1 s reconnect timer,
      // and Flutter 3.50 checks for pending timers after the tear-downs.
      addTearDown(live.dispose);
      final e = await _engine();
      await tester.pumpWidget(await appUnderTest(engine: e, live: live));
      await _settle(tester);
      await tester.runAsync(
        () async =>
            e.simulateIncoming(remoteNumber: '+61491570737', info: _westgate),
      );
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Answer'));
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Transfer'));
      await _settle(tester);
      expect(find.text('206 · Sales · Available'), findsOneWidget);
      expect(
        live.presenceVisible,
        isTrue,
        reason: 'polling fallback while Transfer is open',
      );
      events.add(
        const ServerEvent('presence', {
          'extension': '206',
          'presence': 'on_call',
        }),
      );
      await _settle(tester);
      expect(find.text('206 · Sales · On a call'), findsOneWidget);
      await _end(tester);
    });
  });
  testWidgets('routes: transfer sits under the call it transfers', (
    tester,
  ) async {
    expect(Routes.transfer('x'), '/in-call/x/transfer');
    expect(isCallRoute(Routes.transfer('x')), isTrue);
    usePhone(tester);
    await tester.pumpWidget(await appUnderTest(engine: await _engine()));
    await _settle(tester);
    expect(_router(tester), isNotNull);
  });

  group('WS6 review', () {
    testWidgets('000 shows as 000 on the keypad, not 00 0', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(await appUnderTest(engine: await _engine()));
      await _settle(tester);
      await _type(tester, '000');
      expect(find.text('000'), findsOneWidget);
      expect(find.text('00 0'), findsNothing);
      await _end(tester);
    });

    testWidgets(
      'Answer with the microphone refused: AppMicrophone, no desk phone; back with it on answers',
      (tester) async {
        usePhone(tester);
        final e = await _engine();
        final mic = FakeMic(granted: false, grantOnRequest: false);
        await tester.pumpWidget(await appUnderTest(engine: e, mic: mic));
        await _settle(tester);
        late String id;
        await tester.runAsync(
          () async => id = e.simulateIncoming(
            remoteNumber: '+61491570737',
            info: _westgate,
          ),
        );
        await _settle(tester);
        await tester.tap(find.bySemanticsLabel('Answer'));
        await _settle(tester);
        expect(find.text('Let the app use the microphone'), findsOneWidget);
        expect(find.text('Call from my desk phone instead'), findsNothing);
        expect(e.activeCalls.single.state, CallState.incoming);

        mic.granted = true;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _settle(tester);
        await _settle(tester);
        expect(e.activeCalls.single.id, id);
        expect(e.activeCalls.single.state, CallState.connected);
        expect(find.byType(InCallScreen), findsOneWidget);
        await _end(tester);
      },
    );

    testWidgets('Add call that fails: the held call comes back', (
      tester,
    ) async {
      usePhone(tester);
      final e = _FailingCallEngine();
      _engines.add(e);
      await e.start();
      await e.register(_account);
      await tester.pumpWidget(await appUnderTest(engine: e));
      await _settle(tester);
      await tester.runAsync(
        () async =>
            e.simulateIncoming(remoteNumber: '+61491570737', info: _westgate),
      );
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Answer'));
      await _settle(tester);
      final first = e.activeCalls.single.id;
      await tester.tap(find.bySemanticsLabel('Add call'));
      await _settle(tester);
      e.failNext = true;
      await _type(tester, '206');
      await tester.tap(find.bySemanticsLabel('Call'));
      await _settle(tester);
      expect(e.activeCalls.single.id, first);
      expect(e.activeCalls.single.state, CallState.connected);
      expect(find.text("The call didn't start. Try again."), findsOneWidget);
      await _end(tester);
    });

    testWidgets(
      'Talk first and Send now are dimmed until a colleague is picked',
      (tester) async {
        usePhone(tester);
        final e = await _engine();
        await tester.pumpWidget(await appUnderTest(engine: e));
        await _settle(tester);
        await tester.runAsync(
          () async =>
              e.simulateIncoming(remoteNumber: '+61491570737', info: _westgate),
        );
        await _settle(tester);
        await tester.tap(find.bySemanticsLabel('Answer'));
        await _settle(tester);
        await tester.tap(find.bySemanticsLabel('Transfer'));
        await _settle(tester);
        VpButton button(String label) =>
            tester.widget<VpButton>(find.widgetWithText(VpButton, label));
        expect(button('Talk first').onPressed, isNull);
        expect(button('Send now').onPressed, isNull);
        await tester.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
        await tester.pump();
        expect(button('Talk to Mia first').onPressed, isNotNull);
        expect(button('Send now').onPressed, isNotNull);
        await _end(tester);
      },
    );

    group('two calls that ring together', () {
      // A screen that takes another's place counts no touch at first.
      const touchable = Duration(milliseconds: 600);

      Future<(SpyEngine, String, String)> two(
        WidgetTester tester, {
        _Ui? ui,
      }) async {
        usePhone(tester);
        final e = await _engine();
        await tester.pumpWidget(await appUnderTest(engine: e, ui: ui));
        await _settle(tester);
        late String first, second;
        await tester.runAsync(() async {
          first = e.simulateIncoming(remoteNumber: '+61491570737');
          second = e.simulateIncoming(remoteNumber: '+61491579455');
        });
        await _settle(tester);
        await tester.pump(touchable);
        return (e, first, second);
      }

      String here(WidgetTester tester) =>
          _router(tester).routerDelegate.currentConfiguration.uri.path;

      testWidgets('one answered, the other can still be answered', (
        tester,
      ) async {
        final (e, first, second) = await two(tester);
        expect(here(tester), Routes.incoming(second));
        await tester.tap(find.bySemanticsLabel('Answer'));
        await _settle(tester);
        await tester.pump(touchable);
        expect(here(tester), Routes.incoming(first));
        await tester.tap(find.bySemanticsLabel('Answer'));
        await _settle(tester);
        expect(here(tester), Routes.inCall(first));
        expect(
          e.activeCalls.map((c) => c.state),
          isNot(contains(CallState.incoming)),
        );
        await _end(tester);
      });

      testWidgets('either one answered, declining the other goes back to it', (
        tester,
      ) async {
        final (e, first, second) = await two(tester);
        // As iOS's own screen answers: the one the app isn't showing.
        await tester.runAsync(() async => e.answer(first));
        await _settle(tester);
        await tester.pump(touchable);
        expect(here(tester), Routes.incoming(second));
        await tester.tap(find.bySemanticsLabel('Decline'));
        await _settle(tester);
        expect(here(tester), Routes.inCall(first));
        await _end(tester);
      });

      testWidgets("answered on iOS's screen: its request doesn't hide it", (
        tester,
      ) async {
        final ui = _Ui();
        final (e, first, second) = await two(tester, ui: ui);
        await tester.runAsync(() async => e.answer(second));
        ui.add(VpUiRequest(VpUiRequestKind.showCall, second));
        await _settle(tester);
        await tester.pump(touchable);
        expect(here(tester), Routes.incoming(first));
        await _end(tester);
      });

      testWidgets('a double tap on Answer answers only one', (tester) async {
        final (e, first, second) = await two(tester);
        final at = tester.getCenter(find.bySemanticsLabel('Answer'));
        await tester.tapAt(at);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(here(tester), Routes.incoming(first));
        await tester.tapAt(at);
        await _settle(tester);
        final states = {for (final c in e.activeCalls) c.id: c.state};
        expect(states, {
          first: CallState.incoming,
          second: CallState.connected,
        });
        await _end(tester);
      });

      // Refusing one leaves a single call, so "another call is up" isn't true.
      for (final button in ['Decline', 'To voicemail']) {
        testWidgets('a double tap on $button refuses only one', (tester) async {
          final (e, first, _) = await two(tester);
          final at = tester.getCenter(find.bySemanticsLabel(button));
          await tester.tapAt(at);
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(here(tester), Routes.incoming(first));
          await tester.tapAt(at);
          await _settle(tester);
          expect(e.activeCalls.map((c) => (c.id, c.state)), [
            (first, CallState.incoming),
          ]);
          await tester.pump(touchable);
          await tester.tap(find.bySemanticsLabel('Answer'));
          await _settle(tester);
          expect(here(tester), Routes.inCall(first));
          await _end(tester);
        });
      }

      // The call screen's own buttons come up under the finger then.
      for (final button in ['Decline', 'To voicemail']) {
        testWidgets(
          'a double tap on $button leaves the call that is up alone',
          (tester) async {
            final (e, first, second) = await two(tester);
            await tester.runAsync(() async => e.answer(first));
            await _settle(tester);
            await tester.pump(touchable);
            expect(here(tester), Routes.incoming(second));
            final before = e.activeCalls.firstWhere((c) => c.id == first);
            final at = tester.getCenter(find.bySemanticsLabel(button));
            await tester.tapAt(at);
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 100));
            expect(here(tester), Routes.inCall(first));
            await tester.tapAt(at);
            await _settle(tester);
            expect(e.activeCalls.map((c) => (c.id, c.state, c.muted)), [
              (first, before.state, before.muted),
            ]);
            await tester.pump(touchable);
            await tester.tap(find.bySemanticsLabel('Hang up'));
            await _settle(tester);
            expect(e.activeCalls, isEmpty);
          },
        );
      }

      Future<(SpyEngine, String, String)> bothUp(WidgetTester tester) async {
        final (e, first, second) = await two(tester);
        await tester.runAsync(() async => e.answer(first));
        await _settle(tester);
        await tester.runAsync(() async => e.answer(second));
        await _settle(tester);
        expect(here(tester), Routes.inCall(second));
        return (e, first, second);
      }

      testWidgets('both up: a double tap on Hang up ends only one', (
        tester,
      ) async {
        final (e, first, _) = await bothUp(tester);
        final at = tester.getCenter(find.bySemanticsLabel('Hang up'));
        await tester.tapAt(at);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(here(tester), Routes.inCall(first));
        await tester.tapAt(at);
        await _settle(tester);
        expect(e.activeCalls.map((c) => c.id), [first]);
        await tester.pump(touchable);
        await _end(tester);
      });

      testWidgets("both up: one call's keypad and digits don't stay for the "
          'other', (tester) async {
        final (e, first, second) = await bothUp(tester);
        await tester.tap(find.bySemanticsLabel('Keypad'));
        await _settle(tester);
        await tester.tap(find.bySemanticsLabel('7'));
        await tester.pump();
        expect(e.dtmfSent[second], '7');
        await tester.runAsync(() async => e.remoteHangup(second));
        await _settle(tester);
        expect(here(tester), Routes.inCall(first));
        expect(find.text('Hide keypad'), findsNothing);
        await tester.pump(touchable);
        await _end(tester);
      });

      testWidgets('one that rings as two others are swapped is not covered', (
        tester,
      ) async {
        usePhone(tester);
        final e = await _ready(_RingsAsItSwaps());
        await tester.pumpWidget(await appUnderTest(engine: e));
        await _settle(tester);
        final first = e.simulateIncoming(remoteNumber: '+61491570006');
        await e.answer(first);
        await e.hold(first);
        final second = e.simulateIncoming(remoteNumber: '+61491570156');
        await e.answer(second);
        await _settle(tester);
        expect(here(tester), Routes.inCall(second));
        await tester.tap(find.bySemanticsLabel(RegExp('Swap to this call')));
        await _settle(tester);
        expect(here(tester), Routes.incoming(e.ringing!));
        expect(find.bySemanticsLabel('Answer'), findsOneWidget);
        await _end(tester);
      });

      testWidgets('with a call up, one ending leaves the other on screen', (
        tester,
      ) async {
        final (e, first, second) = await two(tester);
        await tester.runAsync(() async => e.answer(first));
        await _settle(tester);
        late String third;
        await tester.runAsync(() async {
          third = e.simulateIncoming(remoteNumber: '+61491570156');
        });
        await _settle(tester);
        await tester.runAsync(() async => e.decline(third));
        await _settle(tester);
        expect(here(tester), Routes.incoming(second));
        await _end(tester);
      });
    });

    testWidgets("the engine's screen requests open Incoming and In call", (
      tester,
    ) async {
      usePhone(tester);
      final e = await _engine();
      final ui = _Ui();
      await tester.pumpWidget(await appUnderTest(engine: e, ui: ui));
      await _settle(tester);
      late String id;
      await tester.runAsync(
        () async => id = e.simulateIncoming(remoteNumber: '+61491570737'),
      );
      await _settle(tester);
      // The user had left the screen; the notification brings it back.
      _router(tester).go(Routes.contacts);
      await _settle(tester);
      ui.add(VpUiRequest(VpUiRequestKind.showIncoming, id));
      await _settle(tester);
      expect(find.byType(IncomingScreen), findsOneWidget);
      await tester.runAsync(() async => e.answer(id));
      _router(tester).go(Routes.contacts);
      await _settle(tester);
      ui.add(VpUiRequest(VpUiRequestKind.showCall, id));
      await _settle(tester);
      expect(find.byType(InCallScreen), findsOneWidget);
      await _end(tester);
    });

    for (final held in [true, false]) {
      final how = held ? 'is on hold' : 'rings there';
      testWidgets('started under a call that $how, with a sign-in that '
          "can't be read: the call shows", (tester) async {
        usePhone(tester);
        final e = await _engine();
        final id = await e.call('+61491570006');
        if (held) {
          e.remoteAnswer(id);
          await e.hold(id);
        }
        await tester.pumpWidget(
          await appUnderTest(
            engine: e,
            auth: const AuthStarting(unreadable: true),
          ),
        );
        // The phone's engine tells an app that starts of the calls it has.
        held ? await e.setMuted(true) : e.remoteRinging(id);
        await _settle(tester);
        expect(
          _router(tester).routerDelegate.currentConfiguration.uri.path,
          Routes.inCall(id),
        );
        expect(find.bySemanticsLabel('Hang up'), findsOneWidget);
        await _end(tester);
      });
    }

    testWidgets('a cold start from the notification opens Incoming', (
      tester,
    ) async {
      usePhone(tester);
      final e = await _engine();
      final id = e.simulateIncoming(remoteNumber: '+61491570737');
      final ui = _Ui()..first = VpUiRequest(VpUiRequestKind.showIncoming, id);
      await tester.pumpWidget(await appUnderTest(engine: e, ui: ui));
      await _settle(tester);
      expect(find.byType(IncomingScreen), findsOneWidget);
      await _end(tester);
    });
  });

  group('tapped notices (iPhone)', () {
    const voicemail = VpUiRequest(VpUiRequestKind.showVoicemail, '');
    const messages = VpUiRequest(VpUiRequestKind.showMessages, '');
    String here(WidgetTester tester) =>
        _router(tester).routerDelegate.currentConfiguration.uri.path;

    testWidgets('open Recents on Voicemail, and Messages, never a call', (
      tester,
    ) async {
      usePhone(tester);
      final ui = _Ui()..first = voicemail;
      await tester.pumpWidget(
        await appUnderTest(engine: await _engine(), ui: ui),
      );
      await _settle(tester);
      expect(here(tester), Routes.recents);
      expect(find.byType(VoicemailView), findsOneWidget);
      ui.add(messages);
      await _settle(tester);
      expect(here(tester), Routes.messages);
      expect(find.byType(InCallScreen), findsNothing);
      await _end(tester);
    });

    testWidgets('a cold start waits for the stored sign-in', (tester) async {
      usePhone(tester);
      final auth = ScriptedAuth(const AuthStarting());
      final ui = _Ui()..first = voicemail;
      await tester.pumpWidget(
        await appUnderTest(
          engine: await _engine(),
          ui: ui,
          authController: auth,
        ),
      );
      await _settle(tester);
      expect(here(tester), Routes.starting);
      auth.state = const SignedIn('60000000-0000-4000-8000-000000000001');
      await _settle(tester);
      expect(here(tester), Routes.recents);
      expect(find.byType(VoicemailView), findsOneWidget);
      await _end(tester);
    });

    testWidgets('signed out, nothing opens, then or later', (tester) async {
      usePhone(tester);
      final auth = ScriptedAuth(const NotSignedIn());
      final ui = _Ui()..first = messages;
      await tester.pumpWidget(
        await appUnderTest(
          engine: await _engine(),
          ui: ui,
          authController: auth,
        ),
      );
      await _settle(tester);
      expect(here(tester), Routes.signIn);
      auth.state = const SignedIn('60000000-0000-4000-8000-000000000001');
      await _settle(tester);
      expect(here(tester), Routes.keypad);
      await _end(tester);
    });

    testWidgets('a call on the screen stays, and the tab opens after it', (
      tester,
    ) async {
      usePhone(tester);
      final e = await _engine();
      final ui = _Ui();
      await tester.pumpWidget(await appUnderTest(engine: e, ui: ui));
      await _settle(tester);
      late String id;
      await tester.runAsync(
        () async => id = e.simulateIncoming(remoteNumber: '+61491570737'),
      );
      await _settle(tester);
      ui.add(voicemail);
      await _settle(tester);
      expect(find.byType(IncomingScreen), findsOneWidget);
      await tester.runAsync(() async => e.decline(id));
      await _settle(tester);
      expect(here(tester), Routes.recents);
      expect(find.byType(VoicemailView), findsOneWidget);
      await _end(tester);
    });
  });
}

class _FailingCallEngine extends SpyEngine {
  bool failNext = false;

  @override
  Future<String> call(String number, {String? callerId}) {
    if (failNext) {
      failNext = false;
      called.add((number, callerId));
      throw const InvalidState('SIP 503');
    }
    return super.call(number, callerId: callerId);
  }
}

class _Ui implements EngineUi {
  final _requests = StreamController<VpUiRequest>.broadcast();
  void add(VpUiRequest r) => _requests.add(r);
  VpUiRequest? first;

  @override
  Stream<VpUiRequest> get requests => _requests.stream;

  @override
  Future<VpUiRequest?> take() async {
    final r = first;
    first = null;
    return r;
  }
}
