// A call is put on hold for a number that the engine then refuses, an emergency
// number above all: the call comes back, once (resumeHeld in call_actions.dart).
// Hang up brings a call back as well (calls_together.dart). The two never do it
// together. The engine refuses here; no emergency number is typed or set.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

const _ann = '+61491570006', _bob = '+61491579455', _cat = '+61491570737';

class _Engine extends FakeCallEngine {
  _Engine()
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);

  /// What was asked, by number.
  final did = <String>[];

  /// Set, the call shows, and is refused only when this completes.
  Completer<void>? shows;

  /// The hold is heard of only once the new call shows.
  bool holdsLate = false;
  void Function()? _late;

  String _n(String id) =>
      activeCalls
          .where((c) => c.id == id)
          .map((c) => c.remoteNumber)
          .firstOrNull ??
      'gone';

  @override
  Future<String> call(String number, {String? callerId}) async {
    did.add('call $number');
    if (shows case final shows?) {
      await super.call(number, callerId: callerId);
      _late?.call();
      await shows.future;
    }
    throw const EmergencyNumberUseDialler();
  }

  @override
  Future<void> hold(String callId) async {
    did.add('hold ${_n(callId)}');
    if (!holdsLate) return super.hold(callId);
    _late = () => unawaited(super.hold(callId));
  }

  @override
  Future<void> resume(String callId) {
    did.add('resume ${_n(callId)}');
    return super.resume(callId);
  }

  @override
  Future<void> hangup(String callId) {
    did.add('hangup ${_n(callId)}');
    return super.hangup(callId);
  }
}

void main() {
  setUpAll(loadAppFonts);

  Future<_Engine> open(WidgetTester t) async {
    usePhone(t);
    final e = _Engine();
    await e.start();
    await e.register(
      const SipAccount(
        authUsername: 'mock-202',
        password: 'test-password',
        domain: 'sip.demo-co.example',
        outboundProxy: 'sips:edge.example.test:5061',
        displayName: 'Ava Nguyen',
        expiresSeconds: 600,
        instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
      ),
    );
    await t.pumpWidget(await appUnderTest(engine: e));
    return e;
  }

  Future<void> settle(WidgetTester t) async {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    await t.pump();
  }

  Future<void> up(WidgetTester t, _Engine e, String number) async {
    final id = e.simulateIncoming(remoteNumber: number);
    await settle(t);
    for (final c in e.activeCalls) {
      if (c.state == CallState.connected) await e.hold(c.id);
    }
    await e.answer(id);
    await settle(t);
  }

  Future<void> place(WidgetTester t) async {
    final page = t.element(find.byType(Navigator).last);
    unawaited(startCallWith(page, ProviderScope.containerOf(page).read, _cat));
    await settle(t);
    await settle(t);
  }

  Future<void> close(WidgetTester t, _Engine e) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
    await e.dispose();
  }

  Map<String, CallState> calls(_Engine e) => {
    for (final c in e.activeCalls) c.remoteNumber: c.state,
  };

  testWidgets('one call: held, refused, back once', (t) async {
    final e = await open(t);
    await up(t, e, _ann);
    e.did.clear();
    await place(t);
    expect(e.did, ['hold $_ann', 'call $_cat', 'resume $_ann']);
    expect(calls(e), {_ann: CallState.connected});
    expect(find.byType(EmergencySheet), findsOneWidget);
    await close(t, e);
  }, variant: _both);

  testWidgets('with another on hold already: only the active one', (t) async {
    final e = await open(t);
    await up(t, e, _ann);
    await up(t, e, _bob);
    e.did.clear();
    await place(t);
    expect(e.did, ['hold $_bob', 'call $_cat', 'resume $_bob']);
    expect(calls(e), {_ann: CallState.heldByMe, _bob: CallState.connected});
    await close(t, e);
  }, variant: _both);

  testWidgets('two merged: both, each asked for once', (t) async {
    final e = await open(t);
    await up(t, e, _ann);
    await up(t, e, _bob);
    await e.merge(e.activeCalls.first.id, e.activeCalls.last.id);
    await settle(t);
    e.did.clear();
    await place(t);
    expect(e.did, [
      'hold $_ann',
      'hold $_bob',
      'call $_cat',
      'resume $_ann',
      'resume $_bob',
    ]);
    expect(calls(e), {_ann: CallState.connected, _bob: CallState.connected});
    await close(t, e);
  }, variant: _both);

  for (final late in [false, true]) {
    testWidgets('hung up on its screen before the engine refuses it, '
        '${late ? 'the hold heard of late' : 'on hold by then'}: back once', (
      t,
    ) async {
      final e = await open(t);
      await up(t, e, _ann);
      e
        ..did.clear()
        ..holdsLate = late
        ..shows = Completer();
      await place(t);
      expect(calls(e), {_ann: CallState.heldByMe, _cat: CallState.dialling});
      await t.tap(find.bySemanticsLabel('Hang up'));
      await settle(t);
      e.shows!.complete();
      await settle(t);
      expect(e.did, [
        'hold $_ann',
        'call $_cat',
        'hangup $_cat',
        'resume $_ann',
      ]);
      expect(calls(e), {_ann: CallState.connected});
      await close(t, e);
    }, variant: _both);
  }
}
