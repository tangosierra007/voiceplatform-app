// A hold, resume, transfer or merge that the engine accepted and that fails
// afterwards (iPhone). Android's engine and the fake never send one.
import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/calls/call_widgets.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';
import 'package:vp_linphone/vp_linphone.dart'
    show VpCommand, VpCommandFailure, VpLinphoneEngine, VpMergeRefusal;

import '../support/app_harness.dart';
import '../support/phone.dart';

/// Takes a transfer as the iPhone's engine does: accepted, and then waiting.
class _Engine extends FakeCallEngine {
  _Engine()
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);
  bool transfersWait = false;
  bool refusesMerge = false;
  int transfers = 0;

  @override
  Future<void> merge(String callIdA, String callIdB) {
    if (refusesMerge) throw const InvalidState('refused');
    return super.merge(callIdA, callIdB);
  }

  @override
  Future<void> transferAttended(String callId, String consultCallId) async {
    transfers++;
    if (!transfersWait) return super.transferAttended(callId, consultCallId);
    simulateState(callId, CallState.transferring);
  }

  @override
  Future<void> transferBlind(String callId, String target) async {
    transfers++;
    if (!transfersWait) return super.transferBlind(callId, target);
  }
}

class _App {
  _App(this.t, this.e, this.failures);
  final WidgetTester t;
  final _Engine e;
  final StreamController<VpCommandFailure> failures;

  /// Each notice as it came up, on a call screen.
  final said = <String>[];

  Future<void> settle() async {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  /// The failure goes out first and the state after it, as from Swift.
  Future<void> fail(
    String id,
    VpCommand command, [
    void Function()? then,
    String? reason,
  ]) async {
    await t.runAsync(
      () async => failures.add(VpCommandFailure(id, command, reason: reason)),
    );
    if (then != null) await t.runAsync(() async => then());
    await settle();
    // A snack bar slides in.
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(Finder f) async {
    await t.tap(f);
    await settle();
  }

  ProviderContainer get container =>
      ProviderScope.containerOf(t.element(find.byType(Navigator).first));
  GoRouter get router => container.read(routerProvider);

  CallState? state(String id) =>
      e.activeCalls.where((c) => c.id == id).firstOrNull?.state;

  Future<void> end() async {
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await e.dispose();
    unawaited(failures.close());
  }
}

/// The app with one call up, on its screen.
Future<(_App, String)> _onACall(WidgetTester tester) async {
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
  final failures = StreamController<VpCommandFailure>.broadcast();
  final app = _App(tester, e, failures);
  await tester.pumpWidget(
    await appUnderTest(engine: e, failures: failures.stream),
  );
  await app.settle();
  app.container.listen(callNoticeProvider, (_, text) {
    if (text != null) app.said.add(text);
  });
  late String id;
  await tester.runAsync(
    () async => id = e.simulateIncoming(remoteNumber: '+61491570737'),
  );
  await app.settle();
  await app.tap(find.bySemanticsLabel('Answer'));
  return (app, id);
}

/// On the call to a colleague, with the first caller on hold for them.
Future<(_App, String, String)> _consulting(WidgetTester tester) async {
  final (app, held) = await _onACall(tester);
  await app.tap(find.bySemanticsLabel('Transfer'));
  await tester.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
  await tester.pump();
  await app.tap(find.text('Talk to Mia first'));
  final consult = app.e.activeCalls.firstWhere((c) => c.id != held).id;
  await tester.runAsync(() async => app.e.remoteAnswer(consult));
  await app.settle();
  app.e.transfersWait = true;
  return (app, held, consult);
}

void _expectLive(WidgetTester t, String text) => expect(
  t.getSemantics(find.text(text)).flagsCollection.isLiveRegion,
  isTrue,
  reason: 'VoiceOver says "$text"',
);

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a hold, then a resume, refused later: said once each, and '
      'gone after a few seconds', (tester) async {
    final h = tester.ensureSemantics();
    final (app, id) = await _onACall(tester);
    await app.tap(find.bySemanticsLabel('Hold'));
    expect(app.said, isEmpty);
    await app.fail(
      id,
      VpCommand.hold,
      () => app.e.simulateState(id, CallState.connected),
    );
    expect(app.said, [holdRefused]);
    _expectLive(tester, holdRefused);
    expect(find.byType(SnackBar), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text(holdRefused), findsNothing);

    await app.tap(find.bySemanticsLabel('Hold'));
    await app.fail(id, VpCommand.resume);
    expect(app.said, [holdRefused, resumeRefused]);
    _expectLive(tester, resumeRefused);
    h.dispose();
    await app.end();
  });

