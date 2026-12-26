// Faults that the random model of the phone found (test/model), each as short
// as it gets.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart' show EngineUi;
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/calls/microphone_sheet.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart'
    show answerRefused;
import 'package:vp_linphone/vp_linphone.dart' show VpUiRequest, VpUiRequestKind;

import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

class _Engine extends FakeCallEngine {
  _Engine()
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);

  /// iPhone: [call] answers once CallKit has let the call out. The app has heard
  /// of the call by then, and shows it.
  Completer<void>? sent;
  int called = 0;
  bool refuses = false;

  @override
  Future<String> call(String number, {String? callerId}) async {
    called++;
    // liblinphone can't hold a call that rings out.
    if (activeCalls.any((c) => c.state == CallState.dialling)) {
      throw const InvalidState('another call rings out');
    }
    final id = await super.call(number, callerId: callerId);
    await sent?.future;
    return id;
  }

  /// The far end's answer to a resume, when it takes its time.
  Completer<void>? resumes;

  @override
  Future<void> resume(String id) => resumes?.future ?? super.resume(id);

  /// The engine took the first Answer, and the call connects only then. A second
  /// one it refuses, as liblinphone does.
  Completer<void>? connects;
  bool _answering = false;

  @override
  Future<void> answer(String id) async {
    final connects = this.connects;
    if (refuses || _answering) throw const InvalidState('refused');
    if (connects == null) return super.answer(id);
    _answering = true;
    unawaited(connects.future.then((_) => super.answer(id)));
  }
}

/// CallKit refuses the first call as it starts.
class _Refusing extends _Engine {
  Completer<void>? refusal = Completer();

  @override
  Future<String> call(String number, {String? callerId}) async {
    if (refusal case final r?) {
      called++;
      await r.future;
      refusal = null;
      throw const InvalidState('not started');
    }
    return super.call(number, callerId: callerId);
  }
}

/// The phone takes its time to say whether the microphone is on.
class _SlowMic extends FakeMic {
  _SlowMic({super.granted, super.grantOnRequest});
  Completer<void>? answers;
  @override
  Future<bool> isGranted() async {
    await answers?.future;
    return super.isGranted();
  }
}

/// What a tap on a notice asked for before Flutter had started.
class _Ui implements EngineUi {
  _Ui(this.first);
  final VpUiRequest first;
  @override
  Stream<VpUiRequest> get requests => const Stream.empty();
  @override
  Future<VpUiRequest?> take() async => first;
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 600));
  await t.pump();
}

GoRouter _router(WidgetTester t) =>
    ProviderScope.containerOf(t.element(find.byType(Navigator).first))
        .read(routerProvider);
String _here(WidgetTester t) =>
    _router(t).routerDelegate.currentConfiguration.uri.path;

Future<_Engine> _open(
  WidgetTester t, {
  EngineUi? ui,
  FakeMic? mic,
  FakePhone? phone,
  DateTime Function()? clock,
  _Engine? engine,
}) async {
  usePhone(t);
  final e = engine ?? _Engine();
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
  await t.pumpWidget(
    await appUnderTest(engine: e, ui: ui, mic: mic, phone: phone, clock: clock),
  );
  await _settle(t);
  return e;
}

Future<void> _close(WidgetTester t, _Engine e) async {
  await t.pumpWidget(const SizedBox());
  await e.dispose();
}

Future<void> _dial(WidgetTester t, String number) async {
  ProviderScope.containerOf(t.element(find.byType(KeypadScreen)))
      .read(dialledProvider.notifier)
      .set(number);
  await t.pump();
}

Offset _callButton(WidgetTester t) =>
    t.getCenter(find.bySemanticsLabel('Call'));

