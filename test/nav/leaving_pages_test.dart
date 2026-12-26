// The lock over the app, going back from a page, and the keyboard: what an
// iPhone gained must hold there and leave Android as it was.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/screens/messages/thread_screen.dart';

import '../ios_layout/ios_checks.dart';
import '../ios_layout/ios_screens.dart';
import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void main() {
  setUpAll(loadAppFonts);

  Future<Stage> open(
    WidgetTester tester,
    String screen, {
    bool locked = false,
  }) async {
    usePhone(tester);
    final s = Stage(tester);
    if (locked) {
      await s.start(
        (e) => appUnderTest(
          engine: e,
          biometricUnlock: true,
          biometrics: FakeBiometrics(pass: false),
        ),
      );
    } else {
      await iosScreens.firstWhere((x) => x.name == screen).open(s);
    }
    return s;
  }

  List<String> spoken(WidgetTester tester) => [
    for (final n in tester.semantics.simulatedAccessibilityTraversal())
      if (n.getSemanticsData().label.isNotEmpty) n.getSemanticsData().label,
  ];

  testWidgets('locked, a screen reader finds only the lock', variant: _both, (
    tester,
  ) async {
    final h = tester.ensureSemantics();
    final s = await open(tester, '', locked: true);
    expect(spoken(tester), ['VoicePlatform', 'Unlock']);
    await s.end();
    h.dispose();
  });

  testWidgets('a call that rings uncovers the lock, and it is back after', (
    tester,
  ) async {
    final h = tester.ensureSemantics();
    final s = await open(tester, '', locked: true);
    await s.incoming();
    expect(spoken(tester), contains('Answer'));
    expect(find.text('Unlock'), findsNothing);
    await tester.runAsync(
      () => s.engine!.decline(s.engine!.activeCalls.single.id),
    );
    await s.settle();
    expect(spoken(tester), ['VoicePlatform', 'Unlock']);
    await s.end();
    h.dispose();
  }, variant: _both);

  testWidgets('Android: a page opens with no animation and no swipe', (
    tester,
  ) async {
    final s = await open(tester, 'Messages');
    unawaited(s.router.push('/new-message'));
    await tester.pump();
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.byType(NewMessageScreen)))!;
    expect(route.settings, isA<NoTransitionPage<void>>());
    expect(route.transitionDuration, Duration.zero);
    expect(tester.getTopLeft(find.byType(NewMessageScreen)), Offset.zero);
    await swipeBack(tester);
    expect(find.byType(NewMessageScreen), findsOneWidget);
    await s.end();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Transfer: Back takes the caller off hold', variant: _both, (
    tester,
  ) async {
    final s = await open(tester, 'Transfer');
    expect(s.engine!.activeCalls.single.state, CallState.heldByMe);
    await tester.binding.handlePopRoute();
    await s.settle();
    expect(s.location, isNot(endsWith('transfer')));
    expect(s.engine!.activeCalls.single.state, CallState.connected);
    await s.end();
  });

  testWidgets('Transfer: another call ringing leaves the caller on hold', (
    tester,
  ) async {
    final s = await open(tester, 'Transfer');
    final held = s.engine!.activeCalls.single.id;
    await s.incoming(number: '+61355501999', name: 'Second caller');
    expect(s.location, startsWith('/incoming/'));
    expect(
      s.engine!.activeCalls.firstWhere((c) => c.id == held).state,
      CallState.heldByMe,
    );
    await s.end();
  }, variant: _both);

  testWidgets('Transfer: talking to a colleague first keeps the caller held', (
    tester,
  ) async {
    final s = await open(tester, 'Transfer');
    final held = s.engine!.activeCalls.single.id;
    await s.tapLabel(RegExp('^Talk to Mia'));
    await s.settle();
    expect(s.engine!.activeCalls, hasLength(2));
    expect(s.location, isNot(contains(held)));
    expect(
      s.engine!.activeCalls.firstWhere((c) => c.id == held).state,
      CallState.heldByMe,
    );
    await s.end();
  }, variant: _both);

  testWidgets('iPhone: a tap on Send keeps the keyboard up', (tester) async {
    final s = await open(tester, 'Conversation');
    await tester.tap(find.byType(EditableText));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Send'));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await s.end();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Android: a tap elsewhere leaves the keyboard as it was', (
    tester,
  ) async {
    final s = await open(tester, 'New message');
    await tester.tap(find.byType(EditableText).first);
    await tester.pump();
    await tester.tap(find.text('New message'), warnIfMissed: false);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await s.end();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Check your email: Back and Send again are easy to hit', (
    tester,
  ) async {
    usePhone(tester);
    final now = DateTime.utc(2026, 10, 27, 4, 40);
    final auth = ScriptedAuth(const NotSignedIn());
    final s = Stage(tester);
    await s.start(
      (e) => appUnderTest(
        engine: e,
        clock: () => now,
        authController: auth,
        pending: PendingSignIn(
          email: 'ava.nguyen@democo.example',
          requestId: 'r1',
          secret: 's',
          resendAt: now.subtract(const Duration(seconds: 1)),
          expiresAt: now.add(const Duration(minutes: 9)),
        ),
      ),
    );
    await s.push('/sign-in/code');
    final link = tester.getRect(find.text('Send again'));
    await tester.tapAt(link.center + const Offset(0, 21));
    await tester.tapAt(link.center - const Offset(0, 21));
    expect(auth.calls, ['resend', 'resend']);
    await tester.tapAt(link.center + const Offset(0, 30));
    await tester.tapAt(link.centerRight + const Offset(40, 0));
    expect(auth.calls, hasLength(2));
    // What VoiceOver and TalkBack outline.
    final outline = tester.getSemantics(find.bySemanticsLabel('Send again'));
    final least = defaultTargetPlatform == TargetPlatform.iOS ? 44.0 : 48.0;
    expect(outline.rect.height, least);
    expect(outline.rect.width, greaterThanOrEqualTo(least));
    // Alone on its line.
    final question = tester.getRect(
      find.textContaining("Didn't get it?", findRichText: true),
    );
    expect(link.top, greaterThanOrEqualTo(question.bottom));

    final back = tester.getRect(find.bySemanticsLabel('Back'));
    expect(back.width, greaterThanOrEqualTo(44));
    expect(back.height, greaterThanOrEqualTo(44));
    await tester.tapAt(back.topLeft + const Offset(3, 3));
    await s.settle();
    expect(s.location, '/sign-in');
    await s.end();
  }, variant: _both);

  testWidgets('iPhone: a swipe let go early keeps the contact open', (
    tester,
  ) async {
    final s = await open(tester, 'Colleague');
    final back = find.bySemanticsLabel('Back to Contacts');
    expect(back, findsOneWidget);
    await swipeBack(tester, by: 60);
    expect(back, findsOneWidget);
    await swipeBack(tester);
    expect(back, findsNothing);
    expect(find.text('Mia Rossi'), findsOneWidget);
    await s.end();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
