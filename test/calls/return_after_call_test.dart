// B989: when the last call ends with its screen showing, the app asks the
// engine to hand the phone back to the app or lock screen that was in front
// when the call rang (the engine decides: only a call opened from its
// notification with another app or the lock screen in front goes back).
// The tabs still go back to where the user was, for the next time the app
// is opened. Not asked while another call rings or is up, or when the user
// had left the call screen for the app's own tabs. Two calls that come
// together (IOS-64): answering one from its notification shows the one still
// ringing, and the app stays in front until neither is left.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpUiRequest, VpUiRequestKind;

import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

const _account = SipAccount(
  authUsername: 'mock-202-pixel8',
  password: 'test-password',
  domain: 'sip.demo-co.example',
  outboundProxy: 'sip:sip.voiceplatform.example:5061;transport=tls',
  displayName: 'Ava Nguyen',
  expiresSeconds: 600,
  instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
);

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<FakeCallEngine> _engine() async {
  final e = FakeCallEngine(
    outgoing: OutgoingScript.manual,
    registerAfter: Duration.zero,
  );
  await e.start();
  await e.register(_account);
  return e;
}

GoRouter _router(WidgetTester t) =>
    ProviderScope.containerOf(t.element(find.byType(Navigator).first))
        .read(routerProvider);

/// The screen requests the engine sends when a notification is answered.
class _Ui implements EngineUi {
  final _requests = StreamController<VpUiRequest>.broadcast();
  void add(VpUiRequest r) => _requests.add(r);
  VpUiRequest? first;

  @override
  Stream<VpUiRequest> get requests => _requests.stream;

  @override
  Future<VpUiRequest?> take() async {
    final r = first;
    first = null;
    return r;
  }
}

