// At the foot of sign-in, on both phones: that crash reports are sent.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/diagnostics/diagnostics.dart';
import 'package:voiceplatform_app/screens/signin/sign_in_screen.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void main() {
  setUpAll(loadAppFonts);
  final line = find.text(crashReportsLine);

  Future<void> signIn(
    WidgetTester tester, {
    bool? sends = true,
    ThemePreference theme = ThemePreference.light,
  }) async {
    await tester.pumpWidget(
      await appUnderTest(
        auth: const NotSignedIn(),
        crashReports: sends,
        theme: theme,
      ),
    );
    await tester.pumpAndSettle();
  }

  test('the words: exactly as approved', () {
    expect(
      crashReportsLine,
      'Crash reports are cleaned on your phone, then sent to us.',
    );
  });

  testWidgets('under the version, above the policy, clear of the home bar', (
    tester,
  ) async {
    usePhone(tester);
    tester.view.viewPadding = const FakeViewPadding(top: 94, bottom: 96);
    tester.view.padding = const FakeViewPadding(top: 94, bottom: 96);
    final h = tester.ensureSemantics();
    await signIn(tester);
    expect(line, findsOneWidget);
    final at = tester.getRect(line);
    final version = tester.getRect(find.textContaining('Version '));
    expect(at.top, greaterThanOrEqualTo(version.bottom));
    expect(at.bottom, lessThanOrEqualTo(844 - 48));
    final policy = find.text('Privacy policy');
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      expect(tester.getRect(policy).top, greaterThanOrEqualTo(at.bottom));
    } else {
      expect(policy, findsNothing);
    }
    // Read out as plain text, on its own.
    expect(
      tester.getSemantics(find.bySemanticsLabel(crashReportsLine)),
      isSemantics(
        label: crashReportsLine,
        hasTapAction: false,
        isButton: false,
        isLink: false,
      ),
    );
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    h.dispose();
  }, variant: _both);

  for (final (theme, least) in [
    (ThemePreference.light, 4.5),
    (ThemePreference.dark, 4.5),
  ]) {
    testWidgets('AA contrast, ${theme.name}', (tester) async {
      usePhone(tester);
      await signIn(tester, theme: theme);
      final fg = tester.widget<Text>(line).style!.color!.computeLuminance();
      final bg = Theme.of(tester.element(line)).scaffoldBackgroundColor
          .computeLuminance();
      final (hi, lo) = fg > bg ? (fg, bg) : (bg, fg);
      expect((hi + 0.05) / (lo + 0.05), greaterThanOrEqualTo(least));
    });
  }

  testWidgets('a build that sends none says nothing', (tester) async {
    usePhone(tester);
    // As the build itself decides: this one has no address for reports.
    await signIn(tester, sends: null);
    expect(Diagnostics.enabled, isFalse);
    expect(line, findsNothing);
  }, variant: _both);

  testWidgets('200 % text on a small phone: whole, and a scroll away', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await signIn(tester);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(line);
    await tester.pumpAndSettle();
    final at = tester.getRect(line);
    expect(at.left, greaterThanOrEqualTo(0));
    expect(at.right, lessThanOrEqualTo(320));
    expect(at.bottom, lessThanOrEqualTo(568));
  }, variant: _both);
}