  testWidgets('on the transfer screen: a hold refused later', (tester) async {
    final h = tester.ensureSemantics();
    final (app, id) = await _onACall(tester);
    await app.tap(find.bySemanticsLabel('Transfer'));
    await app.fail(
      id,
      VpCommand.hold,
      () => app.e.simulateState(id, CallState.connected),
    );
    expect(find.byType(TransferScreen), findsOneWidget);
    expect(app.said, [holdRefused]);
    _expectLive(tester, holdRefused);
    h.dispose();
    await app.end();
  });

  testWidgets('Send now fails later: said on the transfer screen, and it can '
      'be sent again', (tester) async {
    final (app, id) = await _onACall(tester);
    app.e.transfersWait = true;
    await app.tap(find.bySemanticsLabel('Transfer'));
    await tester.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
    await tester.pump();
    await app.tap(find.text('Send now'));
    await app.fail(id, VpCommand.transfer);
    expect(app.said, [transferRefused]);
    expect(find.byType(TransferScreen), findsOneWidget);
    app.e.transfersWait = false;
    await app.tap(find.text('Send now'));
    expect(app.e.transferredTo[id], '206');
    await app.end();
  });

  testWidgets('an attended transfer fails later: both calls can be gone back '
      'to, and it can be tried again', (tester) async {
    final (app, held, consult) = await _consulting(tester);
    await app.tap(find.bySemanticsLabel('Complete transfer'));
    expect(app.state(held), CallState.transferring);
    await app.fail(
      held,
      VpCommand.transfer,
      () => app.e.simulateState(held, CallState.heldByMe),
    );
    expect(app.said, [transferRefused]);
    expect(app.state(consult), CallState.connected);
    expect(find.bySemanticsLabel('Complete transfer'), findsOneWidget);

    // To the caller, and back to the colleague: once the notice, which takes
    // the touches on it, has gone from over them.
    await tester.pump(CallNotice.shownFor);
    await app.tap(find.bySemanticsLabel(RegExp('Swap to this call')));
    expect(app.state(held), CallState.connected);
    expect(app.state(consult), CallState.heldByMe);
    await app.tap(find.bySemanticsLabel(RegExp('Swap to this call')));
    expect(app.state(held), CallState.heldByMe);
    expect(app.state(consult), CallState.connected);

    app.e.transfersWait = false;
    await app.tap(find.bySemanticsLabel('Complete transfer'));
    expect(app.e.transfers, 2);
    expect(app.e.activeCalls, isEmpty);
    await app.end();
  });

  testWidgets('the colleague hangs up during the transfer: back to the '
      'caller, and told there', (tester) async {
    final (app, held, consult) = await _consulting(tester);
    await app.tap(find.bySemanticsLabel('Complete transfer'));
    await app.fail(held, VpCommand.transfer, () {
      app.e.simulateState(held, CallState.heldByMe);
      app.e.remoteHangup(consult);
    });
    expect(app.said, [transferRefused]);
    expect(app.router.state.uri.path, Routes.inCall(held));
    final hold = tester.getSemantics(find.bySemanticsLabel('Hold'));
    expect(hold.flagsCollection.isToggled, Tristate.isTrue);
    expect(hold.flagsCollection.isEnabled, Tristate.isTrue);
    await app.end();
  });

  testWidgets('the caller hangs up during the transfer: nothing says they are '
      'still on hold', (tester) async {
    final (app, held, consult) = await _consulting(tester);
    await app.tap(find.bySemanticsLabel('Complete transfer'));
    await app.fail(held, VpCommand.transfer, () => app.e.remoteHangup(held));
    expect(app.said, isEmpty);
    expect(app.state(consult), CallState.connected);
    await app.end();
  });

