// From a review of the iPhone's screen for a call that is answered and not here yet
// (IOS-75).

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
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

  _test('A1 swapped back to the first call, the waiting one fails', (t) async {
    final a = await _App.open(t);
    final first = await a.firstCall();
    await a.engine.hold(first);
    await a.say('h1', 'waiting');
    await t.tap(find.text('Swap'));
    await a.settle();
    await t.pump(const Duration(seconds: 1));
    expect(a.here, '/in-call/$first');
    expect(a.engine.activeCalls.single.state, CallState.connected);
    await a.say('h1', 'failed');
    expect(
      a.enabled('Hang up'),
      isTrue,
      reason: 'over a live call, at ${a.here}',
    );
    expect(a.here, '/in-call/$first');
  });

  _test('A2 swapped back: the caller of the waiting one gives up', (t) async {
    final a = await _App.open(t);
    final first = await a.firstCall();
    await a.engine.hold(first);
    await a.say('h1', 'waiting');
    await t.tap(find.text('Swap'));
    await a.settle();
    await t.pump(const Duration(seconds: 1));
    await a.say('h1', 'cancelled');
    expect(a.here, '/in-call/$first');
  });

  _test('A3 swapped back: something still shows the waiting one', (t) async {
    final a = await _App.open(t);
    final first = await a.firstCall();
    await a.engine.hold(first);
    await a.say('h1', 'waiting');
    await t.tap(find.text('Swap'));
    await a.settle();
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('Incoming call'), findsOneWidget);
    // And it leads there, where Hang up is. The first call stays as it was.
    await t.tap(find.text('Show'));
    await a.settle();
    a.showsConnecting();
    expect(a.engine.activeCalls.single.state, CallState.connected);
    await a.hangUp();
    expect(a.swift.ended, ['h1']);
    expect(a.here, '/in-call/$first');
    expect(find.textContaining('Incoming call'), findsNothing);
  });

  _test('B hang up as the INVITE is on its way to Dart', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    await a.hangUp();
    await a.swift.say('h1', 'came', callId: 'fake-1');
    final id = a.ring();
    await a.settle();
    a.engine.remoteHangup(id);
    await a.settle();
    expect(a.went, isNot(contains('/incoming/$id')));
  });

  _test('C a semantics tree of the wait', (t) async {
    final h = t.ensureSemantics();
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    final out = <String>[];
    void visit(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (d.label.isNotEmpty) out.add('[${d.label}]${d.rect}');
      n
          .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
          .forEach(visit);
    }

    visit(
      t.binding.renderViews.single.owner!.semanticsOwner!.rootSemanticsNode!,
    );
    expect(out.where((l) => l.startsWith('[ ]')), isEmpty);
    h.dispose();
  });

  // Decided: whatever rings takes the note away, since nobody can tell whether it is
  // the same call.
  _test('D an unrelated call takes the note away', (t) async {
    final a = await _App.open(t);
    final first = await a.firstCall();
    await a.say('h1', 'waiting');
    await a.say('h1', 'failed');
    await t.pump(const Duration(seconds: 3));
    await a.settle();
    final other = a.ring(number: '+61491570156');
    await a.settle();
    a.engine.remoteHangup(other);
    a.engine.remoteHangup(first);
    await a.settle();
    await t.pump(const Duration(milliseconds: 600));
    expect(find.byType(NotConnectedSheet), findsNothing);
  });
}
