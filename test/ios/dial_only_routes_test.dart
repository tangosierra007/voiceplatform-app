// A lab build with several extensions: whatever its
// list says, 201, emergency numbers and anything outside the lab are refused, by
// every way the app has to start a call. Swift's half: EngineDialOnlyTests.
import 'dart:async';
import 'dart:io';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/dial_only.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/app_harness.dart';
import '../support/phone.dart';

const _list = '*43,202,203,204,600';
const _refused = "This test build can't call that number.";

/// The same as in Swift, but for "tel:" forms.
const _never = [
  ...['201', ' 2 0 1 ', '201#', '*201', '#201', '(201)', '2-0-1'],
  ...['0', '02', '0202', '+202', '+1', '0355501234', '+61 3 5550 1234'],
  ...['61355501234', '1300 975 707', '999999'],
  ...['1831202', '#31#202', '*31#202', '\u0662\u0660\u0661'],
];

final _emergency = [
  for (final line in File(
    'packages/vp_linphone/test/fixtures/emergency_numbers.txt',
  ).readAsStringSync().split('\n'))
    if (line.startsWith('E\t')) line.substring(2),
];

class _Spy extends FakeCallEngine {
  _Spy() : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);

  /// Every number the app asked the engine to call or to transfer to.
  final asked = <String>[];

  @override
  Future<String> call(String number, {String? callerId}) {
    asked.add(number);
    return super.call(number, callerId: callerId);
  }

  @override
  Future<void> transferBlind(String callId, String target) {
    asked.add('transfer $target');
    return super.transferBlind(callId, target);
  }
}

