// Me, "Ask to delete my account", on both phones: who to ask and what
// stays. The app deletes nothing, and promises nothing (App Review 5.1.1(v)).
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/api/export.dart' show Me;
import 'package:voiceplatform_app/screens/me/me_pages.dart';
import 'package:voiceplatform_app/screens/me/me_screen.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
import 'package:voiceplatform_app/widgets/privacy_link.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void main() {
  setUpAll(loadAppFonts);

  Future<FakePhone> open(
    WidgetTester tester, {
    bool details = true,
    String? support,
    ThemePreference theme = ThemePreference.light,
  }) async {
    final phone = FakePhone();
    await tester.pumpWidget(
      await appUnderTest(
        phone: phone,
        theme: theme,
        platform: defaultTargetPlatform == TargetPlatform.iOS
            ? 'ios'
            : 'android',
        me: !details
            ? () async => throw Exception('offline')
            : support == null
            ? null
            : () async => Me.fromJson({
                ...fx.me(status: 'available'),
                'support': {'name': 'Demo Telco', 'phone': support},
              }),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(VpTabBar), matching: find.text('Me')),
    );
    await tester.pumpAndSettle();
    final row = find.descendant(
      of: find.byType(MeScreen),
      matching: find.text(askDeleteTitle),
    );
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find
          .descendant(
            of: find.byType(MeScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(AskDeleteScreen), findsOneWidget);
    return phone;
  }

  final page = find.descendant(
    of: find.byType(AskDeleteScreen),
    matching: find.byType(Scrollable),
  );

  /// All of the page's words, from top to end.
  Future<String> read(WidgetTester tester) async {
    final words = <String>{};
    void take() => words.addAll([
      for (final t in tester.widgetList<Text>(
        find.descendant(
          of: find.byType(AskDeleteScreen),
          matching: find.byType(Text),
        ),
      ))
        ?t.data,
    ]);
    take();
    for (var i = 0; i < 40; i++) {
      await tester.drag(page, const Offset(0, -200));
      await tester.pumpAndSettle();
      take();
    }
    return words.join('\n');
  }

  testWidgets('from Me: who runs the account, who to ask, what is kept', (
    tester,
  ) async {
    usePhone(tester);
    await open(tester);
    final words = await read(tester);
    for (final w in [
      'Your account belongs to your workplace, Demo Co, so it can\'t be deleted in the app.',
      "Your workplace's administrator for VoicePlatform.",
      'Your phone provider, Demo Telco, on 03 5550 4000.',
      'Us, by email to support@voiceplatform.com.au, with the subject "Delete my data".',
      'Your workplace and we then go through it with you.',
      'What stays',
      'Call and billing records.',
      'Our record of account actions, such as signing in. It can have your name, your email address and the numbers you entered in it.',
      'What belongs to your workplace, such as texts, call history and call recordings on its lines.',
      "Signing out or removing the app doesn't delete your account.",
    ]) {
      expect(words, contains(w));
    }
    // Nothing is said to be deleted for certain, and no period is given: what
    // the platform can do is less than that today.
    expect(words, isNot(matches(RegExp('(is|are|be|gets) deleted[.:]'))));
    expect(words, isNot(contains('What is deleted')));
    // Nobody can delete call history early, the workplace included.
    expect(words, isNot(contains('decides')));
    expect(words, isNot(matches(RegExp(r'\d+ (days|months|years)'))));
    expect(words, isNot(contains('\u2014')));
    // Nothing here deletes, and nothing on an iPhone names a plan or a price.
    expect(find.text('Delete'), findsNothing);
    expect(
      words,
      isNot(matches(RegExp('licence|Advanced|price', caseSensitive: false))),
    );
    // And back to Me.
    await tester.drag(page, const Offset(0, 5000));
    await tester.pumpAndSettle();
    // The arrow, at the left of its line.
    final back = tester.getRect(find.bySemanticsLabel('Back'));
    await tester.tapAt(back.centerLeft + const Offset(32, 0));
    await tester.pumpAndSettle();
    expect(find.byType(AskDeleteScreen), findsNothing);
  }, variant: _both);

  // The platform takes any text of up to 40 characters.
  for (final typed in [
    '03 5550 4000 (option 2)',
    '03 5550 4000 or 03 5550 4001',
    '1300 975 707 ext 12',
  ]) {
    testWidgets("the provider's number as they wrote it: $typed", (
      tester,
    ) async {
      usePhone(tester);
      final phone = await open(tester, support: '  $typed ');
      final line = find.text('Your phone provider, Demo Telco, on $typed.');
      expect(line, findsOneWidget);
      // Words, not a link: a tap does nothing.
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(phone.opened, isEmpty);
      expect(phone.dialled, isEmpty);
    }, variant: _both);
  }

  testWidgets('no number, or an empty one: the name alone', (tester) async {
    usePhone(tester);
    await open(tester, support: ' ');
    expect(find.text('Your phone provider, Demo Telco.'), findsOneWidget);
  });

  testWidgets('with no details loaded: the same page, with no gaps', (
    tester,
  ) async {
    usePhone(tester);
    await open(tester, details: false);
    final words = await read(tester);
    expect(
      words,
      contains("Your account belongs to your workplace, so it can't be"),
    );
    expect(words, contains('Your phone provider.'));
    expect(words, isNot(contains(', ,')));
    expect(words, isNot(contains('null')));
  }, variant: _both);

  testWidgets('the address is copied, and the policy opens at its part', (
    tester,
  ) async {
    usePhone(tester);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final phone = await open(tester);
    await tester.scrollUntilVisible(
      find.text('Copy our email address'),
      100,
      scrollable: page,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy our email address'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(copied, supportEmail);
    expect(find.text('Email address copied.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    final policy = find.text('Read the privacy policy');
    await tester.scrollUntilVisible(policy, 100, scrollable: page);
    await tester.ensureVisible(policy);
    await tester.pumpAndSettle();
    await tester.tap(policy);
    await tester.pumpAndSettle();
    expect(phone.opened, [privacyPolicyDeletionUrl]);
    expect(phone.dialled, isEmpty);
  }, variant: _both);

  testWidgets('a screen reader: headings, links, and no dots', (tester) async {
    usePhone(tester);
    final h = tester.ensureSemantics();
    await open(tester);
    for (final heading in [askDeleteTitle, 'How to ask', 'What stays']) {
      expect(
        tester.getSemantics(find.bySemanticsLabel(heading)),
        isSemantics(isHeader: true),
        reason: heading,
      );
    }
    expect(
      tester.getSemantics(find.bySemanticsLabel('Copy our email address')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    expect(find.bySemanticsLabel(RegExp('•')), findsNothing);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    h.dispose();
  }, variant: _both);

  testWidgets('200 % text on a small phone: all of it, and nothing cut off', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester, theme: ThemePreference.dark);
    final words = await read(tester);
    expect(tester.takeException(), isNull);
    expect(words, contains("doesn't delete your account."));
  }, variant: _both);

  test('the policy still says the same', () {
    // The page and the policy change together. The published copy is on
    // gh-pages; these are the lines that the page repeats from it.
    expect(
      privacyPolicyDeletionUrl,
      '$privacyPolicyUrl#how-to-request-deletion-of-your-data',
    );
    final listing = File('docs/store/privacy-policy.md').readAsStringSync();
    expect(listing, contains(supportEmail));
  });
}
