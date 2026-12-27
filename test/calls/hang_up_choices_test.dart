// What Hang up does with more than one call: a merged call ends for everybody,
// or for one of them with End.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpCommand, VpCommandFailure;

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

  /// Hang up is refused for these.
  final refuses = <String>{};
  final resumed = <String>[];
  bool refusesResume = false;
  bool mergesLater = false;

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
  Future<void> merge(String a, String b) async {
    if (!mergesLater) await super.merge(a, b);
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

  group('merged', () {
    _test('Hang up ends the call for both, with one tap', (a) async {
      final (first, second) = await a.merged();
      expect(a.hint('Hang up'), 'Ends the call with both of them');
      await a.tap('Hang up');
      expect(a.calls, isEmpty);
      expect(a.e.hungUp.toSet(), {first, second});
      expect(isCallRoute(a.here), isFalse);
    });

    _test('from the screen of either of them', (a) async {
      final (first, _) = await a.merged();
      a.router.go(Routes.inCall(first));
      await a.settle();
      await a.tap('Hang up');
      expect(a.calls, isEmpty);
      expect(isCallRoute(a.here), isFalse);
    });

    _test('a double tap on Hang up is one', (a) async {
      await a.merged();
      final at = a.t.getCenter(a.button('Hang up'));
      await a.t.tapAt(at);
      await a.t.tapAt(at);
      await a.settle();
      expect(a.calls, isEmpty);
      expect(a.e.hungUp.toSet(), hasLength(2));
      expect(find.textContaining("Couldn't hang up"), findsNothing);
    });

    _test('End beside the other one ends only that one, and the call goes on '
        'as any other', (a) async {
      final (_, second) = await a.merged();
      expect(a.button(_end), findsNWidgets(2));
      await a.tap('End call with 0491 570 006');
      expect(a.calls, {second: CallState.connected});
      expect(a.here, Routes.inCall(second));
      expect(a.button(_end), findsNothing);
      expect(a.button('Add call'), findsOneWidget);
      await a.tap('Hang up');
      expect(a.calls, isEmpty);
    });

    _test('End beside the one on the screen: the other takes its place', (
      a,
    ) async {
      final (first, _) = await a.merged();
      await a.tap('End call with 0491 579 455');
      expect(a.calls, {first: CallState.connected});
      expect(a.here, Routes.inCall(first));
      expect(a.button(_end), findsNothing);
    });

    _test('one has gone already: Hang up is for the one left', (a) async {
      final (first, second) = await a.merged();
      a.e.remoteHangup(first);
      await a.settle();
      expect(a.button(_end), findsNothing);
      await a.tap('Hang up');
      expect(a.e.hungUp, [second]);
      expect(a.calls, isEmpty);
    });

    _test('one that the engine still has as merged, alone: a call like any '
        'other', (a) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      a.e.merged.add(second);
      a.e.simulateState(second, CallState.connected);
      await a.settle();
      expect(a.button(_end), findsNothing);
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.connected});
    });

    _test('one goes as Hang up is tapped: nothing is said to have failed', (
      a,
    ) async {
      final (first, _) = await a.merged();
      final at = a.t.getCenter(a.button('Hang up'));
      a.e.remoteHangup(first);
      await a.t.tapAt(at);
      await a.settle();
      expect(a.calls, isEmpty);
      expect(find.textContaining("Couldn't"), findsNothing);
    });

    _test("one can't be hung up: the other has ended, and it still has its "
        'screen and Hang up', (a) async {
      final (first, second) = await a.merged();
      a.e.refuses.add(first);
      await a.tap('Hang up');
      expect(a.e.hungUp.toSet(), {first, second});
      expect(a.calls.keys, [first]);
      expect(a.here, Routes.inCall(first));
      expect(find.textContaining("Couldn't hang up"), findsOneWidget);
      // Its buttons count no touch at first.
      await a.settle();
      a.e.refuses.clear();
      await a.tap('Hang up');
      expect(a.calls, isEmpty);
    });

    _test('one of them held by its far end: both end', (a) async {
      final (first, _) = await a.merged();
      a.e.remoteHold(first);
      await a.settle();
      await a.tap('Hang up');
      expect(a.calls, isEmpty);
    });

    _test('both on hold together: both end', (a) async {
      final (first, second) = await a.merged();
      await a.e.hold(first);
      await a.e.hold(second);
      await a.settle();
      await a.tap('Hang up');
      expect(a.calls, isEmpty);
    });

    _test('a third joins: three Ends, and Hang up ends all', (a) async {
      final (first, second) = await a.merged();
      final third = await a.up(_cat);
      await a.tap('Merge');
      expect(a.button(_end), findsNWidgets(3));
      expect(a.hint('Hang up'), 'Ends the call with all 3 of them');
      await a.tap('End call with 0491 570 006');
      expect(a.calls.keys, [second, third]);
      expect(a.calls.keys, isNot(contains(first)));
      await a.tap('Hang up');
      expect(a.calls, isEmpty);
    });

    _test('a double tap on End ends one of three', (a) async {
      await a.merged();
      await a.up(_cat);
      await a.tap('Merge');
      final at = a.t.getCenter(a.button('End call with 0491 570 006'));
      await a.t.tapAt(at);
      await a.t.runAsync(() => Future<void>.delayed(Duration.zero));
      await a.t.pump(const Duration(milliseconds: 100));
      await a.t.tapAt(at);
      await a.settle();
      expect(a.e.hungUp, hasLength(1));
      expect(a.calls, hasLength(2));
      // And the next one can be ended.
      await a.tap('End call with 0491 579 455');
      expect(a.calls, hasLength(1));
    });

    _test('with a third call that was never merged, Hang up leaves the two', (
      a,
    ) async {
      final (first, second) = await a.merged();
      final third = await a.up(_cat);
      expect(a.button(_end), findsNothing);
      await a.tap('Hang up');
      expect(a.e.hungUp, [third]);
      expect(a.calls.keys, [first, second]);
    });

    _test('a merge that comes to nothing: Hang up ends the one shown', (
      a,
    ) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      // Accepted, and refused later. Until the engine has them merged, they are
      // two calls.
      a.e.mergesLater = true;
      await a.tap('Merge');
      expect(a.button(_end), findsNothing);
      a.failures.add(VpCommandFailure(first, VpCommand.merge));
      await a.settle();
      await a.tap('Hang up');
      expect(a.e.hungUp, [second]);
      expect(a.calls.keys, [first]);
    });

    _test("merged on the phone's own screen: the same", (a) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      await a.e.merge(first, second);
      await a.settle();
      expect(a.button(_end), findsNWidgets(2));
      await a.tap('Hang up');
      expect(a.calls, isEmpty);
    });

    _test('two calls that are not merged: Hang up ends the one shown', (
      a,
    ) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      expect(a.button(_end), findsNothing);
      await a.tap('Hang up');
      expect(a.e.hungUp, [second]);
      expect(a.calls.keys, [first]);
    });
  });

  group('a call on hold:', () {
    _test('Hang up on the active one brings it back, on its screen', (a) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.connected});
      expect(a.here, Routes.inCall(first));
      expect(a.e.resumed, [first]);
    });

    _test('a double tap on Hang up brings it back once, and leaves it', (
      a,
    ) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      final at = a.t.getCenter(a.button('Hang up'));
      await a.t.tapAt(at);
      await a.t.tapAt(at);
      await a.settle();
      expect(a.calls, {first: CallState.connected});
      expect(a.e.resumed, [first]);
      expect(find.textContaining("Couldn't"), findsNothing);
    });

    _test('Hang up again before the first has got through: once as well', (
      a,
    ) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      a.e.onItsWay = Completer();
      await a.tap('Hang up');
      await a.tap('Hang up');
      a.e.onItsWay!.complete();
      await a.settle();
      expect(a.calls, {first: CallState.connected});
      expect(a.e.resumed, [first]);
      expect(find.textContaining("Couldn't"), findsNothing);
    });

    _test('put on hold for a call made with Add call, hung up before anybody '
        'answered', (a) async {
      final first = await a.up(_ann);
      await a.tap('Add call');
      final second = await a.place(_bob);
      expect(a.calls, {first: CallState.heldByMe, second: CallState.dialling});
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.connected});
    });

    _test('the other side hangs up: it stays on hold', (a) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      a.e.remoteHangup(second);
      await a.settle();
      expect(a.calls, {first: CallState.heldByMe});
      expect(a.here, Routes.inCall(first));
    });

    _test('the other side hangs up in the same moment as the person', (
      a,
    ) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      final at = a.t.getCenter(a.button('Hang up'));
      a.e.remoteHangup(second);
      await a.t.tapAt(at);
      await a.settle();
      expect(a.calls, {first: CallState.heldByMe});
    });

    _test('the other side was first, and the engine says so', (a) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      a.e.first = a.e.remoteHangup;
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe});
      expect(a.e.resumed, isEmpty);
    });

    _test('ended elsewhere, on a headset or Apple\'s screen: left as it is', (
      a,
    ) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      await a.e.hangup(second);
      await a.settle();
      expect(a.calls, {first: CallState.heldByMe});
    });

    _test('put on hold with Hold: it stays there', (a) async {
      final first = await a.up(_ann);
      await a.tap('Hold');
      await a.up(_bob);
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe});
      // Taken back, it is one like any other.
      await a.tap('Hold');
      await a.up(_bob);
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.connected});
    });

    _test('held by something else before the second call: it stays', (a) async {
      final first = await a.up(_ann);
      await a.e.hold(first);
      await a.settle();
      await a.up(_bob);
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe});
    });

    _test('Hang up on the one on hold leaves the live one alone', (a) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      a.router.go(Routes.inCall(first));
      await a.settle();
      await a.tap('Hang up');
      expect(a.calls, {second: CallState.connected});
      expect(a.e.resumed, isEmpty);
    });

    _test('a third rings: it stays, and the third shows', (a) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      final third = a.e.simulateIncoming(remoteNumber: _cat);
      await a.settle();
      a.router.go(Routes.inCall(second));
      await a.settle();
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe, third: CallState.incoming});
      expect(a.here, Routes.incoming(third));
    });

    _test('a third begins to ring as the call ends: it stays', (a) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      a.asked = () => a.e.simulateIncoming(remoteNumber: _cat);
      await a.tap('Hang up');
      expect(a.calls[first], CallState.heldByMe);
      expect(a.e.resumed, isEmpty);
    });

    _test('two on hold, each by itself: neither, as nobody can tell which', (
      a,
    ) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      await a.up(_cat);
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe, second: CallState.heldByMe});
      expect(a.e.resumed, isEmpty);
      // And from the one that shows, once it is the last.
      await a.tap('Hold');
      await a.tap('Hang up');
      expect(a.calls.values, [CallState.connected]);
    });

    _test('two that are merged, on hold for a third: the merge comes back', (
      a,
    ) async {
      final (first, second) = await a.merged();
      final third = a.e.simulateIncoming(remoteNumber: _cat);
      await a.settle();
      await a.e.hold(first);
      await a.e.hold(second);
      await a.e.answer(third);
      await a.settle();
      await a.tap('Hang up');
      expect(a.e.hungUp, [third]);
      expect(a.calls, {
        first: CallState.connected,
        second: CallState.connected,
      });
      // One resume: the engines take them off hold together.
      expect(a.e.resumed, hasLength(1));
    });

    _test(
      'a third is answered during a merge: Hang up there takes us back in',
      (a) async {
        final (first, second) = await a.merged();
        final third = a.e.simulateIncoming(remoteNumber: _cat);
        await a.settle();
        await a.e.answer(third);
        await a.settle();
        expect(a.here, Routes.inCall(third));
        expect(a.calls, {
          first: CallState.heldByMe,
          second: CallState.heldByMe,
          third: CallState.connected,
        });
        // Nobody is said to be on this call who doesn't hear it.
        expect(find.textContaining('on hold'), findsNWidgets(2));
        expect(find.textContaining('on this call'), findsNothing);
        await a.tap('Hang up');
        expect(a.calls, {
          first: CallState.connected,
          second: CallState.connected,
        });
        expect(a.e.resumed, hasLength(1));
        expect(a.button(_end), findsNWidgets(2));
      },
    );

    _test('a third is answered during a merge and hangs up: it stays on hold, '
        'and Hold takes us back in', (a) async {
      final (first, second) = await a.merged();
      final third = a.e.simulateIncoming(remoteNumber: _cat);
      await a.settle();
      await a.e.answer(third);
      await a.settle();
      a.e.remoteHangup(third);
      await a.settle();
      expect(a.calls, {first: CallState.heldByMe, second: CallState.heldByMe});
      expect(a.e.resumed, isEmpty);
      await a.tap('Hold');
      expect(a.calls, {
        first: CallState.connected,
        second: CallState.connected,
      });
    });

    _test('a merged call held for a mobile call: it stays there after another '
        'call', (a) async {
      final (first, second) = await a.merged();
      await a.e.hold(first);
      await a.e.hold(second);
      await a.settle();
      final third = a.e.simulateIncoming(remoteNumber: _cat);
      await a.settle();
      await a.e.answer(third);
      await a.settle();
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe, second: CallState.heldByMe});
    });

    _test('Hang up on a merged call brings a third back', (a) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      final third = await a.up(_cat);
      await a.e.merge(second, third);
      a.router.go(Routes.inCall(third));
      await a.settle();
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.connected});
    });

    _test('End on one of a merged call changes nothing on hold', (a) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      final third = await a.up(_cat);
      await a.e.merge(second, third);
      await a.settle();
      await a.tap('End call with 0491 579 455');
      expect(a.calls, {first: CallState.heldByMe, third: CallState.connected});
    });

    _test('during a transfer: the caller stays on hold', (a) async {
      final first = await a.up(_ann);
      await a.tap('Transfer');
      await a.tap(RegExp('^Mia Rossi'));
      await a.t.tap(find.text('Talk to Mia first'));
      await a.settle();
      final consult = a.calls.keys.last;
      a.e.remoteAnswer(consult);
      await a.settle();
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe});
      expect(a.e.resumed, isEmpty);
    });

    _test('two calls that are being joined: the caller stays on hold', (
      a,
    ) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      a.book.startTransfer(first, second);
      await a.settle();
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe});
    });

    _test('with a mobile call: it stays', (a) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      a.mobileCall = true;
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe});
    });

    _test('with the emergency sheet open by then: it stays', (a) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      a.asked = () => unawaited(
        showEmergencySheet(a.t.element(find.byType(Navigator).last), '000'),
      );
      await a.tap('Hang up');
      await a.settle();
      expect(a.calls, {first: CallState.heldByMe});
      expect(find.byType(EmergencySheet), findsOneWidget);
    });

    _test('the person has gone to another page by then: it stays', (a) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      a.asked = () => a.router.go(Routes.contacts);
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe});
    });

    _test('the call that was hung up is slow to go: nothing comes back late', (
      a,
    ) async {
      final first = await a.up(_ann);
      final second = await a.up(_bob);
      a.e.refuses.add(second);
      await a.tap('Hang up');
      expect(find.textContaining("Couldn't hang up"), findsOneWidget);
      await a.t.pump(const Duration(seconds: 10));
      a.e.remoteEnd(second, EndReason.local);
      await a.settle();
      expect(a.calls, {first: CallState.heldByMe});
    });

    _test('it ends in the same moment: nothing is said', (a) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      a.asked = () => a.e.remoteHangup(first);
      await a.tap('Hang up');
      expect(a.calls, isEmpty);
      expect(find.textContaining("Couldn't"), findsNothing);
    });

    _test("it can't be taken back: that is said, and Hold is there", (a) async {
      final first = await a.up(_ann);
      await a.up(_bob);
      a.e.refusesResume = true;
      await a.tap('Hang up');
      expect(a.calls, {first: CallState.heldByMe});
      expect(find.textContaining("Couldn't take the call off hold"), findsOne);
    });
  });

  // Held for the owner: nothing changes for these. The number is set, never typed.
  group('an emergency number among them:', () {
    for (final (what, x, y) in [
      ('on the screen', _ann, '000'),
      ('the other one', '000', _ann),
    ]) {
      _test('merged, $what: as before, Hang up ends the one shown', (a) async {
        final (first, second) = await a.merged(x, y);
        expect(a.button(_end), findsNothing);
        await a.tap('Hang up');
        expect(a.e.hungUp, [second]);
        expect(a.calls, {first: CallState.connected});
      });
    }
    for (final (what, x, y) in [
      ('hung up', _ann, '000'),
      ('on hold', '000', _ann),
    ]) {
      _test('$what: as before, the one on hold stays there', (a) async {
        final first = await a.up(x);
        await a.up(y);
        await a.tap('Hang up');
        expect(a.calls, {first: CallState.heldByMe});
        expect(a.e.resumed, isEmpty);
      });
    }
  });
}
