// Where the tabs differed from the artboards (22 Dec 2026): Me's icons, the
// titles' height from tab to tab, and "All" in its pill.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:voiceplatform_app/widgets/vp_icons.dart';
import 'package:voiceplatform_app/widgets/vp_list.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _now = DateTime.utc(2026, 10, 27, 4, 40);

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

Future<void> _open(WidgetTester t, String tab) async {
  await t.tap(
    find.descendant(of: find.byType(VpTabBar), matching: find.text(tab)),
  );
  await _settle(t);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets("Me's rows have AppMe's icons", (tester) async {
    usePhone(tester);
    await tester.pumpWidget(await appUnderTest(clock: () => _now));
    await _settle(tester);
    await _open(tester, 'Me');
    for (final (title, icon) in [
      ("When I don't answer", VpIcon.forward),
      ('Office hours', VpIcon.clock),
      ('Recordings', VpIcon.mic),
      ('Signed-in devices', VpIcon.mobile),
      ('Send call logs to support', VpIcon.document),
    ]) {
      final icons = tester.widgetList<VpSvgIcon>(
        find.descendant(
          of: find.ancestor(of: find.text(title), matching: find.byType(VpRow)),
          matching: find.byType(VpSvgIcon),
        ),
      );
      expect(icons.first.icon, icon, reason: title);
    }
  });

  testWidgets('the title stays put from tab to tab', (tester) async {
    usePhone(tester);
    await tester.pumpWidget(await appUnderTest(clock: () => _now));
    await _settle(tester);
    final tops = <String, double>{};
    for (final tab in ['Recents', 'Contacts', 'Messages']) {
      await _open(tester, tab);
      tops[tab] = tester
          .getRect(
            find.descendant(
              of: find.byType(VpPageTitle),
              matching: find.text(tab),
            ),
          )
          .top;
    }
    expect(tops['Contacts'], tops['Recents']);
    expect(tops['Contacts'], tops['Messages']);
  });

  testWidgets('All sits in the middle of its pill', (tester) async {
    usePhone(tester);
    await tester.pumpWidget(await appUnderTest(clock: () => _now));
    await _settle(tester);
    await _open(tester, 'Recents');
    final text = find.text('All');
    final pill = tester.getRect(
      find.ancestor(of: text, matching: find.byType(InkWell)).first,
    );
    // The letters themselves: the text's box fills the pill either way.
    final glyphs = tester
        .renderObject<RenderParagraph>(
          find.descendant(of: text, matching: find.byType(RichText)),
        )
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 3),
        )
        .single;
    final middle = tester.getRect(text).left + (glyphs.left + glyphs.right) / 2;
    expect(middle, closeTo(pill.center.dx, 0.5));
  });
}