void main() {
  setUpAll(loadAppFonts);

  test('the list takes several extensions and a group', () {
    final only = parseDialOnly(_list);
    expect(only, {'*43', '202', '203', '204', '600'});
    for (final n in only!) {
      expect(mayDial(only, n), isTrue, reason: n);
    }
    for (final n in [..._never, ..._emergency, '205', '2022', '*97', '']) {
      expect(mayDial(only, n), isFalse, reason: "'$n'");
    }
  });

  test('one forbidden entry and the build calls nobody', () {
    expect(_emergency.length, greaterThan(250));
    for (final bad in [..._never, ..._emergency]) {
      expect(neverDialled(bad), isTrue, reason: "'$bad'");
      if (bad.contains(',')) continue;
      for (final list in [bad, '*43,202,$bad', '$bad,*43,202']) {
        expect(parseDialOnly(list), isEmpty, reason: "'$list'");
      }
    }
  });

  test('a set that names them, however it got there, still refuses them', () {
    final only = {'202', '201', '000', '0355501234', '+202'};
    for (final n in ['201', '000', '0355501234', '+202']) {
      expect(mayDial(only, n), isFalse, reason: n);
    }
    expect(mayDial(only, '202'), isTrue);
  });

  test('"call from my desk phone" is refused before the platform is asked', () {
    final c = ProviderContainer(
      overrides: [
        dialOnlyProvider.overrideWithValue(parseDialOnly(_list)),
        appApiProvider.overrideWith((_) => throw StateError('asked')),
      ],
    );
    addTearDown(c.dispose);
    for (final n in ['201', '205', '0355501234', '000']) {
      expect(
        c.read(deskPhoneCallProvider)(n, null),
        throwsA(isA<InvalidState>()),
        reason: n,
      );
    }
  });

  group('in the app', () {
    late _Spy engine;
    late FakePhone phone;
    late StreamController<Uri> links;

    Future<void> settle(WidgetTester t) async {
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
    }

    Future<void> open(WidgetTester t, {List<HistoryEntry>? history}) async {
      usePhone(t);
      engine = _Spy();
      phone = FakePhone();
      links = StreamController<Uri>.broadcast();
      addTearDown(links.close);
      await engine.start();
      await engine.register(
        const SipAccount(
          authUsername: 'app1',
          password: 'made-up',
          domain: 'bench.voiceplatform.test',
          outboundProxy: 'sip:localhost:5061;transport=tls',
          displayName: 'Mia Chen',
          expiresSeconds: 3600,
          instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
        ),
      );
      await t.pumpWidget(
        await appUnderTest(
          engine: engine,
          phone: phone,
          links: links.stream,
          history: history,
          dialOnly: parseDialOnly(_list),
        ),
      );
      await settle(t);
    }

    Future<void> close(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await engine.dispose();
    }

    Finder button(Pattern label) => find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.button == true &&
          (w.properties.label ?? '').startsWith(label),
    );

    Future<void> tab(WidgetTester t, String name) async {
      await t.tap(find.bySemanticsLabel(RegExp('^$name')).last);
      await settle(t);
    }

    /// Says so, calls nobody, and lets the snack bar go.
    Future<void> refused(WidgetTester t, String what) async {
      expect(find.text(_refused), findsOneWidget, reason: what);
      expect(engine.asked, isEmpty, reason: what);
      ScaffoldMessenger.of(t.element(find.text(_refused))).clearSnackBars();
      await t.pumpAndSettle(const Duration(milliseconds: 100));
    }

    Future<String> onACallWith202(WidgetTester t) async {
      late String id;
      await t.runAsync(() async {
        id = engine.simulateIncoming(remoteNumber: '202');
      });
      await settle(t);
      await t.tap(button('Answer'));
      await settle(t);
      return id;
    }

    HistoryEntry entry(String number) => HistoryEntry.fromJson({
      ...fx.history.firstWhere((h) => h['id'] == 'h2'),
      'number': number,
      'name': null,
    });

    testWidgets('the keypad', (t) async {
      await open(t);
      for (final n in ['201', '205']) {
        for (final d in n.split('')) {
          await t.tap(button(d).first);
          await t.pump();
        }
        await t.tap(find.bySemanticsLabel('Call'));
        await settle(t);
        await refused(t, n);
        await t.longPress(find.bySemanticsLabel('Delete'));
        await t.pump();
      }
      await close(t);
    });

    testWidgets('calling back from Recents, in the row and in the details', (
      t,
    ) async {
      for (final n in ['201', '205', '0355501234', '+61355501234']) {
        await open(t, history: [entry(n)]);
        await tab(t, 'Recents');
        await t.tap(button('Call back').first);
        await settle(t);
        await refused(t, 'row $n');
        await t.tap(button('Details for').first);
        await settle(t);
        await t.tap(find.text('Call back').last);
        await settle(t);
        await refused(t, 'details $n');
        await close(t);
      }
    });

    testWidgets('an emergency number in Recents still opens the sheet', (
      t,
    ) async {
      await open(t, history: [entry('+61 000')]);
      await tab(t, 'Recents');
      await t.tap(button('Call back').first);
      await settle(t);
      expect(find.byType(EmergencySheet), findsOneWidget);
      expect(engine.asked, isEmpty);
      expect(phone.dialled, isEmpty);
      await t.tap(find.text('Cancel'));
      await settle(t);
      await close(t);
    });

    testWidgets('a colleague in Contacts', (t) async {
      await open(t);
      await tab(t, 'Contacts');
      // Not one of the fixture's people is on this list but 202 to 204.
      final all = fixtureColleagues().where(
        (c) => !{'202', '203', '204'}.contains(c.extensionValue),
      );
      var tried = 0;
      for (final c in all) {
        final call = button('Call ${c.name}');
        if (call.evaluate().isEmpty) continue;
        await t.ensureVisible(call.first);
        await t.pump();
        await t.tap(call.first);
        await settle(t);
        await refused(t, c.name);
        tried++;
      }
      expect(tried, greaterThan(1));
      await close(t);
    });

    testWidgets('a transfer, sent now or talked to first', (t) async {
      await open(t);
      final id = await onACallWith202(t);
      await t.tap(button('Transfer'));
      await settle(t);
      for (final n in ['205', '2012', '0355501234', '+61355501234']) {
        await t.enterText(find.byType(TextField), '');
        await t.pump();
        await t.enterText(find.byType(TextField), n);
        await t.pump();
        final typed = button('Transfer to');
        await t.tap(
          typed.evaluate().isEmpty ? button(RegExp('.*, $n')) : typed.first,
        );
        await t.pump();
        await t.tap(button('Send now'));
        await settle(t);
        await refused(t, 'send now $n');
        await t.tap(button('Talk to'));
        await settle(t);
        await refused(t, 'talk first $n');
      }
      expect(engine.activeCalls.single.id, id);
      await close(t);
    });

    testWidgets('a transfer to 201, who is a colleague', (t) async {
      await open(t);
      await onACallWith202(t);
      await t.tap(button('Transfer'));
      await settle(t);
      await t.enterText(find.byType(TextField), '201');
      await t.pump();
      final name = fixtureColleagues()
          .firstWhere((c) => c.extensionValue == '201')
          .name;
      await t.tap(button(name));
      await t.pump();
      await t.tap(button('Send now'));
      await settle(t);
      await refused(t, 'send now');
      await t.tap(button('Talk to'));
      await settle(t);
      await refused(t, 'talk first');
      await close(t);
    });

    testWidgets('the same transfer goes to an extension on the list', (
      t,
    ) async {
      await open(t);
      final id = await onACallWith202(t);
      await engine.transferBlind(id, '204');
      expect(engine.asked, ['transfer 204']);
      await close(t);
    });

    testWidgets('add call: the first call comes to no harm', (t) async {
      await open(t);
      final id = await onACallWith202(t);
      await t.tap(button('Add call'));
      await settle(t);
      for (final d in '201'.split('')) {
        await t.tap(button(d).first);
        await t.pump();
      }
      await t.tap(find.bySemanticsLabel('Call'));
      await settle(t);
      await refused(t, 'add call');
      expect(engine.activeCalls.single.id, id);
      expect(engine.activeCalls.single.state, CallState.connected);
      await close(t);
    });

    testWidgets('no link starts a call, whatever is in it', (t) async {
      await open(t);
      for (final link in [
        'tel:201',
        'tel:202',
        'sip:202@bench.voiceplatform.test',
        'vpapp://call/202',
        'vpapp://signin/202',
        'https://portal.example/app/call/202',
        'https://portal.example/app/signin/202/201',
      ]) {
        links.add(Uri.parse(link));
        await settle(t);
        expect(engine.asked, isEmpty, reason: link);
        expect(engine.activeCalls, isEmpty, reason: link);
      }
      expect(phone.dialled, isEmpty);
      await close(t);
    });

    testWidgets('a call from 201 rings and is answered', (t) async {
      await open(t);
      await t.runAsync(
        () async => engine.simulateIncoming(remoteNumber: '201'),
      );
      await settle(t);
      await t.tap(button('Answer'));
      await settle(t);
      expect(engine.activeCalls.single.state, CallState.connected);
      expect(engine.asked, isEmpty);
      await close(t);
    });
  });
}
