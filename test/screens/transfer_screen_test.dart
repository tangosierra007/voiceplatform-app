// Desks in Transfer (spec 31 step 4, G14; task 471, FU141): the Transfer
// picker lists the desks from `GET /directory/colleagues` after the
// colleagues, each with its live presence, so a front desk can be picked by
// name. (The fixture's own "Reception" is a colleague on 201, so the desk
// here is "Front desk", as in contacts_desks_test.) The platform leaves
// out a desk an admin switched out of the apps (66-c), so the picker shows
// exactly what the reply lists.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';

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

/// Records the calls the screen starts.
class _SpyEngine extends FakeCallEngine {
  _SpyEngine()
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);
  final called = <String>[];

  @override
  Future<String> call(String number, {String? callerId}) {
    called.add(number);
    return super.call(number, callerId: callerId);
  }
}

final _engines = <_SpyEngine>[];

final _now = DateTime.utc(2026, 10, 27, 0, 10);

Map<String, Object?> _desk(String ext, String name, String presence) => {
  'extensionId': '70000000-0000-4000-8000-000000000$ext',
  'extension': ext,
  'name': name,
  'initials': name[0],
  'presence': {'extension': ext, 'presence': presence},
};

/// The fixture's people plus two desks. A third desk, Loading dock on 212,
/// is switched out of the apps: the platform leaves it out of the reply.
Colleagues _withDesks() {
  final people = fixtureDirectory(now: _now);
  return Colleagues(
    total: people.total,
    freeNow: people.freeNow,
    items: people.items,
    desks: [
      Desk.fromJson(_desk('210', 'Front desk', 'available')),
      Desk.fromJson(_desk('211', 'Warehouse phone', 'offline')),
    ],
    desksFree: 1,
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  for (final e in _engines) {
    await e.dispose();
  }
  _engines.clear();
}

/// An answered call, then Transfer: the caller waits on hold.
Future<(_SpyEngine, String)> _toTransfer(
  WidgetTester tester, {
  Colleagues? directory,
  LiveEvents? live,
}) async {
  usePhone(tester);
  final e = _SpyEngine();
  _engines.add(e);
  await e.start();
  await e.register(_account);
  await tester.pumpWidget(
    await appUnderTest(
      engine: e,
      mic: FakeMic(),
      clock: () => _now,
      directory: directory ?? _withDesks(),
      live: live,
    ),
  );
  await _settle(tester);
  late String id;
  await tester.runAsync(() async {
    id = e.simulateIncoming(remoteNumber: '+61491570737');
  });
  await _settle(tester);
  await tester.tap(find.bySemanticsLabel('Answer'));
  await _settle(tester);
  await tester.tap(find.bySemanticsLabel('Transfer'));
  await _settle(tester);
  expect(find.byType(TransferScreen), findsOneWidget);
  return (e, id);
}

/// The picker's list (the search field has a Scrollable of its own).
Finder _list() => find
    .descendant(
      of: find.descendant(
        of: find.byType(TransferScreen),
        matching: find.byType(ListView),
      ),
      matching: find.byType(Scrollable),
    )
    .first;

Future<void> _scrollTo(WidgetTester t, Finder f) =>
    t.scrollUntilVisible(f, 200, scrollable: _list());

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a desk is listed and can be picked', (tester) async {
    final (e, id) = await _toTransfer(tester);
    // The colleagues are listed as before; the desks come after them, marked
    // as desks, each with its presence.
    expect(find.text('206 · Sales · Available'), findsOneWidget);
    await _scrollTo(tester, find.text('Warehouse phone'));
    expect(find.text('Front desk'), findsOneWidget);
    expect(find.text('210 · Desk · Available'), findsOneWidget);
    expect(find.text('211 · Desk · Offline'), findsOneWidget);
    final mia = tester.getTopLeft(find.text('Mia Rossi')).dy;
    final reception = tester.getTopLeft(find.text('Front desk')).dy;
    expect(reception, greaterThan(mia), reason: 'desks after colleagues');
    await tester.tap(find.bySemanticsLabel(RegExp('^Front desk, ')));
    await tester.pump();
    expect(find.text('Talk to Front desk first'), findsOneWidget);
    await tester.tap(find.text('Send now'));
    await _settle(tester);
    expect(e.transferredTo[id], '210');
    expect(e.activeCalls, isEmpty);
    await _end(tester);
  });

  testWidgets('a desk: "Talk to Front desk first" calls its extension', (
    tester,
  ) async {
    final (e, id) = await _toTransfer(tester);
    await tester.enterText(find.byType(TextField), 'front');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel(RegExp('^Front desk, ')));
    await tester.pump();
    await tester.tap(find.text('Talk to Front desk first'));
    await _settle(tester);
    expect(e.called.single, '210');
    final consult = e.activeCalls.firstWhere((c) => c.id != id).id;
    await tester.runAsync(() async => e.remoteAnswer(consult));
    await _settle(tester);
    expect(find.byType(InCallScreen), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Complete transfer'));
    await _settle(tester);
    expect(e.transferredTo[id], '210');
    await _end(tester);
  });

  testWidgets('search finds a desk by extension', (tester) async {
    await _toTransfer(tester);
    await tester.enterText(find.byType(TextField), '211');
    await tester.pump();
    expect(find.text('Warehouse phone'), findsOneWidget);
    expect(find.text('211 · Desk · Offline'), findsOneWidget);
    expect(find.text('Front desk'), findsNothing);
    expect(find.text('Mia Rossi'), findsNothing);
    // The desk's own row is offered, not a typed "Transfer to 211".
    expect(find.textContaining('Transfer to'), findsNothing);
    // And by name.
    await tester.enterText(find.byType(TextField), 'warehouse');
    await tester.pump();
    expect(find.text('Warehouse phone'), findsOneWidget);
    expect(find.text('Front desk'), findsNothing);
    await _end(tester);
  });

  testWidgets('a hidden desk never appears', (tester) async {
    final events = StreamController<ServerEvent>.broadcast();
    addTearDown(events.close);
    final live = LiveEvents(
      connect: () => events.stream,
      poll: (_) async => (items: null, etag: null),
    );
    // Tear-downs run last first, so this stops LiveEvents before the stream
    // closes. Otherwise the close starts its 1 s reconnect timer, and Flutter
    // 3.50 checks for pending timers after the tear-downs.
    addTearDown(live.dispose);
    await _toTransfer(tester, live: live);
    // Live presence for the switched-out desk's extension still adds no row.
    events.add(
      const ServerEvent('presence', {
        'extension': '212',
        'presence': 'available',
      }),
    );
    await _settle(tester);
    await _scrollTo(tester, find.text('Warehouse phone'));
    expect(find.text('Loading dock'), findsNothing);
    expect(find.textContaining('212 · Desk'), findsNothing);
    // Searched for, it is only an extension typed, as before desks: no
    // desk row and no name.
    await tester.enterText(find.byType(TextField), '212');
    await tester.pump();
    expect(find.text('Loading dock'), findsNothing);
    expect(find.textContaining('· Desk ·'), findsNothing);
    expect(find.text('Transfer to 212'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('a desk\'s live presence updates its row', (tester) async {
    final events = StreamController<ServerEvent>.broadcast();
    addTearDown(events.close);
    final live = LiveEvents(
      connect: () => events.stream,
      poll: (_) async => (items: null, etag: null),
    );
    // As above: stop LiveEvents before the stream closes.
    addTearDown(live.dispose);
    await _toTransfer(tester, live: live);
    await tester.enterText(find.byType(TextField), '210');
    await tester.pump();
    expect(find.text('210 · Desk · Available'), findsOneWidget);
    events.add(
      const ServerEvent('presence', {
        'extension': '210',
        'presence': 'on_call',
      }),
    );
    await _settle(tester);
    expect(find.text('210 · Desk · On a call'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('no desks in the reply: the picker lists colleagues only', (
    tester,
  ) async {
    await _toTransfer(tester, directory: fixtureDirectory(now: _now));
    expect(find.text('206 · Sales · Available'), findsOneWidget);
    expect(find.textContaining('· Desk ·'), findsNothing);
    await _end(tester);
  });

  group('typedTransferTarget with desks', () {
    test('a desk\'s extension is someone: no typed row', () {
      expect(
        typedTransferTarget('210', const [], deskExtensions: ['210']),
        isNull,
      );
      expect(typedTransferTarget('210', const []), '210');
    });

    test('emergency numbers still come through, desks or not', () {
      for (final n in ['000', '112', '106', '+61 000']) {
        expect(
          typedTransferTarget(n, const [], deskExtensions: ['210', '211']),
          typedTransferTarget(n, const []),
          reason: n,
        );
        expect(typedTransferTarget(n, const []), isNotNull, reason: n);
      }
    });
  });
}