  testWidgets('a merge fails later; a hold of the other call says which', (
    tester,
  ) async {
    final (app, first) = await _onACall(tester);
    await app.tap(find.bySemanticsLabel('Hold'));
    late String second;
    await tester.runAsync(
      () async => second = app.e.simulateIncoming(remoteNumber: '+61491571266'),
    );
    await app.settle();
    // With a call up, the screen counts no touch at first.
    await tester.pump(const Duration(milliseconds: 600));
    await app.tap(find.bySemanticsLabel('Answer'));
    expect(app.router.state.uri.path, Routes.inCall(second));
    await app.fail(first, VpCommand.merge);
    await app.fail(
      first,
      VpCommand.hold,
      () => app.e.simulateState(first, CallState.connected),
    );
    expect(app.said, [mergeRefused, "Couldn't put the other call on hold."]);
    await app.end();
  });

  // Merge on iOS's own call screen: that one can't say why, so the app does, at
  // once or when it is opened.
  testWidgets('a merge refused on the system call screen: said why', (
    tester,
  ) async {
    final (app, first) = await _onACall(tester);
    await app.tap(find.bySemanticsLabel('Hold'));
    await tester.runAsync(
      () async => app.e.simulateIncoming(remoteNumber: '+61491571266'),
    );
    await app.settle();
    await tester.pump(const Duration(milliseconds: 600));
    await app.tap(find.bySemanticsLabel('Answer'));
    await app.fail(first, VpCommand.merge, null, VpMergeRefusal.sameNumber);
    expect(app.said, [mergeSameNumber]);
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await app.fail(first, VpCommand.merge, null, VpMergeRefusal.hiddenNumber);
    expect(app.said, [mergeSameNumber]);
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await app.settle();
    expect(app.said, [mergeSameNumber, mergeHiddenNumber]);
    expect(app.state(first), CallState.heldByMe);
    await app.end();
  });

  testWidgets('a merge refused at the tap: said once', (tester) async {
    final (app, first) = await _onACall(tester);
    await app.tap(find.bySemanticsLabel('Hold'));
    await tester.runAsync(
      () async => app.e.simulateIncoming(remoteNumber: '+61491571266'),
    );
    await app.settle();
    await tester.pump(const Duration(milliseconds: 600));
    await app.tap(find.bySemanticsLabel('Answer'));
    app.e.refusesMerge = true;
    await app.tap(find.bySemanticsLabel('Merge'));
    expect(app.said, [mergeRefused]);
    expect(app.state(first), CallState.heldByMe);
    await app.end();
  }, variant: TargetPlatformVariant.mobile());

  testWidgets('with the call minimised: a snack bar, gone on the way back to '
      'the call', (tester) async {
    final h = tester.ensureSemantics();
    final (app, id) = await _onACall(tester);
    await app.tap(find.bySemanticsLabel('Hold'));
    app.router.go(Routes.keypad);
    await app.settle();
    await app.fail(id, VpCommand.resume);
    expect(app.said, isEmpty, reason: 'no call screen to say it on');
    expect(find.widgetWithText(SnackBar, resumeRefused), findsOneWidget);
    _expectLive(tester, resumeRefused);
    // Hang up must not be under it.
    await app.tap(find.text('Back to call'));
    await app.settle();
    expect(find.byType(InCallScreen), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    h.dispose();
    await app.end();
  });

  testWidgets('with the app in the background: said on return, if it still '
      'matters', (tester) async {
    final (app, id) = await _onACall(tester);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    void away() {
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
    }

    Future<void> back() async {
      for (final s in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await app.settle();
    }

    away();
    await app.fail(id, VpCommand.hold);
    expect(app.said, isEmpty);
    await back();
    expect(app.said, [holdRefused]);

    // Put on hold after all meanwhile, from the system's screen.
    away();
    await app.fail(id, VpCommand.hold);
    await tester.runAsync(() => app.e.hold(id));
    await back();
    expect(app.said, [holdRefused]);
    await app.end();
  });

  testWidgets("Android's engine and the fake: listening is quiet", (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('voiceplatform/microphone');
    final sent = <String>[];
    messenger.setMockMethodCallHandler(channel, (c) async {
      sent.add(c.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    for (final engine in <CallEngine>[VpLinphoneEngine(), FakeCallEngine()]) {
      final c = ProviderContainer(
        overrides: [callEngineProvider.overrideWithValue(engine)],
      );
      final got = <VpCommandFailure>[];
      final sub = c.read(commandFailuresProvider).listen(got.add);
      await tester.pump();
      expect(got, isEmpty);
      // Not awaited: its future never completes in a test's fake time.
      unawaited(sub.cancel());
      c.dispose();
    }
    expect(sent, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
