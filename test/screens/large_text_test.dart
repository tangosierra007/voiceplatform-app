// At 200% text on a small phone: sheets that scroll, the emergency button that
// stays in view, words that aren't broken, and what a screen reader finds.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:call_engine/call_engine.dart';
import 'package:voiceplatform_app/api/models/status_status.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/screens/signin/update_screen.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

const _phone = Size(360, 640);

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

void _small(WidgetTester tester, {double text = 2, Size size = _phone}) {
  const pad = FakeViewPadding(top: 24, bottom: 48);
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size
    ..padding = pad
    ..viewPadding = pad;
  tester.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

void _go(WidgetTester t, String to) =>
    ProviderScope.containerOf(t.element(find.byType(Navigator).first))
        .read(routerProvider)
        .go(to);

Future<void> _tab(WidgetTester t, String tab) async {
  await t.tap(
    find.descendant(of: find.byType(VpTabBar), matching: find.text(tab)),
  );
  await _settle(t);
}

/// Every word of [text], as drawn, is on one line.
void _wholeWords(WidgetTester tester, String text) {
  final p = tester.renderObject<RenderParagraph>(
    find.descendant(of: find.text(text), matching: find.byType(RichText)),
  );
  for (final word in RegExp(r'\S+').allMatches(text)) {
    final boxes = p.getBoxesForSelection(
      TextSelection(baseOffset: word.start, extentOffset: word.end),
    );
    expect(
      boxes.map((b) => b.top.round()).toSet(),
      hasLength(1),
      reason: word[0],
    );
  }
}

/// WCAG's contrast ratio of two opaque colours.
double _contrast(Color a, Color b) {
  final (x, y) = (a.computeLuminance(), b.computeLuminance());
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('emergency sheet: the button is in view without a scroll', (
    tester,
  ) async {
    _small(tester);
    final phone = FakePhone();
    await tester.pumpWidget(await appUnderTest(phone: phone));
    await _settle(tester);
    // The sheet by itself: no number is typed.
    showEmergencySheet(tester.element(find.byType(KeypadScreen)), '');
    await _settle(tester);
    final button = find.text('Call 000 now').hitTestable();
    expect(button, findsOneWidget);
    expect(tester.getRect(button).bottom, lessThan(_phone.height - 48));
    expect(find.text('Cancel').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(phone.dialled, isEmpty);
  });

  testWidgets('the Do not disturb and caller ID sheets scroll to their end', (
    tester,
  ) async {
    _small(tester);
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    // Behind More on a phone this small.
    await tester.tap(find.bySemanticsLabel('More'));
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('^Calls show')).first);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(180, 30));
    await _settle(tester);

    await _tab(tester, 'Me');
    final dnd = find.text('Do not disturb');
    await tester.ensureVisible(dnd.first);
    await _settle(tester);
    await tester.tap(dnd.first);
    await _settle(tester);
    final last = find.text('Until I change it');
    await tester.ensureVisible(last);
    await _settle(tester);
    expect(last.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Check your email: Back and Send again are 48 high', (
    tester,
  ) async {
    _small(tester, text: 1);
    final h = tester.ensureSemantics();
    final now = DateTime.utc(2026, 10, 27, 4, 40);
    final auth = ScriptedAuth(const NotSignedIn());
    await tester.pumpWidget(
      await appUnderTest(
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
    await _settle(tester);
    _go(tester, '/sign-in/code');
    await _settle(tester);
    for (final label in ['Back', 'Send again']) {
      final r = tester.getSemantics(find.bySemanticsLabel(label)).rect;
      expect(r.height, greaterThanOrEqualTo(48), reason: label);
      expect(r.width, greaterThanOrEqualTo(48), reason: label);
    }
    final link = tester.getCenter(find.text('Send again'));
    await tester.tapAt(link + const Offset(0, 21));
    await tester.tapAt(link - const Offset(0, 21));
    expect(auth.calls, ['resend', 'resend']);
    h.dispose();
  });

  testWidgets("a field says what it is once it has something in it", (
    tester,
  ) async {
    _small(tester, text: 1);
    final h = tester.ensureSemantics();
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    _go(tester, '/new-message');
    await _settle(tester);
    await tester.enterText(find.byType(TextField).last, 'See you at 3');
    await tester.pump();
    expect(find.bySemanticsLabel(RegExp('^Text message')), findsOneWidget);
    h.dispose();
  });

  testWidgets('the update banner at 200%: its buttons go under the words', (
    tester,
  ) async {
    _small(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [updateBannerProvider.overrideWith(_Shown.new)],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: Column(children: [UpdateBanner()])),
        ),
      ),
    );
    await _settle(tester);
    expect(find.byType(UpdateBanner), findsOneWidget);
    final words = tester.getRect(
      find.text('A new version of the app is ready.'),
    );
    final update = tester.getRect(find.text('Update'));
    expect(update.top, greaterThanOrEqualTo(words.bottom));
    expect(words.width, greaterThan(200));
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 568), _phone]) {
    final at = '${size.width.toInt()} x ${size.height.toInt()}';

    testWidgets('$at at 200%: no heading breaks inside a word', (tester) async {
      _small(tester, size: size);
      await tester.pumpWidget(await appUnderTest());
      await _settle(tester);
      _go(tester, '/new-message');
      await _settle(tester);
      _wholeWords(tester, 'New message');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        await appUnderTest(updateRequired: configWithMinimum('1.0.2')),
      );
      await _settle(tester);
      _wholeWords(tester, 'Update to keep calling');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Do not disturb and office hours: each choice is read once', (
    tester,
  ) async {
    _small(tester, text: 1);
    final h = tester.ensureSemantics();
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    await _tab(tester, 'Me');
    for (final (open, choice) in [
      ('Do not disturb', 'For 1 hour'),
      ('Change', 'Follow the schedule'),
    ]) {
      await tester.ensureVisible(find.text(open).first);
      await _settle(tester);
      await tester.tap(find.text(open).first);
      await _settle(tester);
      expect(tester.getSemantics(find.text(choice)).label, choice);
      await tester.tapAt(const Offset(180, 30));
      await _settle(tester);
    }
    h.dispose();
  });

  for (final theme in [ThemePreference.light, ThemePreference.dark]) {
    testWidgets('the picked status and caller ID can be read (${theme.name})', (
      tester,
    ) async {
      _small(tester, text: 1);
      await tester.pumpWidget(await appUnderTest(theme: theme));
      await _settle(tester);
      for (final chip in ['^Status', '^Calls show']) {
        await tester.tap(find.bySemanticsLabel('More'));
        await _settle(tester);
        await tester.tap(find.bySemanticsLabel(RegExp(chip)).first);
        await _settle(tester);
        final words = find.descendant(
          of: find.byWidgetPredicate((w) => w is ListTile && w.selected),
          matching: find.byType(RichText),
        );
        final sheet = find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Material),
        );
        expect(
          _contrast(
            tester.widget<RichText>(words.first).text.style!.color!,
            tester.widget<Material>(sheet.first).color!,
          ),
          greaterThanOrEqualTo(4.5),
          reason: chip,
        );
        await tester.tapAt(const Offset(180, 30));
        await _settle(tester);
      }
    });
  }

  // The phone on its side, where the least room is.
  for (final text in [1.0, 2.0]) {
    testWidgets('640 x 360 at ${(text * 100).toInt()}%: the status and audio '
        'sheets show their last line', (tester) async {
      _small(tester, text: text, size: const Size(640, 360));
      await tester.pumpWidget(await appUnderTest());
      await _settle(tester);
      final context = tester.element(find.byType(KeypadScreen));
      final ref = tester.element(find.byType(KeypadScreen)) as WidgetRef;
      for (final (open, last) in <(void Function(), String)>[
        (
          () => showStatusSheet(context, ref, StatusStatus.available),
          'Your desk phone shows the same status.',
        ),
        (
          () => showAudioRouteSheet(
            context,
            ref,
            AudioRoute.values.toSet(),
            AudioRoute.earpiece,
          ),
          'Car',
        ),
      ]) {
        open();
        await _settle(tester);
        expect(tester.takeException(), isNull, reason: last);
        await tester.ensureVisible(find.text(last));
        await _settle(tester);
        expect(find.text(last).hitTestable(), findsOneWidget);
        Navigator.of(context, rootNavigator: true).pop();
        await _settle(tester);
      }
    });
  }

  testWidgets('the title of every dialog is a heading', (tester) async {
    _small(tester, text: 1);
    final h = tester.ensureSemantics();
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    _go(tester, '/me/devices');
    await _settle(tester);
    await tester.tap(find.text('Sign out').first);
    await _settle(tester);
    expect(
      tester
          .getSemantics(find.textContaining(RegExp(r'^Sign out .*\?$')))
          .flagsCollection
          .isHeader,
      isTrue,
    );
    h.dispose();
  });
}

class _Shown extends UpdateBannerNotifier {
  @override
  bool build() => true;
}
