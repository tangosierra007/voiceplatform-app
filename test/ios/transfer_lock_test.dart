// Transfer on a locked phone: it lists the colleagues and takes any number, so
// the unlock screen covers it. The call must never be lost to that, nor its
// caller left on hold.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _phones = TargetPlatformVariant.only(TargetPlatform.iOS);

class _Engine extends FakeCallEngine {
  _Engine({super.outgoing});
  final resumes = <String>[];

  @override
  Future<void> resume(String callId) {
    resumes.add(callId);
    return super.resume(callId);
  }
}

void main() {
  late _Engine e;

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  group('Transfer', () {
    late String id;

    /// Locked, a call answered, and Transfer tapped.
    Future<void> onTransfer(WidgetTester tester, {bool pass = true}) async {
      usePhone(tester);
      e = _Engine(outgoing: OutgoingScript.manual);
      await tester.pumpWidget(
        await appUnderTest(
          engine: e,
          biometricUnlock: true,
          biometrics: FakeBiometrics(pass: pass),
        ),
      );
      await frames(tester);
      id = e.simulateIncoming(remoteNumber: '0491570156');
      await e.answer(id);
      await frames(tester);
      expect(find.text('Unlock'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Transfer'));
      await frames(tester);
      expect(find.byType(TransferScreen), findsOneWidget);
      expect(find.byType(TransferScreen).hitTestable(), findsNothing);
      expect(find.text('Unlock').hitTestable(), findsOneWidget);
      expect(e.activeCalls.single.state, CallState.heldByMe);
    }

    testWidgets('is covered, and Back to call takes the caller off hold', (
      tester,
    ) async {
      await onTransfer(tester, pass: false);
      // Nobody who can unlock it: the call isn't lost.
      await tester.tap(find.text('Unlock'));
      await frames(tester);
      expect(find.byType(TransferScreen).hitTestable(), findsNothing);

      await tester.tap(find.text('Back to call').hitTestable());
      await frames(tester);
      expect(find.byType(InCallScreen).hitTestable(), findsOneWidget);
      expect(find.byType(TransferScreen), findsNothing);
      expect(find.text('Unlock'), findsNothing);
      expect(e.activeCalls.single.id, id);
      expect(e.resumes, [id], reason: 'asked once');
      expect(e.activeCalls.single.state, CallState.connected);
      e.remoteHangup(id);
      await frames(tester);
    }, variant: _phones);

    testWidgets('with a sheet open over it: the caller comes off hold too', (
      tester,
    ) async {
      await onTransfer(tester);
      unawaited(
        showModalBottomSheet<void>(
          context: tester.element(find.byType(TransferScreen)),
          builder: (_) => const Text('A sheet'),
        ),
      );
      await frames(tester);
      await tester.tap(find.text('Back to call').hitTestable());
      await frames(tester);
      expect(find.byType(InCallScreen).hitTestable(), findsOneWidget);
      expect(find.text('A sheet'), findsNothing);
      expect(e.resumes, [id], reason: 'asked once');
      expect(e.activeCalls.single.state, CallState.connected);
      e.remoteHangup(id);
      await frames(tester);
    }, variant: _phones);

    testWidgets('goes back to its own call, not to the other one', (
      tester,
    ) async {
      await onTransfer(tester);
      // Two calls up, and Transfer open for the second.
      final other = e.simulateIncoming(remoteNumber: '0491570157');
      await e.answer(other);
      await frames(tester);
      await tester.tap(find.bySemanticsLabel('Transfer'));
      await frames(tester);
      CallState of(String id) =>
          e.activeCalls.singleWhere((c) => c.id == id).state;
      expect(of(other), CallState.heldByMe);
      await tester.tap(find.text('Back to call').hitTestable());
      await frames(tester);
      final screen = tester.widget<InCallScreen>(find.byType(InCallScreen));
      expect(screen.callId, other);
      expect(of(other), CallState.connected);
      expect(of(id), CallState.heldByMe);
      e
        ..remoteHangup(id)
        ..remoteHangup(other);
      await frames(tester);
    }, variant: _phones);

    testWidgets('is there again after the unlock, with the call and what was '
        'typed', (tester) async {
      await onTransfer(tester);
      await tester.tap(find.text('Unlock'));
      await frames(tester);
      expect(find.byType(TransferScreen).hitTestable(), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Jo');
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await frames(tester);
      expect(find.byType(TransferScreen).hitTestable(), findsNothing);
      await tester.tap(find.text('Unlock').hitTestable());
      await frames(tester);
      expect(find.byType(TransferScreen).hitTestable(), findsOneWidget);
      expect(find.text('Jo'), findsOneWidget);
      expect(e.activeCalls.single.state, CallState.heldByMe);

      // And its own Cancel still leads to the call.
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await frames(tester);
      expect(find.byType(InCallScreen).hitTestable(), findsOneWidget);
      expect(e.activeCalls.single.state, CallState.connected);
      e.remoteHangup(id);
      await frames(tester);
    }, variant: _phones);

    testWidgets('whose caller hangs up leaves the lock, with no way back to '
        'a call', (tester) async {
      await onTransfer(tester);
      e.remoteHangup(id);
      await frames(tester);
      expect(find.byType(TransferScreen), findsNothing);
      expect(find.text('Unlock').hitTestable(), findsOneWidget);
      expect(find.text('Back to call'), findsNothing);
      await tester.tap(find.text('Unlock'));
      await frames(tester);
      expect(find.byType(KeypadScreen).hitTestable(), findsOneWidget);
    }, variant: _phones);
  });
}
