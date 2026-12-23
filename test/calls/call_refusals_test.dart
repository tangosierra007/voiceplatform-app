// In-call buttons the engine refuses, and calls it refuses late.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

/// Refuses what is named in [refuse].
class _Engine extends FakeCallEngine {
  _Engine()
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);
  final refuse = <String>{};
  final asked = <String>[];

  Future<void> _do(String what, Future<void> Function() then) async {
    asked.add(what);
    if (refuse.contains(what)) throw const InvalidState('refused');
    await then();
  }

  /// Set, a call shows as dialling until this says how it went.
  Completer<void>? lateRefusal;

  @override
  Future<String> call(String number, {String? callerId}) async {
    final id = await super.call(number, callerId: callerId);
    await lateRefusal?.future;
    return id;
  }

  @override
  Future<void> hold(String id) => _do('hold', () => super.hold(id));
  @override
  Future<void> resume(String id) => _do('resume', () => super.resume(id));
  @override
  Future<void> setMuted(bool m) => _do('mute', () => super.setMuted(m));
  @override
  Future<void> setAudioRoute(AudioRoute r) =>
      _do('route', () => super.setAudioRoute(r));
  @override
  Future<void> merge(String a, String b) =>
      _do('merge', () => super.merge(a, b));
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

/// The app with a call ringing.
Future<_Engine> _ringing(WidgetTester tester) async {
  usePhone(tester);
  final e = _Engine();
  await e.start();
  await e.register(
    const SipAccount(
      authUsername: 'mock-202-pixel8',
      password: 'test-password',
      domain: 'sip.demo-co.example',
      outboundProxy: 'sip:sip.voiceplatform.example:5061;transport=tls',
      displayName: 'Ava Nguyen',
      expiresSeconds: 600,
      instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
    ),
  );
  await tester.pumpWidget(await appUnderTest(engine: e));
  await _settle(tester);
  await tester.runAsync(
    () async => e.simulateIncoming(remoteNumber: '+61491570737'),
  );
  await _settle(tester);
  return e;
}

