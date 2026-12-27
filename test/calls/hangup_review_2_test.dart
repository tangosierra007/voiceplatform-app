// What Hang up does with more than one call: a merged call ends for everybody,
// or for one of them with End.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpCommandFailure;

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

  final hungUp = <String>[];
  bool refusesHold = false;

  /// Android, a merge: the members stay live and can't be held one by one.

  @override
  Future<void> hold(String callId) async {
    if (refusesHold) throw const InvalidState('refused');
    return super.hold(callId);
  }

  /// Hang up is refused for these.
  final refuses = <String>{};
  final resumed = <String>[];
  bool refusesResume = false;

  /// What comes before a hang up in the engine.
  void Function(String callId)? first;
  Completer<void>? onItsWay;

  @override
  Future<void> resume(String callId) async {
    resumed.add(callId);
    if (refusesResume) throw const InvalidState('refused');
    // Not at once: the far end is asked.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return super.resume(callId);
  }

  @override
  Future<void> hangup(String callId) async {
    hungUp.add(callId);
    if (refuses.contains(callId)) throw const InvalidState('refused');
    first?.call(callId);
    await onItsWay?.future;
    await super.hangup(callId);
  }
}

class _App {
  _App(this.t, this.e);
  final WidgetTester t;
  final _Engine e;
  final failures = StreamController<VpCommandFailure>.broadcast();

  /// A call of the phone's own, which the app hears nothing of.
  bool mobileCall = false;

  /// Just before the call on hold would come back.
  void Function()? asked;

  static Future<_App> open(WidgetTester t) async {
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
    final a = _App(t, e);
    await t.pumpWidget(
      await appUnderTest(
        engine: e,
        failures: a.failures.stream,
        otherPhoneCall: () async {
          a.asked?.call();
          return a.mobileCall;
        },
      ),
    );
    await a.settle();
    return a;
  }

  Future<void> settle() async {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    await t.pump();
  }

  /// Called, and answered here; another call goes on hold for it.
  Future<String> up(String number) async {
    final id = e.simulateIncoming(remoteNumber: number);
    await settle();
    for (final c in e.activeCalls) {
      if (c.state == CallState.connected) await e.hold(c.id);
    }
    await e.answer(id);
    await settle();
    return id;
  }

  /// Two callers in one call, the second on the screen.
  Future<(String, String)> merged([String a = _ann, String b = _bob]) async {
    final first = await up(a);
    final second = await up(b);
    await tap('Merge');
    return (first, second);
  }

  Finder button(Pattern label) => find.bySemanticsLabel(label);

  Future<void> tap(Pattern label) async {
    await t.tap(button(label));
    await settle();
  }

  String hint(String label) => t.getSemantics(button(label)).hint;

  Map<String, CallState> get calls => {
    for (final c in e.activeCalls) c.id: c.state,
  };

  String get here =>
      ProviderScope.containerOf(t.element(find.byType(Navigator).first))
          .read(routerProvider)
          .routerDelegate
          .currentConfiguration
          .uri
          .path;

  /// From the keypad, as Add call leads there.
  Future<String> place(String number) async {
    final page = t.element(find.byType(KeypadScreen));
    late String id;
    await t.runAsync(() async {
      final done = startCallWith(
        page,
        ProviderScope.containerOf(page).read,
        number,
      );
      await t.pump();
      id = (await done)!;
    });
    await settle();
    return id;
  }

  CallBookNotifier get book =>
      ProviderScope.containerOf(t.element(find.byType(Navigator).first))
          .read(callBookProvider.notifier);

  GoRouter get router =>
      ProviderScope.containerOf(t.element(find.byType(Navigator).first))
          .read(routerProvider);

  Future<void> close() async {
    await t.pumpWidget(const SizedBox());
    await e.dispose();
    unawaited(failures.close());
  }
}

void _test(String what, Future<void> Function(_App a) body) =>
    testWidgets(what, (t) async {
      final a = await _App.open(t);
      await body(a);
      await a.close();
    }, variant: _both);

final _end = RegExp('^End call with ');

void main() {
  setUpAll(loadAppFonts);

  _test(
    'a hold refused for a new call leaves no mark: Hang up brings that call '
    'back later',
    (a) async {
      final first = await a.up(_ann);
      a.e.refusesHold = true;
      await a.tap('Add call');
      final page = a.t.element(find.byType(KeypadScreen));
      unawaited(
        startCallWith(page, ProviderScope.containerOf(page).read, _cat),
      );
      await a.settle();
      await a.settle();
      expect(a.calls, {first: CallState.connected});
      a.e.refusesHold = false;
      await a.up(_bob);
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.connected});
    },
  );

  _test('the End of the next caller is another button to a screen reader', (
    a,
  ) async {
    final semantics = a.t.ensureSemantics();
    final (first, second) = await a.merged();
    await a.up(_cat);
    await a.tap('Merge');
    final id = a.t.getSemantics(a.button('End call with 0491 570 006')).id;
    a.e.remoteHangup(first);
    await a.settle();
    expect(
      a.t.getSemantics(a.button('End call with 0491 579 455')).id,
      isNot(id),
      reason: '$second took the focus of $first',
    );
    semantics.dispose();
  });

  _test('a caller beside the merge leaves, and the rows move: a tap there ends '
      'nobody', (a) async {
    final cat = await a.up(_cat);
    final first = await a.up(_ann);
    final second = await a.up(_bob);
    await a.e.merge(first, second);
    a.router.go(Routes.inCall(second));
    await a.settle();
    final merged = a.t.getCenter(a.button('End call with 0491 570 006'));
    final row = a.t.getCenter(find.text('Swap').first);
    a.e.remoteHangup(cat);
    await a.t.runAsync(() => Future<void>.delayed(Duration.zero));
    await a.t.pump();
    await a.t.pump(const Duration(milliseconds: 100));
    await a.t.tapAt(Offset(merged.dx, row.dy));
    await a.settle();
    expect(a.e.hungUp, isEmpty);
  });

  _test('two merged that stay live for a third: Hang up there, and they are '
      'still one', (a) async {
    await a.merged();
    final third = a.e.simulateIncoming(remoteNumber: _cat);
    await a.settle();
    await a.e.answer(third);
    await a.settle();
    await a.tap('Hang up');
    expect(a.e.hungUp, [third]);
    await a.settle();
    expect(a.button(_end), findsNWidgets(2));
    await a.tap('Hang up');
    expect(a.calls, isEmpty);
  });

  _test('the app starts again with a merge up: Hang up ends it for all', (
    a,
  ) async {
    await a.merged();
    await a.t.pumpWidget(const SizedBox());
    await a.t.pumpWidget(
      await appUnderTest(
        engine: a.e,
        failures: a.failures.stream,
        otherPhoneCall: () async => false,
      ),
    );
    await a.settle();
    if (a.button('Hang up').evaluate().isEmpty) {
      a.router.go(Routes.inCall(a.calls.keys.last));
      await a.settle();
    }
    await a.tap('Hang up');
    expect(a.calls, isEmpty);
  });

  _test('after an emergency number has gone, ordinary calls: as before', (
    a,
  ) async {
    final service = await a.up('000');
    a.e.remoteHangup(service);
    await a.settle();
    final (first, second) = await a.merged();
    expect(a.button(_end), findsNWidgets(2));
    await a.tap('Hang up');
    expect(a.e.hungUp.toSet(), {first, second});
  });
}
