// AppRecents' empty filters and pull to load again, and the phone's system
// Back from a call's own page. The whole app with calls in memory; nothing
// is dialled.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> _openRecents(WidgetTester t) async {
  await t.tap(
    find.descendant(of: find.byType(VpTabBar), matching: find.text('Recents')),
  );
  await _settle(t);
}

Finder _button(String label) => find.byWidgetPredicate(
  (w) =>
      w is Semantics &&
      w.properties.button == true &&
      w.properties.label == label,
);

void main() {
  testWidgets('no calls: each filter says so in its own words', (t) async {
    usePhone(t);
    // A token: with none, an empty page is no answer (B994).
    await t.pumpWidget(
      await appUnderTest(accessToken: 'tok', history: const []),
    );
    await _settle(t);
    await _openRecents(t);
    expect(find.text('No calls yet.'), findsOneWidget);
    await t.tap(find.textContaining('Missed').first);
    await _settle(t);
    expect(find.text('No missed calls.'), findsOneWidget);
    await t.ensureVisible(find.text('Mine only'));
    await t.pumpAndSettle();
    await t.tap(find.text('Mine only'));
    await _settle(t);
    expect(find.text('No calls to or from you yet.'), findsOneWidget);
  });

  testWidgets('pulling the list down loads it again', (t) async {
    usePhone(t);
    // A token: with none, an empty page is no answer (B994).
    await t.pumpWidget(
      await appUnderTest(accessToken: 'tok', history: const []),
    );
    await _settle(t);
    await _openRecents(t);
    await t.fling(find.text('No calls yet.'), const Offset(0, 400), 1500);
    await t.pumpAndSettle();
    expect(find.text('No calls yet.'), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
  });

  testWidgets("the phone's Back on a call's page returns to the list", (
    t,
  ) async {
    usePhone(t);
    await t.pumpWidget(await appUnderTest());
    await _settle(t);
    await _openRecents(t);
    await t.tap(_button('Details for Westgate Supplies'));
    await _settle(t);
    expect(find.text('Recent calls with Westgate Supplies'), findsOneWidget);
    await t.binding.handlePopRoute();
    await _settle(t);
    expect(find.text('Recent calls with Westgate Supplies'), findsNothing);
    expect(find.text('Mine only'), findsOneWidget);
  });

  testWidgets('screen readers: a row\'s Details opens the call', (t) async {
    usePhone(t);
    final h = t.ensureSemantics();
    await t.pumpWidget(await appUnderTest());
    await _settle(t);
    await _openRecents(t);
    t.semantics.tap(find.semantics.byLabel('Details for Westgate Supplies'));
    await _settle(t);
    expect(find.text('Recent calls with Westgate Supplies'), findsOneWidget);
    h.dispose();
  });
}
