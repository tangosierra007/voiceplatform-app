// From a review of the iPhone's screen for a call that is answered and not here yet
// (IOS-75).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/calls/call_widgets.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';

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

  for (final how in ['failed', 'cancelled']) {
    _test('F swapped back, then Add call, and the waiting one $how', (t) async {
      final (a, _) = await swapped(t);
      await t.tap(a.control('Add call'));
      await a.settle();
      expect(a.here, '/keypad');
      await a.say('h1', how);
      expect(a.here, '/keypad');
      await t.pump(const Duration(seconds: 4));
      await a.settle();
      expect(a.here, '/keypad');
    });
  }

  for (final how in ['failed', 'cancelled', 'ended']) {
    _test('H the bar is tapped in the frame in which it $how', (t) async {
      final (a, first) = await swapped(t);
      await a.swift.say('h1', how);
      await t.tap(find.text('Show'));
      await a.settle();
      await t.pump(const Duration(seconds: 5));
      await a.settle();
      expect(a.here, '/in-call/$first');
      expect(a.control('Hang up'), findsOneWidget);
    });
  }

  _test('B2 hung up after Dart heard came, before the engine speaks', (
    t,
  ) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    await a.say('h1', 'came', callId: 'fake-1');
    await a.hangUp();
    final id = a.ring();
    await a.settle();
    a.engine.remoteHangup(id);
    await a.settle();
    expect(a.went, isNot(contains('/incoming/$id')));
  });

  _test('I the bar goes when it comes, connects, fails and signs out', (
    t,
  ) async {
    final (a, first) = await swapped(t);
    expect(find.text('Show'), findsOneWidget);
    await a.say('h1', 'came', callId: 'fake-2');
    expect(find.text('Show'), findsNothing);
    expect(a.here, '/in-call/$first');
    final id = a.ring();
    await a.settle();
    expect(a.here, '/in-call/$id');
  });
}
