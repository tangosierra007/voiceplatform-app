// iPhone: the privacy policy is one tap away before sign-in (App Review
// 5.1.1(i)). Android's sign-in stays as its artboard.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/widgets/privacy_link.dart';

import 'package:voiceplatform_app/screens/me/me_screen.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

void main() {
  setUpAll(loadAppFonts);

  Future<FakePhone> signIn(WidgetTester tester) async {
    usePhone(tester);
    final phone = FakePhone();
    await tester.pumpWidget(
      await appUnderTest(auth: const NotSignedIn(), phone: phone),
    );
    await tester.pumpAndSettle();
    return phone;
  }

  testWidgets('iPhone: sign-in opens the policy in the browser', (
    tester,
  ) async {
    final phone = await signIn(tester);
    final link = find.text('Privacy policy');
    await tester.ensureVisible(link);
    await tester.tap(link);
    expect(phone.opened, [privacyPolicyUrl]);
    expect(phone.dialled, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Android: no link', (tester) async {
    await signIn(tester);
    expect(find.text('Privacy policy'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  Future<FakePhone> openMe(WidgetTester tester) async {
    usePhone(tester);
    final phone = FakePhone();
    await tester.pumpWidget(await appUnderTest(phone: phone));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(VpTabBar), matching: find.text('Me')),
    );
    await tester.pumpAndSettle();
    // To the end of the list, where the version and the licences are.
    await tester.scrollUntilVisible(
      find.text('Open source licences'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(MeScreen),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          )
          .first,
    );
    await tester.pumpAndSettle();
    return phone;
  }

  testWidgets('iPhone: Me opens the policy in the browser', (tester) async {
    final phone = await openMe(tester);
    final link = find.text('Privacy policy');
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    await tester.tap(link);
    expect(phone.opened, [privacyPolicyUrl]);
    expect(phone.dialled, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Android: no link in Me', (tester) async {
    await openMe(tester);
    expect(find.text('Privacy policy'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  test('the address is the one both listings give', () {
    for (final f in ['docs/store/listing.md', 'docs/store/ios/listing.md']) {
      expect(File(f).readAsStringSync(), contains(privacyPolicyUrl), reason: f);
    }
  });
}