/// A call that came in and was answered.
Future<String> _answered(WidgetTester t, _Engine e, String number) async {
  final id = e.simulateIncoming(remoteNumber: number);
  await _settle(t);
  await e.answer(id);
  await _settle(t);
  return id;
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('Add call: the first call stays on hold once the second is out', (
    t,
  ) async {
    final e = await _open(t);
    final first = await _answered(t, e, '+61491570006');
    await t.tap(find.bySemanticsLabel('Add call'));
    await _settle(t);
    await _dial(t, '0491570737');
    e.sent = Completer();
    await t.tapAt(_callButton(t));
    await _settle(t);
    expect(_here(t), startsWith('/in-call/'));
    e.sent!.complete();
    await _settle(t);
    expect(
      e.activeCalls.singleWhere((c) => c.id == first).state,
      CallState.heldByMe,
    );
    await _close(t, e);
  }, variant: _both);

  testWidgets('Talk first: Complete transfer is there', (t) async {
    final e = await _open(t);
    await _answered(t, e, '+61491570006');
    await t.tap(find.bySemanticsLabel('Transfer'));
    await _settle(t);
    await t.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
    await t.pump();
    e.sent = Completer();
    await t.tap(find.text('Talk to Mia first'));
    await _settle(t);
    e.sent!.complete();
    await _settle(t);
    e.remoteAnswer(e.activeCalls.last.id);
    await _settle(t);
    expect(find.bySemanticsLabel('Complete transfer'), findsOneWidget);
    await _close(t, e);
  }, variant: _both);

  testWidgets('a double tap on Call makes one call, and says nothing', (
    t,
  ) async {
    final e = await _open(t);
    await _dial(t, '0491570737');
    e.sent = Completer();
    final at = _callButton(t);
    await t.tapAt(at);
    await t.tapAt(at);
    await _settle(t);
    expect(e.called, 1);
    expect(find.textContaining("didn't start"), findsNothing);
    e.sent!.complete();
    await _settle(t);
    e.remoteEnd(e.activeCalls.single.id, EndReason.busy);
    await _settle(t);
    // And the next call can be made.
    await _dial(t, '0491570737');
    await t.tapAt(_callButton(t));
    await _settle(t);
    expect(e.called, 2);
    await _close(t, e);
  }, variant: _both);

  testWidgets(
    'refused between the two taps of a double tap: one call goes out, '
    'and nothing says that it failed',
    (t) async {
      final e = _Refusing();
      await _open(t, engine: e);
      await _dial(t, '0491570737');
      final at = _callButton(t);
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 40));
      expect(e.activeCalls, isEmpty);
      e.refusal!.complete();
      await t.pump(const Duration(milliseconds: 40));
      await t.tapAt(at);
      await _settle(t);
      expect(e.called, 2);
      expect(_here(t), Routes.inCall(e.activeCalls.single.id));
      expect(find.textContaining("didn't start"), findsNothing);
      await _close(t, e);
    },
    variant: _both,
  );

  testWidgets('a call comes as one is being made: it can be answered', (
    t,
  ) async {
    final e = await _open(t);
    await _dial(t, '0491570737');
    final second = e.simulateIncoming(remoteNumber: '+61491570006');
    await t.tapAt(_callButton(t));
    await _settle(t);
    expect(e.activeCalls, hasLength(2));
    expect(_here(t), Routes.incoming(second));
    await _close(t, e);
  }, variant: _both);

  testWidgets('a third caller refused: back to the one being talked to, not to '
      'the one on hold', (t) async {
    final e = await _open(t);
    final held = await _answered(t, e, '+61491570006');
    await e.hold(held);
    final talking = await _answered(t, e, '+61491570156');
    e.simulateIncoming(remoteNumber: '+61491570737');
    await _settle(t);
    await _settle(t);
    await t.tap(find.bySemanticsLabel('Decline'));
    await _settle(t);
    expect(_here(t), Routes.inCall(talking));
    await _close(t, e);
  }, variant: _both);

  testWidgets('merged calls: the other is not said to be on hold, and a tap on '
      'it holds nobody', (t) async {
    final e = await _open(t);
    final first = await _answered(t, e, '+61491570006');
    await e.hold(first);
    final second = await _answered(t, e, '+61491570156');
    await t.tap(find.bySemanticsLabel('Merge'));
    await _settle(t);
    expect(find.textContaining('on hold'), findsNothing);
    await t.tap(find.textContaining('· on this call'));
    await _settle(t);
    expect(_here(t), Routes.inCall(first));
    expect(e.activeCalls.map((c) => (c.id, c.state)), [
      (first, CallState.connected),
      (second, CallState.connected),
    ]);
    await _close(t, e);
  }, variant: _both);

  testWidgets('a call that ended on a tab: the next one goes back to where it '
      'found the user', (t) async {
    final e = await _open(t);
    _router(t).go(Routes.recents);
    await _settle(t);
    await _answered(t, e, '+61491570006');
    await t.tap(find.bySemanticsLabel('Add call'));
    await _settle(t);
    e.remoteHangup(e.activeCalls.single.id);
    await _settle(t);
    _router(t).go(Routes.contacts);
    await _settle(t);
    final next = await _answered(t, e, '+61491570156');
    e.remoteHangup(next);
    await _settle(t);
    expect(_here(t), Routes.contacts);
    await _close(t, e);
  }, variant: _both);

  testWidgets('Answer that is refused is said', (t) async {
    final e = await _open(t);
    e
      ..refuses = true
      ..simulateIncoming(remoteNumber: '+61491570006');
    await _settle(t);
    await t.tap(find.bySemanticsLabel('Answer'));
    await _settle(t);
    expect(find.text(answerRefused), findsOneWidget);
    await _close(t, e);
  }, variant: _both);

  testWidgets('a double tap on Answer says nothing', (t) async {
    final e = await _open(t);
    e.simulateIncoming(remoteNumber: '+61491570006');
    await _settle(t);
    final at = t.getCenter(find.bySemanticsLabel('Answer'));
    await t.tapAt(at);
    await t.tapAt(at);
    await _settle(t);
    expect(find.textContaining("Couldn't"), findsNothing);
    expect(e.activeCalls.single.state, CallState.connected);
    await _close(t, e);
  }, variant: _both);

  for (final button in ['Answer', 'Decline', 'To voicemail', 'Hang up']) {
    testWidgets('$button as the call ends is no error', (t) async {
      final e = await _open(t);
      final id = e.simulateIncoming(remoteNumber: '+61491570006');
      await _settle(t);
      if (button == 'Hang up') {
        await e.answer(id);
        await _settle(t);
      }
      e.remoteHangup(id);
      await t.tapAt(t.getCenter(find.bySemanticsLabel(button)));
      await _settle(t);
      expect(_here(t), Routes.keypad);
      await _close(t, e);
    }, variant: _both);
  }

  testWidgets('Talk first, and back with the caller meanwhile: the caller is '
      'not said to be on hold', (t) async {
    final e = await _open(t);
    final caller = await _answered(t, e, '+61491570006');
    await t.tap(find.bySemanticsLabel('Transfer'));
    await _settle(t);
    await t.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
    await t.pump();
    await t.tap(find.text('Talk to Mia first'));
    await _settle(t);
    expect(find.textContaining('· on hold, to transfer'), findsOneWidget);
    await e.resume(caller);
    await _settle(t);
    expect(find.textContaining('· on hold'), findsNothing);
    expect(find.textContaining('· connected'), findsOneWidget);
    await _close(t, e);
  }, variant: _both);

  testWidgets('Talk first, and the caller hangs up as it goes out: nobody to '
      'transfer', (t) async {
    final e = await _open(t);
    final caller = await _answered(t, e, '+61491570006');
    await t.tap(find.bySemanticsLabel('Transfer'));
    await _settle(t);
    await t.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
    await t.pump();
    e.sent = Completer();
    await t.tap(find.text('Talk to Mia first'));
    await _settle(t);
    e.remoteHangup(caller);
    await _settle(t);
    e.sent!.complete();
    await _settle(t);
    e.remoteAnswer(e.activeCalls.single.id);
    await _settle(t);
    expect(find.bySemanticsLabel('Complete transfer'), findsNothing);
    expect(find.bySemanticsLabel('Transfer'), findsOneWidget);
    await _close(t, e);
  }, variant: _both);

  testWidgets('the far end holds and comes back: the user stays on the keypad '
      'of Add call', (t) async {
    final e = await _open(t);
    final id = await _answered(t, e, '+61491570006');
    await t.tap(find.bySemanticsLabel('Add call'));
    await _settle(t);
    e.remoteHold(id);
    await _settle(t);
    e.remoteResume(id);
    await _settle(t);
    expect(_here(t), Routes.keypad);
    await _close(t, e);
  }, variant: _both);

  testWidgets('opened from the notice of a call that is over: the tabs', (
    t,
  ) async {
    final e = await _open(
      t,
      ui: _Ui(const VpUiRequest(VpUiRequestKind.showIncoming, 'over')),
    );
    expect(_here(t), Routes.keypad);
    await _close(t, e);
  }, variant: _both);

  testWidgets('Back to call, tapped as the call ends, opens no empty screen', (
    t,
  ) async {
    final e = await _open(t);
    final id = await _answered(t, e, '+61491570006');
    await t.tap(find.bySemanticsLabel('Add call'));
    await _settle(t);
    final at = t.getCenter(find.text('Back to call'));
    e.remoteHangup(id);
    await t.tapAt(at);
    await _settle(t);
    expect(_here(t), Routes.keypad);
    await _close(t, e);
  }, variant: _both);

  testWidgets('Swap, tapped as the caller on hold hangs up, leaves the other '
      'call as it is', (t) async {
    final e = await _open(t);
    final held = await _answered(t, e, '+61491570006');
    await e.hold(held);
    final talking = await _answered(t, e, '+61491570156');
    final at = t.getCenter(find.text('Swap'));
    e.remoteHangup(held);
    await t.tapAt(at);
    await _settle(t);
    expect(_here(t), Routes.inCall(talking));
    expect(e.activeCalls.single.state, CallState.connected);
    await _close(t, e);
  }, variant: _both);

  testWidgets(
    "the microphone's sheet goes when another call takes the screen",
    (t) async {
      final e = await _open(
        t,
        mic: FakeMic(granted: false, grantOnRequest: false),
      );
      final first = e.simulateIncoming(remoteNumber: '+61491570006');
      await _settle(t);
      await t.tap(find.bySemanticsLabel('Answer'));
      await _settle(t);
      expect(find.byType(MicrophoneSheet), findsOneWidget);
      final second = e.simulateIncoming(remoteNumber: '+61491570156');
      await _settle(t);
      expect(_here(t), Routes.incoming(second));
      expect(find.byType(MicrophoneSheet), findsNothing);
      e.remoteHangup(first);
      await _settle(t);
      await t.tap(find.bySemanticsLabel('Decline'));
      await _settle(t);
      expect(e.activeCalls, isEmpty);
      expect(_here(t), Routes.keypad);
      await _close(t, e);
    },
    variant: _both,
  );

  testWidgets('Cancel in Transfer as the caller hangs up is no error', (
    t,
  ) async {
    final e = await _open(t);
    final id = await _answered(t, e, '+61491570006');
    await t.tap(find.bySemanticsLabel('Transfer'));
    await _settle(t);
    e.resumes = Completer();
    await t.tap(find.text('Cancel'));
    await t.pump();
    e.remoteHangup(id);
    e.resumes!.completeError(NoSuchCall(id));
    await _settle(t);
    expect(_here(t), Routes.keypad);
    await _close(t, e);
  }, variant: _both);

  testWidgets('Call, and the engine never answers: the next call can be made', (
    t,
  ) async {
    final e = await _open(t);
    await _dial(t, '0491570737');
    e.sent = Completer();
    await t.tapAt(_callButton(t));
    await _settle(t);
    e.remoteEnd(e.activeCalls.single.id, EndReason.failed);
    await _settle(t);
    await t.pump(const Duration(seconds: 5));
    await _dial(t, '0491570156');
    e.sent = null;
    await t.tapAt(_callButton(t));
    await _settle(t);
    expect(e.called, 2);
    expect(e.activeCalls.single.remoteNumber, '0491570156');
    await _close(t, e);
  }, variant: _both);

  // Set, never typed.
  testWidgets('an emergency number while another call goes out: its sheet, at '
      'once', (t) async {
    final e = await _open(t);
    await _dial(t, '0491570737');
    e.sent = Completer();
    await t.tapAt(_callButton(t));
    await _settle(t);
    _router(t).go(Routes.keypad);
    await _settle(t);
    await _dial(t, '000');
    await t.tapAt(_callButton(t));
    await _settle(t);
    expect(find.byType(EmergencySheet), findsOneWidget);
    expect(e.called, 1);
    e.sent!.complete();
    await _settle(t);
    expect(find.byType(EmergencySheet), findsOneWidget);
    await _close(t, e);
  }, variant: _both);

  for (final granted in [true, false]) {
    testWidgets(
      'an emergency number before another call is out: its sheet, at '
      'once, and nothing takes its place (microphone ${granted ? 'on' : 'off'})',
      (t) async {
        final phone = FakePhone();
        final mic = _SlowMic(granted: granted, grantOnRequest: granted);
        final e = await _open(t, mic: mic, phone: phone);
        await _dial(t, '0491570737');
        mic.answers = Completer();
        await t.tapAt(_callButton(t));
        await t.pump();
        await _dial(t, '000');
        await t.tapAt(_callButton(t));
        await _settle(t);
        expect(find.byType(EmergencySheet), findsOneWidget);
        mic.answers!.complete();
        await _settle(t);
        await _settle(t);
        expect(find.byType(EmergencySheet), findsOneWidget);
        expect(find.byType(MicrophoneSheet), findsNothing);
        expect(e.called, 0, reason: 'the other call stays in');
        await t.tap(find.text('Call 000 now'));
        await _settle(t);
        expect(phone.dialled, ['000']);
        // And calls can be made again.
        await _dial(t, '0491570737');
        mic.granted = true;
        await t.tapAt(_callButton(t));
        await _settle(t);
        expect(e.called, 1);
        await _close(t, e);
      },
      variant: _both,
    );
  }

  testWidgets('a double tap on Answer that connects slowly says nothing', (
    t,
  ) async {
    final e = await _open(t);
    e
      ..connects = Completer()
      ..simulateIncoming(remoteNumber: '+61491570006');
    await _settle(t);
    final at = t.getCenter(find.bySemanticsLabel('Answer'));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 700));
    expect(find.text(answerRefused), findsNothing);
    e.connects!.complete();
    await _settle(t);
    expect(e.activeCalls.single.state, CallState.connected);
    await _close(t, e);
  }, variant: _both);

  testWidgets('Answer that the engine took and that led to nothing: refused '
      'later, it is said', (t) async {
    var now = DateTime.utc(2026, 12, 24);
    final e = await _open(t, clock: () => now);
    e
      ..connects = Completer()
      ..simulateIncoming(remoteNumber: '+61491570006');
    await _settle(t);
    await t.tap(find.bySemanticsLabel('Answer'));
    await _settle(t);
    now = now.add(const Duration(seconds: 6));
    await t.tap(find.bySemanticsLabel('Answer'));
    await _settle(t);
    expect(find.text(answerRefused), findsOneWidget);
    await _close(t, e);
  }, variant: _both);

  testWidgets('on the screen of the call on hold: the live one is not said to '
      'be on this call', (t) async {
    final e = await _open(t);
    final first = await _answered(t, e, '+61491570006');
    await e.hold(first);
    final live = await _answered(t, e, '+61491570156');
    _router(t).go(Routes.inCall(first));
    await _settle(t);
    expect(find.textContaining('· on this call'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp(r'· connected\. Show this call$')),
      findsOneWidget,
    );
    await t.tap(find.text('Show'));
    await _settle(t);
    expect(_here(t), Routes.inCall(live));
    expect(e.activeCalls.map((c) => c.state), [
      CallState.heldByMe,
      CallState.connected,
    ]);
    await _close(t, e);
  }, variant: _both);
}
