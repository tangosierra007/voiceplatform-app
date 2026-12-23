// B989: when the last call ends with its screen showing, the app asks the
// engine to hand the phone back to the app or lock screen that was in front
// when the call rang (the engine decides: only a call opened from its
// notification with another app or the lock screen in front goes back).
// The tabs still go back to where the user was, for the next time the app
// is opened. Not asked while another call rings or is up, or when the user
// had left the call screen for the app's own tabs.
import 'package:call_engine/call_engine.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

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

void main() {
  setUpAll(loadAppFonts);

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
