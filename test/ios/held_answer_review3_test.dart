// From a review of the iPhone's screen for a call that is answered and not here yet
// (IOS-75).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/calls/call_widgets.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/not_connected_sheet.dart';

import '../support/app_harness.dart';
import '../support/held_answers_channel.dart';
import '../support/phone.dart';

const _caller = '+61355501200';

class _App {
  _App(this.t, this.swift, this.engine);
  final WidgetTester t;
  final FakeHeldAnswers swift;
  final FakeCallEngine engine;

  /// Every page the app has been on, in order.
  final went = <String>[];

  static Future<_App> open(
    WidgetTester t, {
    List<(String, String)> before = const [],
    AuthState auth = const SignedIn('d1'),
    ScriptedAuth? authController,
    AppConfig? update,
  }) async {
    usePhone(t);
    final a = _App(
      t,
      FakeHeldAnswers(before: before),
      FakeCallEngine(
        outgoing: OutgoingScript.manual,
        registerAfter: Duration.zero,
      ),
    );
    await a.engine.start();
    addTearDown(a.engine.dispose);
    await t.pumpWidget(
      await appUnderTest(
        engine: a.engine,
        held: a.swift.dart,
        auth: auth,
        authController: authController,
        updateRequired: update,
      ),
    );
    final delegate = a.c.read(routerProvider).routerDelegate;
    a.went.add(delegate.currentConfiguration.uri.path);
    delegate.addListener(() {
      final to = delegate.currentConfiguration.uri.path;
      if (a.went.last != to) a.went.add(to);
    });
    await a.settle();
    return a;
  }

  ProviderContainer get c =>
      ProviderScope.containerOf(t.element(find.byType(Navigator).first));
  String get here => went.last;

  Future<void> settle() async {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    await t.pump();
  }

  Future<void> say(String id, String what, {String? callId}) async {
    await swift.say(id, what, callId: callId);
    await settle();
  }

  /// The fake engine numbers its calls.
  int _calls = 0;
  String ring({String number = _caller, String? name}) {
    final id = engine.simulateIncoming(remoteNumber: number, remoteName: name);
    expect(id, 'fake-${++_calls}');
    return id;
  }

  /// Its INVITE is here: Swift says which call it is, and then the engine speaks.
  Future<String> comes(String id, {String? name}) async {
    await swift.say(id, 'came', callId: 'fake-${_calls + 1}');
    final call = ring(name: name);
    await settle();
    return call;
  }

  Future<String> firstCall() async {
    final id = ring(number: '+61491570737');
    await engine.answer(id);
    await settle();
    return id;
  }

  bool enabled(String label) =>
      t.widget<CallControl>(control(label)).onPressed != null;
  Finder control(String label) => find.byWidgetPredicate(
    (w) => w is CallControl && (w.semanticLabel ?? w.label) == label,
  );

  Future<void> hangUp() async {
    await t.tap(control('Hang up'));
    await settle();
  }

  void showsConnecting() {
    expect(find.byType(InCallScreen), findsOneWidget);
    expect(find.text('Incoming call'), findsOneWidget);
    expect(find.text('Connecting'), findsOneWidget);
  }
}

void _test(String name, Future<void> Function(WidgetTester t) body) =>
    testWidgets(
      name,
      body,
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

void main() {
  setUpAll(loadAppFonts);

  Future<(_App, String)> swapped(WidgetTester t) async {
    final a = await _App.open(t);
    final first = await a.firstCall();
    await a.engine.hold(first);
    await a.say('h1', 'waiting');
    await t.tap(find.text('Swap'));
    await a.settle();
    await t.pump(const Duration(seconds: 1));
    expect(a.here, '/in-call/$first');
    return (a, first);
  }

  _test('K the first ends behind the emergency sheet, the other waits on', (
    t,
  ) async {
    final (a, first) = await swapped(t);
    await t.tap(a.control('Add call'));
    await a.settle();
    unawaited(
      showEmergencySheet(t.element(find.byType(Navigator).last), '000'),
    );
    await t.pump(const Duration(milliseconds: 600));
    expect(find.byType(EmergencySheet), findsOneWidget);
    a.engine.remoteHangup(first);
    await a.settle();
    Navigator.of(t.element(find.byType(EmergencySheet))).pop();
    await t.pump(const Duration(milliseconds: 600));
    await a.settle();
    expect(a.here, '/in-call/h1');
  });

  _test('N lost behind the keypad of a live call: the sheet comes after it', (
    t,
  ) async {
    final (a, first) = await swapped(t);
    await t.tap(a.control('Add call'));
    await a.settle();
    expect(a.here, '/keypad');
    await a.say('h1', 'failed');
    await t.pump(const Duration(seconds: 5));
    expect(a.here, '/keypad');
    expect(find.byType(NotConnectedSheet), findsNothing);
    a.engine.remoteHangup(first);
    await a.settle();
    await t.pump(const Duration(milliseconds: 600));
    expect(find.byType(NotConnectedSheet), findsOneWidget);
    expect(a.here, '/keypad');
  });

  _test('L the redirect leaves the emergency sheet alone', (t) async {
    final a = await _App.open(t);
    unawaited(
      showEmergencySheet(t.element(find.byType(Navigator).last), '000'),
    );
    await t.pump(const Duration(milliseconds: 600));
    await a.say('h1', 'waiting');
    a.c.read(routerProvider).refresh();
    await a.settle();
    await t.pump(const Duration(milliseconds: 600));
    expect(find.byType(EmergencySheet), findsOneWidget);
  });

  _test('M no frame of anything else in the ordinary second', (t) async {
    final a = await _App.open(t);
    await a.swift.say('h1', 'waiting');
    await t.pump();
    a.showsConnecting();
    await t.pump(const Duration(seconds: 1));
    await a.swift.say('h1', 'came', callId: 'fake-1');
    await t.pump();
    a.showsConnecting();
    final id = a.ring();
    final frames = <String>[];
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 16));
      frames.add(
        '${find.byType(InCallScreen).evaluate().length}/${a.control('Hang up').evaluate().length}/${find.text('Connecting').evaluate().length}/${a.here}',
      );
      if (i == 3) await t.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    expect(
      frames.where((f) => f.startsWith('1/0')),
      isEmpty,
      reason: '$frames',
    );
    expect(a.went.where((w) => w != '/starting'), [
      '/keypad',
      '/in-call/h1',
      '/in-call/$id',
    ]);
  });

  _test('M no empty frame of a call that is answered at once', (t) async {
    final a = await _App.open(t);
    final first = await a.firstCall();
    await a.engine.hold(first);
    await a.settle();
    await a.say('h1', 'waiting');
    await a.swift.say('h1', 'came', callId: 'fake-2');
    await a.engine.answer(a.ring());
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 16));
      for (final s in find.byType(InCallScreen).evaluate()) {
        expect(
          find.descendant(
            of: find.byWidget(s.widget),
            matching: a.control('Hang up'),
          ),
          findsWidgets,
          reason: 'frame $i of ${(s.widget as InCallScreen).callId}',
        );
      }
      if (i == 6) await t.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    expect(a.here, '/in-call/fake-2');
  });
}