void main() {
  setUpAll(loadAppFonts);

  group('one of two ringing calls answered from its notification:', () {
    String here(WidgetTester t) =>
        _router(t).routerDelegate.currentConfiguration.uri.path;

    /// Two ring, and the first is answered from its notification over another
    /// app. [cold]: the answer also started the app.
    Future<(FakeCallEngine, FakeExtras, String, String)> answered(
      WidgetTester t, {
      bool cold = false,
    }) async {
      usePhone(t);
      final e = await _engine();
      final extras = FakeExtras()..movesToBack = true;
      final ui = _Ui();
      late String one;
      late String other;
      void ring() {
        one = e.simulateIncoming(remoteNumber: '+61355501987');
        other = e.simulateIncoming(remoteNumber: '+61491570737');
      }

      Future<void> start() async =>
          t.pumpWidget(await appUnderTest(engine: e, extras: extras, ui: ui));
      if (cold) {
        await t.runAsync(() async {
          ring();
          await e.answer(one);
        });
        ui.first = VpUiRequest(VpUiRequestKind.showCall, one);
        await start();
      } else {
        await start();
        await _settle(t);
        await t.runAsync(() async => ring());
        await _settle(t);
        await t.runAsync(() async => e.answer(one));
        ui.add(VpUiRequest(VpUiRequestKind.showCall, one));
      }
      await _settle(t);
      expect(here(t), Routes.incoming(other));
      expect(extras.moveToBackAsks, 0);
      return (e, extras, one, other);
    }

    for (final cold in [false, true]) {
      final how = cold ? ' (the answer started the app)' : '';

      testWidgets('it ends, and the other can still be answered$how', (
        tester,
      ) async {
        final (e, extras, one, other) = await answered(tester, cold: cold);
        await tester.runAsync(() async => e.remoteHangup(one));
        await _settle(tester);
        expect(here(tester), Routes.incoming(other));
        expect(extras.moveToBackAsks, 0, reason: 'the other still rings');
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.bySemanticsLabel('Answer'));
        await _settle(tester);
        expect(here(tester), Routes.inCall(other));
        expect(extras.moveToBackAsks, 0, reason: 'the other is up');
        await tester.runAsync(() async => e.remoteHangup(other));
        await _settle(tester);
        expect(extras.moveToBackAsks, 1);
        expect(find.byType(VpTabBar), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await e.dispose();
      });

      testWidgets('the other stops ringing: back to the call, and asked only '
          'when that ends$how', (tester) async {
        final (e, extras, one, other) = await answered(tester, cold: cold);
        await tester.runAsync(() async => e.remoteHangup(other));
        await _settle(tester);
        expect(here(tester), Routes.inCall(one));
        expect(extras.moveToBackAsks, 0, reason: 'the answered call is up');
        await tester.runAsync(() async => e.remoteHangup(one));
        await _settle(tester);
        expect(extras.moveToBackAsks, 1);
        expect(find.byType(VpTabBar), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await e.dispose();
      });
    }

    testWidgets('it ends while the user is on a tab: the one ringing comes '
        'up', (tester) async {
      final (e, extras, one, other) = await answered(tester);
      _router(tester).go(Routes.contacts);
      await _settle(tester);
      await tester.runAsync(() async => e.remoteHangup(one));
      await _settle(tester);
      expect(here(tester), Routes.incoming(other));
      expect(extras.moveToBackAsks, 0);
      await tester.pumpWidget(const SizedBox());
      await e.dispose();
    });

    testWidgets('both end at the same moment: asked once', (tester) async {
      final (e, extras, one, other) = await answered(tester);
      await tester.runAsync(() async {
        e.remoteHangup(one);
        e.remoteHangup(other);
      });
      await _settle(tester);
      expect(extras.moveToBackAsks, 1);
      expect(find.byType(VpTabBar), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await e.dispose();
    });
  });

  group('with the app lock on:', () {
    final unlock = find.text('Unlock');

    /// Rings over another app, and is answered from its notification. [cold]:
    /// the answer also started the app.
    Future<(FakeCallEngine, FakeExtras, String)> answered(
      WidgetTester t, {
      bool cold = false,
    }) async {
      usePhone(t);
      final e = await _engine();
      final extras = FakeExtras()..movesToBack = true;
      final ui = _Ui();
      late String id;
      Future<void> start() async => t.pumpWidget(
        await appUnderTest(
          engine: e,
          extras: extras,
          ui: ui,
          biometricUnlock: true,
          biometrics: FakeBiometrics(pass: false),
        ),
      );
      Future<void> answer() => t.runAsync(() async {
        id = e.simulateIncoming(remoteNumber: '+61355501987');
        await e.answer(id);
      });
      if (cold) {
        await answer();
        ui.first = VpUiRequest(VpUiRequestKind.showCall, id);
        await start();
      } else {
        await start();
        await _settle(t);
        expect(unlock, findsOneWidget);
        await answer();
        ui.add(VpUiRequest(VpUiRequestKind.showCall, id));
      }
      await _settle(t);
      expect(find.byType(InCallScreen).hitTestable(), findsOneWidget);
      expect(unlock, findsNothing, reason: 'the call is never covered');
      return (e, extras, id);
    }

    for (final cold in [false, true]) {
      testWidgets('the call ends: asked once, and the tabs are covered'
          '${cold ? ' (the answer started the app)' : ''}', (tester) async {
        final (e, extras, id) = await answered(tester, cold: cold);
        await tester.runAsync(() async => e.remoteHangup(id));
        // The very next frame: the tabs don't flash before the app goes back.
        await tester.pump();
        expect(extras.moveToBackAsks, 1);
        expect(unlock.hitTestable(), findsOneWidget);
        await _settle(tester);
        expect(extras.moveToBackAsks, 1);
        expect(unlock.hitTestable(), findsOneWidget);
        expect(find.text('Back to call'), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await e.dispose();
      });
    }

    testWidgets('the call ends with Transfer open, still covered: asked once', (
      tester,
    ) async {
      final (e, extras, id) = await answered(tester);
      await tester.tap(find.bySemanticsLabel('Transfer'));
      await _settle(tester);
      expect(find.byType(TransferScreen), findsOneWidget);
      expect(unlock.hitTestable(), findsOneWidget);
      expect(extras.moveToBackAsks, 0);
      await tester.runAsync(() async => e.remoteHangup(id));
      await _settle(tester);
      expect(find.byType(TransferScreen), findsNothing);
      expect(extras.moveToBackAsks, 1);
      expect(unlock.hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await e.dispose();
    });

    testWidgets('Transfer open and another rings: that one shows, uncovered, '
        'and the app stays until it is over', (tester) async {
      final (e, extras, id) = await answered(tester);
      await tester.tap(find.bySemanticsLabel('Transfer'));
      await _settle(tester);
      late String other;
      await tester.runAsync(
        () async => other = e.simulateIncoming(remoteNumber: '+61491570737'),
      );
      await _settle(tester);
      await tester.runAsync(() async => e.remoteHangup(id));
      await _settle(tester);
      expect(find.byType(IncomingScreen).hitTestable(), findsOneWidget);
      expect(unlock, findsNothing);
      expect(extras.moveToBackAsks, 0);
      await tester.runAsync(() async => e.remoteHangup(other));
      await _settle(tester);
      expect(extras.moveToBackAsks, 1);
      expect(unlock.hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await e.dispose();
    });
  });

  testWidgets('no lock, and the call ends with Transfer open: asked once', (
    tester,
  ) async {
    usePhone(tester);
    final e = await _engine();
    final extras = FakeExtras()..movesToBack = true;
    await tester.pumpWidget(await appUnderTest(engine: e, extras: extras));
    await _settle(tester);
    late String id;
    await tester.runAsync(() async {
      id = e.simulateIncoming(remoteNumber: '+61355501987');
      await e.answer(id);
    });
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Transfer'));
    await _settle(tester);
    expect(find.byType(TransferScreen).hitTestable(), findsOneWidget);
    await tester.runAsync(() async => e.remoteHangup(id));
    await _settle(tester);
    expect(extras.moveToBackAsks, 1);
    expect(find.byType(TransferScreen), findsNothing);
    expect(find.byType(VpTabBar).hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await e.dispose();
  });

  testWidgets('answered, then the caller hangs up: asked once; the tabs are '
      'back', (tester) async {
    usePhone(tester);
    final e = await _engine();
    final extras = FakeExtras()..movesToBack = true;
    await tester.pumpWidget(await appUnderTest(engine: e, extras: extras));
    await _settle(tester);
    late String id;
    await tester.runAsync(
      () async => id = e.simulateIncoming(remoteNumber: '+61355501987'),
    );
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    expect(find.byType(InCallScreen), findsOneWidget);
    expect(extras.moveToBackAsks, 0, reason: 'not while the call is up');
    await tester.runAsync(() async => e.remoteHangup(id));
    await _settle(tester);
    expect(extras.moveToBackAsks, 1);
    expect(find.byType(InCallScreen), findsNothing);
    expect(find.byType(VpTabBar), findsOneWidget);
    expect(find.byType(KeypadScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await e.dispose();
  });

  testWidgets('declined on the incoming screen: asked once', (tester) async {
    usePhone(tester);
    final e = await _engine();
    final extras = FakeExtras();
    await tester.pumpWidget(await appUnderTest(engine: e, extras: extras));
    await _settle(tester);
    await tester.runAsync(
      () async => e.simulateIncoming(remoteNumber: '+61355501987'),
    );
    await _settle(tester);
    expect(find.byType(IncomingScreen), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Decline'));
    await _settle(tester);
    expect(extras.moveToBackAsks, 1);
    expect(find.byType(VpTabBar), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await e.dispose();
  });

  testWidgets('a call waiting: not asked until the last call ends', (
    tester,
  ) async {
    usePhone(tester);
    final e = await _engine();
    final extras = FakeExtras();
    await tester.pumpWidget(await appUnderTest(engine: e, extras: extras));
    await _settle(tester);
    late String first;
    late String second;
    await tester.runAsync(
      () async => first = e.simulateIncoming(remoteNumber: '+61355501987'),
    );
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    await tester.runAsync(
      () async => second = e.simulateIncoming(remoteNumber: '+61491570737'),
    );
    await _settle(tester);
    expect(find.byType(IncomingScreen), findsOneWidget);
    await tester.runAsync(() async => e.remoteHangup(first));
    await _settle(tester);
    expect(extras.moveToBackAsks, 0, reason: 'the second call still rings');
    await tester.runAsync(() async => e.decline(second));
    await _settle(tester);
    expect(extras.moveToBackAsks, 1);
    expect(find.byType(VpTabBar), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await e.dispose();
  });

  testWidgets('the user left the call screen for the keypad (Add call): not '
      'asked when the call ends', (tester) async {
    usePhone(tester);
    final e = await _engine();
    final extras = FakeExtras()..movesToBack = true;
    await tester.pumpWidget(await appUnderTest(engine: e, extras: extras));
    await _settle(tester);
    late String id;
    await tester.runAsync(
      () async => id = e.simulateIncoming(remoteNumber: '+61355501987'),
    );
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    _router(tester).go('${Routes.keypad}?add=1');
    await _settle(tester);
    expect(find.byType(KeypadScreen), findsOneWidget);
    await tester.runAsync(() async => e.remoteHangup(id));
    await _settle(tester);
    expect(extras.moveToBackAsks, 0);
    expect(find.byType(KeypadScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await e.dispose();
  });

  testWidgets('an outgoing call ended on its screen: asked once, and the '
      'engine keeps the app in front', (tester) async {
    // The ask is the same for every call; the engine says no for a call the
    // user placed (AppFront.dialled), including after an earlier hand-back
    // that was never taken (the Add call case above).
    usePhone(tester);
    final e = await _engine();
    final extras = FakeExtras();
    await tester.pumpWidget(await appUnderTest(engine: e, extras: extras));
    await _settle(tester);
    late String id;
    await tester.runAsync(() async => id = await e.call('+61491570737'));
    await _settle(tester);
    expect(find.byType(InCallScreen), findsOneWidget);
    await tester.runAsync(() async => e.remoteAnswer(id));
    await _settle(tester);
    expect(extras.moveToBackAsks, 0, reason: 'not while the call is up');
    await tester.runAsync(() async => e.remoteHangup(id));
    await _settle(tester);
    expect(extras.moveToBackAsks, 1);
    expect(find.byType(InCallScreen), findsNothing);
    expect(find.byType(VpTabBar), findsOneWidget);
    expect(find.byType(KeypadScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await e.dispose();
  });
}
