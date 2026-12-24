// What App Review could call hidden or unfinished (guidelines 2.5.19 and 2.1).
// Android's own is checked beside it: nothing changes there.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/diagnostics/diagnostics.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});
bool get _ios => debugDefaultTargetPlatformOverride == TargetPlatform.iOS;

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Finder _tab(String label) =>
    find.descendant(of: find.byType(VpTabBar), matching: find.text(label));

void main() {
  setUpAll(loadAppFonts);

  test('the test error: an iPhone release build has it only when it says it '
      'is internal', () {
    bool offers(
      TargetPlatform p, {
      bool release = true,
      bool internal = false,
    }) => offersTestError(platform: p, release: release, internal: internal);
    expect(offers(TargetPlatform.iOS), isFalse);
    expect(offers(TargetPlatform.iOS, internal: true), isTrue);
    expect(offers(TargetPlatform.iOS, release: false), isTrue);
    expect(offers(TargetPlatform.android), isTrue);
  });

  for (final has in [true, false]) {
    testWidgets('holding the call logs row, in ${has ? 'an internal' : 'a store'} '
        'build', (tester) async {
      usePhone(tester);
      var sent = 0;
      await tester.pumpWidget(
        await appUnderTest(
          testError: has,
          sendCallLogs: () async {
            sent++;
            return 'LOG-7F3K9Q';
          },
        ),
      );
      await _settle(tester);
      await tester.tap(_tab('Me'));
      await _settle(tester);
      final row = find.text('Send call logs to support');
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).hitTestable().first,
      );
      await tester.longPress(row);
      await _settle(tester);
      expect(
        find.text('Crash reports are off in this build.'),
        has ? findsOneWidget : findsNothing,
      );
      if (has) return;
      // The row itself still works.
      await tester.tap(row);
      await _settle(tester);
      expect(sent, greaterThan(0));
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets('a picture message: nothing "yet" on iPhone', (tester) async {
    usePhone(tester);
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    await tester.tap(_tab('Messages'));
    await _settle(tester);
    expect(
      find.text('Sent a picture message'),
      _ios ? findsOneWidget : findsNothing,
    );
    expect(
      find.textContaining('not shown yet'),
      _ios ? findsNothing : findsOneWidget,
    );
    await tester.tap(find.text('Dana Ho'));
    await _settle(tester);
    expect(
      find.text("Picture message. This app can't show pictures."),
      _ios ? findsOneWidget : findsNothing,
    );
    expect(
      find.text('Picture message (not shown yet)'),
      _ios ? findsNothing : findsOneWidget,
    );
  }, variant: _both);

  testWidgets("only the platform's own words change, never a person's", (
    tester,
  ) async {
    Thread last(String text) => Thread.fromJson({
      'id': '80000000-0000-4000-8000-000000000001',
      'lineId': '80000000-0000-4000-8000-000000000002',
      'lineLabel': 'Sales mobile',
      'number': '+61491570737',
      'lastAt': '2026-10-27T04:00:00Z',
      'lastText': text,
      'unread': 0,
    });
    String shown(String text) => lastTextShown(last(text));
    const picture = 'Sent a picture message (not shown yet)';
    expect(shown(picture), _ios ? 'Sent a picture message' : picture);
    expect(
      shown('You: $picture'),
      _ios ? 'You: Sent a picture message' : 'You: $picture',
    );
    expect(shown('The sign is (not shown yet)'), 'The sign is (not shown yet)');
    expect(shown('$picture, sorry'), '$picture, sorry');
  }, variant: _both);
}
