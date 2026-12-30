// iPhone: a call answered on iOS's screen before the platform has sent it. The app has
// a screen for it, though the engine has no call yet (IOS-75).
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/calls/held_answer.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/calls/call_widgets.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/not_connected_sheet.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/screens/signin/update_screen.dart';

import '../support/app_harness.dart';
import '../support/held_answers_channel.dart';
import '../support/phone.dart';

const _failed = "The call didn't connect";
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

  _test('its screen at once: Connecting, and only Hang up works', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    a.showsConnecting();
    for (final b in [
      'Mute',
      'Keypad',
      'Speaker',
      'Hold',
      'Transfer',
      'Add call',
    ]) {
      expect(a.enabled(b), isFalse, reason: b);
    }
    expect(a.enabled('Hang up'), isTrue);
    for (final not in ['CONNECTED', 'INCOMING CALL', 'ENCRYPTED', 'HD']) {
      expect(find.text(not), findsNothing, reason: not);
    }
    expect(find.byType(CallTimer), findsNothing);
    expect(find.byType(LiveWaveform), findsNothing);
    expect(a.engine.activeCalls, isEmpty, reason: 'no call to hold or merge');
  });

  _test('the ordinary second: the same screen goes on to the call', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    final line = t.getTopLeft(find.text('Connecting')).dy;
    final mute = t.getCenter(a.control('Mute'));
    final id = await a.comes('h1', name: 'Mia Rossi');
    expect(find.text('Mia Rossi'), findsOneWidget);
    expect(find.text('Connecting'), findsOneWidget);
    expect(t.getTopLeft(find.text('Connecting')).dy, line, reason: 'no jump');
    expect(t.getCenter(a.control('Mute')), mute);
    expect(a.enabled('Speaker'), isFalse);
    await a.engine.answer(id);
    await a.settle();
    expect(find.text('Connecting'), findsNothing);
    expect(find.byType(CallTimer), findsOneWidget);
    expect(t.getCenter(a.control('Mute')), mute);
    expect(a.enabled('Mute'), isTrue);
    expect(a.went.sublist(a.went.indexOf('/keypad')), [
      '/keypad',
      '/in-call/h1',
      '/in-call/$id',
    ]);
    // Then it is a call like any other.
    a.engine.remoteHangup(id);
    await a.settle();
    expect(a.here, '/keypad');
    await t.pump(const Duration(seconds: 5));
  });

  _test('a call that connects without ringing first', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    final id = await a.comes('h1');
    a.engine.simulateState(id, CallState.connected);
    await a.settle();
    expect(a.here, '/in-call/$id');
    expect(a.c.read(heldAnswerProvider), isNull);
  });

  _test('Hang up ends it, and leads back to where the person was', (t) async {
    final a = await _App.open(t);
    a.c.read(routerProvider).go(Routes.recents);
    await a.settle();
    await a.say('h1', 'waiting');
    await a.hangUp();
    expect(a.swift.ended, ['h1']);
    expect(a.here, '/recents');
    await a.say('h1', 'failed');
    expect(a.here, '/recents');
    expect(find.text(_failed), findsNothing);
  });

  _test('Hang up as its call comes', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    await a.say('h1', 'came', callId: 'fake-1');
    a.showsConnecting();
    await a.hangUp();
    expect(a.swift.ended, ['h1']);
    expect(a.here, '/keypad');
  });

  _test('it never came: said for three seconds, then back', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    await a.say('h1', 'failed');
    expect(find.text(_failed), findsOneWidget);
    expect(find.text('Connecting'), findsNothing);
    expect(a.enabled('Hang up'), isFalse);
    await t.pump(const Duration(milliseconds: 2900));
    expect(find.text(_failed), findsOneWidget);
    await t.pump(const Duration(milliseconds: 200));
    await a.settle();
    expect(a.here, '/keypad');
    expect(find.byType(InCallScreen), findsNothing);
  });

  _test('the caller gave up: Call ended, for a moment', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    await a.say('h1', 'cancelled');
    expect(find.text('Call ended'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 1600));
    await a.settle();
    expect(a.here, '/keypad');
    expect(find.text(_failed), findsNothing);
  });

  _test('the engine would not have it, and says nothing of it', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    await a.say('h1', 'came', callId: 'x');
    await a.say('h1', 'ended');
    expect(a.here, '/keypad');
  });

  _test('it comes late and rings: that comes first', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    await a.say('h1', 'failed');
    await t.pump(const Duration(seconds: 1));
    final id = a.ring();
    await a.settle();
    expect(a.here, '/incoming/$id');
    await t.pump(const Duration(seconds: 5));
    await a.settle();
    expect(a.here, '/incoming/$id');
    await a.engine.decline(id);
    await a.settle();
    expect(a.here, '/keypad');
  });

  _test('another call rings meanwhile, and then goes', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    final id = a.ring();
    await a.settle();
    expect(a.here, '/incoming/$id');
    a.engine.remoteHangup(id);
    await a.settle();
    expect(a.here, '/in-call/h1');
    a.showsConnecting();
  });

  group('during a first call', () {
    for (final way in ['never came', 'hung up', 'came']) {
      _test('the second one $way', (t) async {
        final a = await _App.open(t);
        final first = await a.firstCall();
        expect(a.here, '/in-call/$first');
        await a.engine.hold(first);
        await a.say('h1', 'waiting');
        expect(a.here, '/in-call/h1');
        a.showsConnecting();
        expect(a.enabled('Merge'), isFalse);
        switch (way) {
          case 'never came':
            await a.say('h1', 'failed');
            await t.pump(const Duration(seconds: 3));
            await a.settle();
            expect(a.here, '/in-call/$first');
          case 'hung up':
            await a.hangUp();
            expect(a.here, '/in-call/$first');
          case _:
            final id = await a.comes('h1');
            expect(a.here, '/in-call/$id');
            expect(a.went, isNot(contains('/incoming/$id')));
        }
        expect(a.engine.activeCalls.first.id, first);
        await t.pump(const Duration(seconds: 1));
      });
    }

    for (final (how, words) in [
      ('failed', "The other call didn't connect."),
      ('cancelled', 'The other call ended.'),
    ]) {
      _test('the second one $how: said on the first one, at once', (t) async {
        final a = await _App.open(t);
        final first = await a.firstCall();
        await a.engine.hold(first);
        await a.say('h1', 'waiting');
        await a.say('h1', how);
        expect(a.here, '/in-call/$first');
        expect(find.text(words), findsOneWidget);
        await t.pump(const Duration(seconds: 1));
        expect(a.enabled('Hang up'), isTrue);
        await t.pump(const Duration(seconds: 4));
        expect(find.text(words), findsNothing);
      });
    }

    _test('the first ends while the second waits', (t) async {
      final a = await _App.open(t);
      final first = await a.firstCall();
      await a.say('h1', 'waiting');
      a.engine.remoteHangup(first);
      await a.settle();
      expect(a.here, '/in-call/h1');
      a.showsConnecting();
    });
  });

  _test('two of them: the last answered shows, then the other', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    await a.say('h2', 'waiting');
    expect(a.here, '/in-call/h2');
    await a.say('h1', 'failed');
    expect(find.text('Connecting'), findsOneWidget, reason: 'h2 goes on');
    await a.say('h3', 'waiting');
    await a.say('h3', 'cancelled');
    await t.pump(const Duration(seconds: 2));
    await a.settle();
    expect(a.here, '/in-call/h2');
    a.showsConnecting();
    final id = await a.comes('h2');
    expect(a.here, '/in-call/$id');
  });

  _test('one that is here and not up yet never rings for the next', (t) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    final id = await a.comes('h1');
    await a.say('h2', 'waiting');
    expect(a.here, '/in-call/h2');
    await a.say('h2', 'ended');
    expect(a.here, '/in-call/$id');
    expect(a.went, isNot(contains('/incoming/$id')));
  });

  _test('one that failed, and the next is answered in the same moment', (
    t,
  ) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    await a.say('h1', 'failed');
    await a.say('h2', 'waiting');
    a.showsConnecting();
    final id = await a.comes('h2');
    await a.engine.answer(id);
    await a.settle();
    expect(a.here, '/in-call/$id');
    expect(a.enabled('Hang up'), isTrue);
    a.engine.remoteHangup(id);
    await a.settle();
    await t.pump(const Duration(milliseconds: 600));
    expect(find.byType(NotConnectedSheet), findsOneWidget);
  });

  group('the push started the app', () {
    _test('and the call still waits', (t) async {
      final a = await _App.open(t, before: [('h1', 'waiting')]);
      expect(a.here, '/in-call/h1');
      a.showsConnecting();
      expect(a.went, isNot(contains('/keypad')), reason: 'no flash of it');
    });

    _test('while the sign-in is read', (t) async {
      final auth = ScriptedAuth(const AuthStarting());
      final a = await _App.open(
        t,
        before: [('h1', 'waiting')],
        authController: auth,
      );
      expect(a.here, '/in-call/h1');
      auth.setState(const SignedIn('d1'));
      await a.settle();
      expect(a.here, '/in-call/h1');
      await a.say('h1', 'ended');
      expect(a.here, '/keypad');
    });

    _test('and it failed before the app was there', (t) async {
      final a = await _App.open(t, before: [('h1', 'failed')]);
      expect(a.here, '/keypad');
      expect(find.byType(InCallScreen), findsNothing);
      await t.pump(const Duration(seconds: 1));
    });
  });

  _test('the app must be updated: this first, then that page', (t) async {
    final a = await _App.open(t, update: configWithMinimum('9.0.0'));
    expect(find.byType(UpdateScreen), findsOneWidget);
    await a.say('h1', 'waiting');
    a.showsConnecting();
    await a.say('h1', 'came', callId: 'refused');
    await a.say('h1', 'ended');
    expect(find.byType(UpdateScreen), findsOneWidget);
  });

  group('the emergency sheet is open', () {
    Future<_App> open(WidgetTester t) async {
      final a = await _App.open(t);
      unawaited(
        showEmergencySheet(t.element(find.byType(KeypadScreen)), '000'),
      );
      await t.pump(const Duration(milliseconds: 600));
      return a;
    }

    Future<void> close(_App a) async {
      Navigator.of(a.t.element(find.byType(EmergencySheet))).pop();
      await a.t.pump(const Duration(milliseconds: 600));
      await a.settle();
    }

    _test('nothing takes its place, and then the call shows', (t) async {
      final a = await open(t);
      await a.say('h1', 'waiting');
      expect(find.byType(EmergencySheet), findsOneWidget);
      expect(a.here, '/keypad');
      await close(a);
      expect(a.here, '/in-call/h1');
      a.showsConnecting();
    });

    _test('over before it closes: nothing to show', (t) async {
      final a = await open(t);
      await a.say('h1', 'waiting');
      await a.say('h1', 'cancelled');
      await close(a);
      expect(a.here, '/keypad');
      expect(find.byType(InCallScreen), findsNothing);
    });
  });

  _test('the app is behind another: its screen has gone by the return', (
    t,
  ) async {
    final a = await _App.open(t);
    await a.say('h1', 'waiting');
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await a.swift.say('h1', 'failed');
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await a.settle();
    expect(a.here, '/keypad');
  });

  _test('a sign-out leaves nothing of it', (t) async {
    final auth = ScriptedAuth(const SignedIn('d1'));
    final a = await _App.open(t, authController: auth);
    await a.say('h1', 'waiting');
    await a.say('h1', 'failed');
    auth.setState(const NotSignedIn());
    await a.settle();
    expect(a.c.read(heldAnswerProvider), isNull);
    expect(a.here, '/sign-in');
    await t.pump(const Duration(seconds: 5));
  });

  _test('a screen reader hears each change once', (t) async {
    final h = t.ensureSemantics();
    final a = await _App.open(t);
    final said = <String>[];
    void listen() {
      void visit(SemanticsNode n) {
        final d = n.getSemanticsData();
        if (d.flagsCollection.isLiveRegion && d.label.isNotEmpty) {
          said.add(d.label);
        }
        n.visitChildren((c) {
          visit(c);
          return true;
        });
      }

      visit(
        t.binding.renderViews.single.owner!.semanticsOwner!.rootSemanticsNode!,
      );
    }

    await a.say('h1', 'waiting');
    listen();
    await t.pump(const Duration(seconds: 2));
    listen();
    final id = await a.comes('h1');
    listen();
    await a.engine.answer(id);
    await a.settle();
    listen();
    expect(said, ['Connecting', 'Connected']);
    a.engine.remoteHangup(id);
    await a.settle();
    said.clear();
    await a.say('h2', 'waiting');
    await t.pump(const Duration(seconds: 2));
    await a.say('h2', 'failed');
    listen();
    expect(said, [_failed]);
    await t.pump(const Duration(seconds: 4));
    h.dispose();
  });

  _test('the largest text on a small phone: it scrolls, and Hang up stays', (
    t,
  ) async {
    final a = await _App.open(t);
    t.view.physicalSize = const Size(320, 568) * 2;
    t.platformDispatcher.textScaleFactorTestValue = 3.1;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await a.say('h1', 'waiting');
    expect(t.takeException(), isNull);
    expect(a.control('Hang up').hitTestable(), findsOneWidget);
    await a.say('h1', 'failed');
    expect(t.takeException(), isNull);
    expect(find.text(_failed), findsOneWidget);
    await t.pump(const Duration(seconds: 4));
  });

  group('the note', () {
    final sheet = find.byType(NotConnectedSheet);
    Future<void> slide(_App a) async {
      await a.settle();
      await a.t.pump(const Duration(milliseconds: 600));
    }

    Future<void> away(_App a, Future<void> Function() meanwhile) async {
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        a.t.binding.handleAppLifecycleStateChanged(s);
      }
      await meanwhile();
      await a.settle();
      expect(sheet, findsNothing, reason: 'not behind the lock screen');
      for (final s in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        a.t.binding.handleAppLifecycleStateChanged(s);
      }
      await slide(a);
    }

    _test('after the three seconds, over where the person was', (t) async {
      final a = await _App.open(t);
      a.c.read(routerProvider).go(Routes.contacts);
      await a.settle();
      await a.say('h1', 'waiting');
      await a.say('h1', 'failed');
      expect(sheet, findsNothing);
      await t.pump(const Duration(seconds: 3));
      await slide(a);
      expect(a.here, '/contacts');
      expect(sheet, findsOneWidget);
      expect(find.text(_failed), findsOneWidget);
      expect(find.text(NotConnectedSheet.text), findsOneWidget);
      await t.tap(find.text('Close'));
      await slide(a);
      expect(sheet, findsNothing);
      expect(a.here, '/contacts');
      // Once.
      a.c.read(routerProvider).go(Routes.keypad);
      await slide(a);
      expect(sheet, findsNothing);
    });

    _test('Open Recents: every call, fetched again', (t) async {
      final a = await _App.open(t);
      a.c.read(routerProvider).go(Routes.recents);
      await a.settle();
      a.c.read(recentsFilterProvider.notifier).set(RecentsFilter.missed);
      a.c.read(routerProvider).go(Routes.keypad);
      await a.settle();
      var fetched = 0;
      a.c.listen(historyProvider(RecentsFilter.all), (_, now) {
        if (now.hasValue && !now.isLoading) fetched++;
      });
      await a.settle();
      final before = fetched;
      await a.say('h1', 'waiting');
      await a.say('h1', 'failed');
      await t.pump(const Duration(seconds: 3));
      await slide(a);
      await t.tap(find.text('Open Recents'));
      await slide(a);
      expect(sheet, findsNothing);
      expect(a.here, '/recents');
      expect(a.c.read(recentsFilterProvider), RecentsFilter.all);
      expect(fetched, greaterThan(before));
    });

    for (final how in ['cancelled', 'ended']) {
      _test('none when the call was $how', (t) async {
        final a = await _App.open(t);
        await a.say('h1', 'waiting');
        await a.say('h1', how);
        await t.pump(const Duration(seconds: 4));
        await slide(a);
        expect(a.here, '/keypad');
        expect(sheet, findsNothing);
      });
    }

    _test('at the next opening, when the app was away', (t) async {
      final a = await _App.open(t);
      await a.say('h1', 'waiting');
      await away(a, () => a.swift.say('h1', 'failed'));
      expect(a.here, '/keypad');
      expect(sheet, findsOneWidget);
    });

    _test('it failed before the app was there', (t) async {
      final a = await _App.open(t, before: [('h1', 'failed')]);
      await slide(a);
      expect(a.here, '/keypad');
      expect(sheet, findsOneWidget);
    });

    _test('the sign-in is still being read: once it has been', (t) async {
      final auth = ScriptedAuth(const AuthStarting());
      final a = await _App.open(
        t,
        before: [('h1', 'failed')],
        authController: auth,
      );
      expect(sheet, findsNothing);
      auth.setState(const SignedIn('d1'));
      await slide(a);
      expect(sheet, findsOneWidget);
    });

    _test('not for somebody who has signed out', (t) async {
      final auth = ScriptedAuth(const SignedIn('d1'));
      final a = await _App.open(t, authController: auth);
      await a.say('h1', 'waiting');
      await away(a, () async {
        await a.swift.say('h1', 'failed');
        auth.setState(const NotSignedIn());
      });
      auth.setState(const SignedIn('d2'));
      await slide(a);
      expect(a.here, '/keypad');
      expect(sheet, findsNothing);
    });

    _test('not on the page that says to update', (t) async {
      final a = await _App.open(t, update: configWithMinimum('9.0.0'));
      await a.say('h1', 'waiting');
      await a.say('h1', 'failed');
      await t.pump(const Duration(seconds: 3));
      await slide(a);
      expect(find.byType(UpdateScreen), findsOneWidget);
      expect(sheet, findsNothing);
    });

    _test('it comes late and rings: the note goes for good', (t) async {
      final a = await _App.open(t);
      await a.say('h1', 'waiting');
      await a.say('h1', 'failed');
      await t.pump(const Duration(seconds: 3));
      await slide(a);
      expect(sheet, findsOneWidget);
      final id = a.ring();
      await slide(a);
      expect(a.here, '/incoming/$id');
      expect(sheet, findsNothing);
      a.engine.remoteHangup(id);
      await slide(a);
      expect(a.here, '/keypad');
      expect(sheet, findsNothing);
    });

    _test('it rings before the note could show', (t) async {
      final a = await _App.open(t);
      await a.say('h1', 'waiting');
      await a.say('h1', 'failed');
      final id = a.ring();
      await slide(a);
      a.engine.remoteHangup(id);
      await t.pump(const Duration(seconds: 4));
      await slide(a);
      expect(sheet, findsNothing);
    });

    _test('during another call: when that is over', (t) async {
      final a = await _App.open(t);
      final first = await a.firstCall();
      await a.say('h1', 'waiting');
      await a.say('h1', 'failed');
      await t.pump(const Duration(seconds: 3));
      await slide(a);
      expect(a.here, '/in-call/$first');
      expect(sheet, findsNothing);
      a.engine.remoteHangup(first);
      await slide(a);
      expect(sheet, findsOneWidget);
    });

    _test('two of them: after the one that came', (t) async {
      final a = await _App.open(t);
      await a.say('h1', 'waiting');
      await a.say('h2', 'waiting');
      await a.say('h1', 'failed');
      final id = await a.comes('h2');
      await a.engine.answer(id);
      await slide(a);
      expect(sheet, findsNothing);
      a.engine.remoteHangup(id);
      await slide(a);
      expect(sheet, findsOneWidget);
    });

    _test('the emergency sheet is open: after it', (t) async {
      final a = await _App.open(t);
      unawaited(
        showEmergencySheet(t.element(find.byType(KeypadScreen)), '000'),
      );
      await slide(a);
      await a.say('h1', 'waiting');
      await a.say('h1', 'failed');
      await slide(a);
      expect(find.byType(EmergencySheet), findsOneWidget);
      expect(sheet, findsNothing);
      Navigator.of(t.element(find.byType(EmergencySheet))).pop();
      await slide(a);
      await slide(a);
      expect(a.here, '/keypad');
      expect(sheet, findsOneWidget);
    });

    _test('the largest text on a small phone, light and dark', (t) async {
      final a = await _App.open(t, before: [('h1', 'failed')]);
      t.view.physicalSize = const Size(320, 568) * 2;
      t.platformDispatcher.textScaleFactorTestValue = 3.1;
      addTearDown(t.platformDispatcher.clearAllTestValues);
      await slide(a);
      for (final b in Brightness.values) {
        t.platformDispatcher.platformBrightnessTestValue = b;
        await slide(a);
        expect(t.takeException(), isNull);
        await t.ensureVisible(find.text('Close'));
        await slide(a);
        expect(find.text('Close').hitTestable(), findsOneWidget);
      }
    });
  });

  testWidgets('Android has none of it', (t) async {
    final e = FakeCallEngine(registerAfter: Duration.zero);
    await e.start();
    addTearDown(e.dispose);
    await t.pumpWidget(await appUnderTest(engine: e));
    await t.pump();
    final c = ProviderScope.containerOf(
      t.element(find.byType(Navigator).first),
    );
    expect(c.read(heldAnswersChannelProvider), isNull);
    expect(c.read(heldAnswerProvider), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
