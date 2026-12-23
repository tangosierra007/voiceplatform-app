// The "Let calls show on your locked screen" sheet (Android 14 and later,
// full-screen notifications off; lib/shell/full_screen_sheet.dart): its words,
// its two buttons, and closing by itself once access is allowed. Tests only.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/phone_extras.dart';
import 'package:voiceplatform_app/shell/full_screen_sheet.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/widgets/vp_controls.dart';

import '../support/call_fakes.dart';

const _title = 'Let calls show on your locked screen';
const _why =
    'Without this, a call to a locked phone shows only as a notification, '
    'and you can miss it.';
const _open = 'Open settings';
const _notNow = 'Not now';

void main() {
  late FakeExtras extras;
  late StreamController<void> resumes;

  setUp(() {
    extras = FakeExtras()..fullScreenAllowed = false;
    resumes = StreamController<void>.broadcast();
  });
  tearDown(() => resumes.close());

  // A page that opens the sheet the way the tabs do (app_shell.dart).
  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          phoneExtrasProvider.overrideWithValue(extras),
          appResumesProvider.overrideWithValue(resumes.stream),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showFullScreenSheet(context),
                  child: const Text('host'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('host'));
    await tester.pumpAndSettle();
  }

  testWidgets('shows its title as a heading, the reason and two buttons', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await open(tester);
      expect(find.text(_title), findsOneWidget);
      expect(
        tester.getSemantics(find.text(_title)),
        containsSemantics(isHeader: true),
      );
      expect(find.text(_why), findsOneWidget);
      expect(find.widgetWithText(VpButton, _open), findsOneWidget);
      expect(find.widgetWithText(VpButton, _notNow), findsOneWidget);
      expect(find.byType(VpButton), findsNWidgets(2));
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('Open settings asks for the phone\'s page and stays open', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text(_open));
    await tester.pumpAndSettle();
    expect(extras.fullScreenSettingsOpened, 1);
    expect(extras.batterySettingsOpened, 0);
    expect(find.text(_title), findsOneWidget);
  });

  testWidgets('Not now closes it and opens nothing', (tester) async {
    await open(tester);
    await tester.tap(find.text(_notNow));
    await tester.pumpAndSettle();
    expect(find.text(_title), findsNothing);
    expect(find.text('host'), findsOneWidget);
    expect(extras.fullScreenSettingsOpened, 0);
  });

  testWidgets('stays open while access is still off', (tester) async {
    await open(tester);
    // The first check answered "off": that change alone doesn't close it.
    expect(extras.fullScreenChecks, 1);
    expect(find.text(_title), findsOneWidget);
    // Back from Settings with it still off.
    resumes.add(null);
    await tester.pumpAndSettle();
    expect(extras.fullScreenChecks, 2);
    expect(find.text(_title), findsOneWidget);
  });

  testWidgets('closes by itself once access is allowed', (tester) async {
    await open(tester);
    expect(find.text(_title), findsOneWidget);
    // Back from Settings with it on (fullScreenAccessProvider turns true).
    extras.fullScreenAllowed = true;
    resumes.add(null);
    await tester.pumpAndSettle();
    expect(find.text(_title), findsNothing);
    expect(find.text('host'), findsOneWidget);
    expect(extras.fullScreenSettingsOpened, 0);
  });
}
