// Me's settings, the outcomes me_test leaves out, in the whole app with no
// network: an office-hours override sent and refused, a status that
// didn't save, call logs that didn't send, Sign out cancelled, and the
// fingerprint or face unlock switch.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/app_harness.dart';
import '../support/phone.dart';

final _now = DateTime.utc(2026, 12, 23, 0, 30);

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> _openMe(WidgetTester t) async {
  await t.tap(
    find.descendant(of: find.byType(VpTabBar), matching: find.text('Me')),
  );
  await _settle(t);
}

/// The page's own list, not a sideways chip row.
final _vertical = find
    .byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    )
    .first;

Future<void> _scrollTo(WidgetTester t, Finder f) async {
  await t.scrollUntilVisible(f, 200, scrollable: _vertical);
  await t.pump();
}

/// A status the server refuses.
class _RefusedStatus extends PresetStatus {
  _RefusedStatus() : super(StatusStatus.available);

  @override
  Future<void> set(StatusInputStatus s, {DateTime? dndUntil}) async {
    sent.add(s);
    throw StateError('refused');
  }
}

void main() {
  group('Office hours', () {
    testWidgets('a mode picked goes to the server for those hours', (
      tester,
    ) async {
      usePhone(tester);
      final api = FakeApi({
        'POST /me/office-hours/${fx.officeHoursId}/override': (r) =>
            fx.officeHours('closed'),
      });
      await tester.pumpWidget(await appUnderTest(clock: () => _now, api: api));
      await _settle(tester);
      await _openMe(tester);
      await tester.tap(find.text('Change'));
      await _settle(tester);
      expect(find.text('Business hours'), findsOneWidget);
      await tester.tap(find.text('Closed until changed back'));
      await _settle(tester);
      final sent = api.requests.where((r) => r.path.endsWith('/override'));
      expect(sent, hasLength(1));
      expect(sent.single.body, contains('"mode":"closed"'));
      expect(find.text("That didn't save. Try again."), findsNothing);
    });

    testWidgets("a refused override says it didn't save", (tester) async {
      usePhone(tester);
      final api = FakeApi(); // 404 for the override
      await tester.pumpWidget(await appUnderTest(clock: () => _now, api: api));
      await _settle(tester);
      await _openMe(tester);
      await tester.tap(find.text('Change'));
      await _settle(tester);
      await tester.tap(find.text('Open until changed back'));
      await _settle(tester);
      expect(find.text("That didn't save. Try again."), findsOneWidget);
    });

    testWidgets('closing the sheet sends nothing', (tester) async {
      usePhone(tester);
      final api = FakeApi();
      await tester.pumpWidget(await appUnderTest(clock: () => _now, api: api));
      await _settle(tester);
      await _openMe(tester);
      await tester.tap(find.text('Change'));
      await _settle(tester);
      // Tap the barrier above the sheet.
      await tester.tapAt(const Offset(195, 100));
      await _settle(tester);
      expect(find.text('Follow the schedule'), findsNothing);
      expect(api.requests.where((r) => r.path.endsWith('/override')), isEmpty);
    });
  });

  testWidgets("a status the server refuses says it didn't save", (
    tester,
  ) async {
    usePhone(tester);
    final status = _RefusedStatus();
    await tester.pumpWidget(
      await appUnderTest(clock: () => _now, statusController: status),
    );
    await _settle(tester);
    await _openMe(tester);
    await tester.tap(find.bySemanticsLabel('Away'));
    await _settle(tester);
    expect(status.sent, [StatusInputStatus.away]);
    expect(find.text("That didn't save. Try again."), findsOneWidget);
  });

  group('Send call logs to support', () {
    testWidgets("logs that didn't send say so", (tester) async {
      usePhone(tester);
      await tester.pumpWidget(
        await appUnderTest(
          clock: () => _now,
          sendCallLogs: () async => throw StateError('offline'),
        ),
      );
      await _settle(tester);
      await _openMe(tester);
      await _scrollTo(tester, find.text('Send call logs to support'));
      await tester.tap(find.text('Send call logs to support'));
      await _settle(tester);
      expect(find.text("The logs didn't send. Try again."), findsOneWidget);
    });

    testWidgets('no call yet: nothing to send', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(
        await appUnderTest(clock: () => _now, sendCallLogs: () async => null),
      );
      await _settle(tester);
      await _openMe(tester);
      await _scrollTo(tester, find.text('Send call logs to support'));
      await tester.tap(find.text('Send call logs to support'));
      await _settle(tester);
      expect(
        find.text('There is no call on this phone to send yet.'),
        findsOneWidget,
      );
    });
  });

  testWidgets('Sign out, then Cancel: still signed in', (tester) async {
    usePhone(tester);
    final auth = ScriptedAuth(
      const SignedIn('60000000-0000-4000-8000-000000000001'),
    );
    await tester.pumpWidget(
      await appUnderTest(clock: () => _now, authController: auth),
    );
    await _settle(tester);
    await _openMe(tester);
    await _scrollTo(tester, find.bySemanticsLabel('Sign out'));
    await tester.tap(find.bySemanticsLabel('Sign out'));
    await _settle(tester);
    expect(find.text('Sign out of this phone?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(find.text('Sign out of this phone?'), findsNothing);
    // (A token refresh may run meanwhile; only the sign-out matters here.)
    expect(auth.calls, isNot(contains('signOut')));
    expect(find.text('Send call logs to support'), findsOneWidget);
  });

  group('Unlock with fingerprint or face', () {
    Finder unlockSwitch() => find.ancestor(
      of: find.text('Unlock with fingerprint or face'),
      matching: find.byType(SwitchListTile),
    );

    testWidgets('on: checked once, then kept on', (tester) async {
      usePhone(tester);
      final bio = FakeBiometrics();
      await tester.pumpWidget(
        await appUnderTest(clock: () => _now, biometrics: bio),
      );
      await _settle(tester);
      await _openMe(tester);
      await _scrollTo(tester, unlockSwitch());
      await tester.tap(unlockSwitch());
      await _settle(tester);
      expect(bio.asked, 1);
      expect(tester.widget<SwitchListTile>(unlockSwitch()).value, isTrue);
      expect(
        find.text("This phone can't unlock the app that way."),
        findsNothing,
      );
    });

    testWidgets("a phone with no screen lock: stays off and says why", (
      tester,
    ) async {
      usePhone(tester);
      final bio = FakeBiometrics(available: false);
      await tester.pumpWidget(
        await appUnderTest(clock: () => _now, biometrics: bio),
      );
      await _settle(tester);
      await _openMe(tester);
      await _scrollTo(tester, unlockSwitch());
      await tester.tap(unlockSwitch());
      await _settle(tester);
      expect(bio.asked, 0, reason: 'not asked on a phone that cannot');
      expect(tester.widget<SwitchListTile>(unlockSwitch()).value, isFalse);
      expect(
        find.text("This phone can't unlock the app that way."),
        findsOneWidget,
      );
    });

    testWidgets('a failed check: stays off', (tester) async {
      usePhone(tester);
      final bio = FakeBiometrics(pass: false);
      await tester.pumpWidget(
        await appUnderTest(clock: () => _now, biometrics: bio),
      );
      await _settle(tester);
      await _openMe(tester);
      await _scrollTo(tester, unlockSwitch());
      await tester.tap(unlockSwitch());
      await _settle(tester);
      expect(bio.asked, 1);
      expect(tester.widget<SwitchListTile>(unlockSwitch()).value, isFalse);
    });

    testWidgets('off again needs no check', (tester) async {
      usePhone(tester);
      final bio = FakeBiometrics();
      await tester.pumpWidget(
        await appUnderTest(
          clock: () => _now,
          biometrics: bio,
          prefs: const {BiometricUnlockNotifier.storageKey: true},
        ),
      );
      await _settle(tester);
      // The lock covers the app at start; the check passes.
      if (find.text('Unlock').evaluate().isNotEmpty) {
        await tester.tap(find.text('Unlock'));
        await _settle(tester);
      }
      final before = bio.asked;
      await _openMe(tester);
      await _scrollTo(tester, unlockSwitch());
      expect(tester.widget<SwitchListTile>(unlockSwitch()).value, isTrue);
      await tester.tap(unlockSwitch());
      await _settle(tester);
      expect(bio.asked, before);
      expect(tester.widget<SwitchListTile>(unlockSwitch()).value, isFalse);
    });
  });
}
