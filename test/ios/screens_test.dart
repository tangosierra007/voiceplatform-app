// iPhone: Me without the Android cards, and Phone contacts with limited
// access.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/screens/contacts/contacts_screen.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _ios = TargetPlatformVariant.only(TargetPlatform.iOS);
const _note =
    'Only the contacts you picked are shown. To change them, open Settings, '
    'then Contacts.';

Finder _tab(String label) =>
    find.descendant(of: find.byType(VpTabBar), matching: find.text(label));

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('Me: no Android wording, and Face ID by name', (tester) async {
    usePhone(tester);
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    await tester.tap(_tab('Me'));
    await _settle(tester);
    expect(find.textContaining('Android'), findsNothing);
    expect(find.textContaining('battery'), findsNothing);
    expect(find.textContaining('locked screen'), findsNothing);
    final unlock = find.text('Unlock with Face ID');
    await tester.scrollUntilVisible(
      unlock,
      200,
      scrollable: find.byType(Scrollable).hitTestable().first,
    );
    expect(unlock, findsOneWidget);
  }, variant: _ios);

  Future<(FixedPhoneContacts, FakeMic)> openPhoneContacts(
    WidgetTester tester,
    List<PhoneContact> contacts, {
    bool limited = true,
  }) async {
    usePhone(tester);
    final source = FixedPhoneContacts(contacts)..limited = limited;
    final mic = FakeMic();
    await tester.pumpWidget(
      await appUnderTest(phoneSource: source, mic: mic, sharedContacts: []),
    );
    await _settle(tester);
    await tester.tap(_tab('Contacts'));
    await _settle(tester);
    await tester.tap(find.text('Phone contacts'));
    await _settle(tester);
    return (source, mic);
  }

  Future<void> leaveAndReturn(WidgetTester tester) async {
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await _settle(tester);
  }

  testWidgets('limited: the picked contacts, a note and the way to change '
      'them; the note goes once all are allowed', (tester) async {
    final (source, mic) = await openPhoneContacts(tester, const [
      PhoneContact('Kim Bell', ['0491570737']),
    ]);
    expect(find.text('Kim Bell'), findsOneWidget);
    expect(find.text(_note), findsOneWidget);
    expect(find.textContaining("aren't shown"), findsNothing);
    await tester.tap(find.text('Open Settings'));
    expect(mic.settingsOpened, 1);

    source.limited = false;
    await leaveAndReturn(tester);
    expect(find.text(_note), findsNothing);
    expect(find.text('Kim Bell'), findsOneWidget);
  }, variant: _ios);

  testWidgets('limited with nobody picked: the note, not "No contacts"', (
    tester,
  ) async {
    await openPhoneContacts(tester, const []);
    expect(find.text(_note), findsOneWidget);
    expect(find.text('No contacts on this phone.'), findsNothing);
  }, variant: _ios);

  testWidgets('full access: no note', (tester) async {
    await openPhoneContacts(tester, const [], limited: false);
    expect(find.text(_note), findsNothing);
    expect(find.text('No contacts on this phone.'), findsOneWidget);
  }, variant: _ios);

  test('limited counts as readable', () {
    expect(PhoneAccess.limited.canRead, isTrue);
    expect(PhoneAccess.granted.canRead, isTrue);
    expect(PhoneAccess.refused.canRead, isFalse);
    expect(PhoneAccess.unknown.canRead, isFalse);
  });
}
