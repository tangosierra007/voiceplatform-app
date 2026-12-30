// The iPhone's call screen for a call that was answered and isn't here yet, and when
// it never came (IOS-75). The screen is on ink in both themes, so once each. Then the
// note over the keypad, light and dark.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/app_harness.dart';
import '../support/held_answers_channel.dart';
import '../support/phone.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets(
    'answered and not here yet, then never came',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (t) async {
      usePhone(t);
      final e = FakeCallEngine(registerAfter: Duration.zero);
      await e.start();
      final swift = FakeHeldAnswers();
      await t.pumpWidget(await appUnderTest(engine: e, held: swift.dart));
      for (final (news, name) in [
        ('waiting', 'answered_connecting'),
        ('failed', 'answered_not_connected'),
      ]) {
        await swift.say('h1', news);
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('$name.png'),
        );
      }
      await t.pumpWidget(const SizedBox());
      await e.dispose();
    },
  );

  for (final (mode, theme) in [
    ('light', ThemePreference.light),
    ('dark', ThemePreference.dark),
  ]) {
    testWidgets(
      'the note, $mode',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (t) async {
        usePhone(t);
        final e = FakeCallEngine(registerAfter: Duration.zero);
        await e.start();
        final swift = FakeHeldAnswers(before: [('h1', 'failed')]);
        await t.pumpWidget(
          await appUnderTest(engine: e, held: swift.dart, theme: theme),
        );
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        await t.pump();
        await t.pump();
        await t.pump(const Duration(milliseconds: 600));
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('answered_note_$mode.png'),
        );
        await t.pumpWidget(const SizedBox());
        await e.dispose();
      },
    );
  }
}