Future<void> _end(WidgetTester t, _Engine e) async {
  await t.pumpWidget(const SizedBox());
  await e.dispose();
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('refused hold, mute and speaker are said, briefly', (
    tester,
  ) async {
    final e = await _ringing(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    e.refuse.addAll(['hold', 'mute', 'route']);
    for (final (button, text) in [
      ('Hold', "Couldn't put the call on hold."),
      ('Mute', "Couldn't mute. They may still hear you."),
      ('Speaker', "Couldn't change where the call plays."),
    ]) {
      final hangUp = tester.getRect(find.bySemanticsLabel('Hang up'));
      await tester.tap(find.bySemanticsLabel(button));
      await _settle(tester);
      expect(find.text(text), findsOneWidget);
      // Nothing moves, and Hang up isn't covered.
      expect(tester.getRect(find.bySemanticsLabel('Hang up')), hangUp);
      expect(tester.getRect(find.text(text)).overlaps(hangUp), isFalse);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text(text), findsNothing);
    }
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });

  // The engine can refuse once the call screen is up.
  testWidgets('a call refused after its screen has opened is said', (
    tester,
  ) async {
    final e = await _ringing(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    final first = e.activeCalls.single.id;
    for (final (error, text) in [
      (const InvalidState('refused'), "The call didn't start. Try again."),
      (const NotRegistered(), 'Not connected yet. Try again in a moment.'),
    ]) {
      e.lateRefusal = Completer<void>();
      String? got = 'none yet';
      final from = tester.element(find.byType(InCallScreen));
      final started = startCallWith(
        from,
        ProviderScope.containerOf(from).read,
        '0491570737',
      ).then((id) => got = id);
      await _settle(tester);
      expect(e.activeCalls, hasLength(2));
      expect(e.activeCalls.first.state, CallState.heldByMe);
      expect(find.text('Calling'), findsOneWidget);
      await tester.runAsync(() async {
        e.remoteEnd(
          e.activeCalls.singleWhere((c) => c.id != first).id,
          EndReason.failed,
        );
        e.lateRefusal!.completeError(error);
        await started;
      });
      await _settle(tester);
      expect(got, isNull);
      expect(find.text(text), findsOneWidget);
      expect(
        tester
            .getRect(find.text(text))
            .overlaps(tester.getRect(find.bySemanticsLabel('Hang up'))),
        isFalse,
      );
      expect(e.activeCalls.single.id, first);
      expect(e.activeCalls.single.state, CallState.connected);
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
    }

    // The only call, from the keypad: said there, with the number kept.
    await tester.runAsync(() async => e.remoteHangup(first));
    await _settle(tester);
    for (final d in '0491570737'.split('')) {
      final key = RegExp('^$d( |,|\$)');
      await tester.tap(
        find
            .byWidgetPredicate(
              (w) =>
                  w is Semantics &&
                  w.properties.button == true &&
                  key.hasMatch(w.properties.label ?? ''),
            )
            .first,
      );
      await tester.pump();
    }
    e.lateRefusal = Completer<void>();
    await tester.tap(find.bySemanticsLabel('Call'));
    await _settle(tester);
    expect(find.byType(InCallScreen), findsOneWidget);
    await tester.runAsync(() async {
      e.remoteEnd(e.activeCalls.single.id, EndReason.failed);
      e.lateRefusal!.completeError(const InvalidState('refused'));
    });
    await _settle(tester);
    await _settle(tester);
    expect(find.byType(InCallScreen), findsNothing);
    expect(find.text("The call didn't start. Try again."), findsOneWidget);
    expect(find.text('0491 570 737'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });

  testWidgets('refused resume and unmute are said', (tester) async {
    final e = await _ringing(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Mute'));
    await tester.tap(find.bySemanticsLabel('Hold'));
    await _settle(tester);
    e.refuse.addAll(['resume', 'mute']);
    await tester.tap(find.bySemanticsLabel('Hold'));
    await _settle(tester);
    expect(find.text("Couldn't take the call off hold."), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Mute'));
    await _settle(tester);
    expect(
      find.text("Couldn't unmute. They may not hear you."),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });

  // Android's engine no longer reports a failure for a merge that worked (#111).
  testWidgets('a refused merge is said, and one that works is not', (
    tester,
  ) async {
    final e = await _ringing(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Hold'));
    await _settle(tester);
    await tester.runAsync(
      () async => e.simulateIncoming(remoteNumber: '+61491571266'),
    );
    await _settle(tester);
    // With a call up, the screen counts no touch at first.
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    final before = [for (final c in e.activeCalls) (c.id, c.state)];
    expect(before, hasLength(2));

    e.refuse.add('merge');
    await tester.tap(find.bySemanticsLabel('Merge'));
    await _settle(tester);
    expect(find.text(mergeRefused), findsOneWidget);
    expect([for (final c in e.activeCalls) (c.id, c.state)], before);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text(mergeRefused), findsNothing);

    e.refuse.clear();
    await tester.tap(find.bySemanticsLabel('Merge'));
    await _settle(tester);
    expect(e.asked.where((a) => a == 'merge'), hasLength(2));
    expect(e.merged, hasLength(2));
    expect(find.text(mergeRefused), findsNothing);
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });

  testWidgets('a refused route from the sheet is said', (tester) async {
    final e = await _ringing(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    await tester.runAsync(
      () async =>
          e.simulateAudioDevices({AudioRoute.speaker, AudioRoute.bluetooth}),
    );
    await _settle(tester);
    e.refuse.add('route');
    await tester.tap(find.bySemanticsLabel(RegExp('^Audio: ')));
    await _settle(tester);
    await tester.tap(find.text('Bluetooth'));
    await _settle(tester);
    await _settle(tester);
    expect(find.text("Couldn't change where the call plays."), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });

  testWidgets('Transfer: a refused hold is said; a refused resume still goes '
      'back to the call', (tester) async {
    final e = await _ringing(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    e.refuse.add('hold');
    await tester.tap(find.bySemanticsLabel('Transfer'));
    await _settle(tester);
    expect(find.byType(TransferScreen), findsOneWidget);
    expect(find.text("Couldn't put the call on hold."), findsWidgets);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(find.byType(TransferScreen), findsNothing);

    e.refuse
      ..clear()
      ..add('resume');
    await tester.tap(find.bySemanticsLabel('Transfer'));
    await _settle(tester);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(find.byType(TransferScreen), findsNothing);
    expect(find.byType(InCallScreen), findsOneWidget);
    expect(find.text("Couldn't take the call off hold."), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });
}
