// iPhone wording: the emergency sheet, the keypad, the Basic screen, Messages
// and the wide call panel. Android's own is checked beside it. No test opens
// a tel: link: the launcher is a fake.
import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/screens/calls/call_details_panel.dart';
import 'package:voiceplatform_app/screens/messages/messages_screen.dart';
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

/// Shown on iPhone only ([ios]) or on Android only.
void _expectOn({required bool ios, required Finder what}) =>
    expect(what, _ios == ios ? findsOneWidget : findsNothing);

/// Words that sell, or name what is sold.
final _selling = find.textContaining(
  RegExp(
    r'upgrade|licence|Advanced|\bBasic\b|charged|\bplans?\b|\bprice|subscri|\bbuy\b',
    caseSensitive: false,
  ),
);

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the wide keypad promises no dialler', (tester) async {
    usePhone(tester);
    tester.view.physicalSize = const Size(1024, 1366) * 2;
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    _expectOn(
      ios: true,
      what: find.text("For 000, 112 or 106, use your phone's own dialler."),
    );
    _expectOn(
      ios: false,
      what: find.text("For 000, 112 or 106 the phone's own dialler opens."),
    );
  }, variant: _both);

  testWidgets('emergency sheet, from the keypad', (tester) async {
    usePhone(tester);
    final phone = FakePhone();
    await tester.pumpWidget(await appUnderTest(phone: phone));
    await _settle(tester);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.bySemanticsLabel(RegExp('^0, hold')));
      await tester.pump();
    }
    await tester.tap(find.bySemanticsLabel('Call'));
    await _settle(tester);
    final hint = find.text('When your iPhone asks, tap Call.');
    _expectOn(ios: true, what: hint);
    final button = find.text('Call 000 now');
    if (_ios) {
      // Right above the button, which is above Cancel.
      expect(tester.getRect(hint).bottom, lessThan(tester.getRect(button).top));
    }
    expect(
      tester.getRect(button).bottom,
      lessThan(tester.getRect(find.text('Cancel')).top),
    );
    await tester.tap(button);
    await _settle(tester);
    expect(phone.dialled, ['000']);
  }, variant: _both);

  testWidgets('no dialler: no hint to tap Call either', (tester) async {
    usePhone(tester);
    await tester.pumpWidget(
      await appUnderTest(phone: FakePhone(hasDialler: false)),
    );
    await _settle(tester);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.bySemanticsLabel(RegExp('^0, hold')));
      await tester.pump();
    }
    await tester.tap(find.bySemanticsLabel('Call'));
    await _settle(tester);
    expect(
      find.textContaining("This device can't make emergency calls"),
      findsOneWidget,
    );
    expect(find.textContaining('tap Call'), findsNothing);
    expect(find.text('Call 000 now'), findsNothing);
  }, variant: _both);

  testWidgets('Basic: nothing about licences, prices or upgrades on iPhone', (
    tester,
  ) async {
    usePhone(tester);
    final auth = ScriptedAuth(const LicenceRefused(warehouseRefusal));
    await tester.pumpWidget(await appUnderTest(authController: auth));
    await tester.pumpAndSettle();
    expect(_selling, _ios ? findsNothing : findsWidgets);
    _expectOn(
      ios: true,
      what: find.text("This app isn't available on your extension"),
    );
    _expectOn(
      ios: true,
      what: find.text(
        'Your admin looks after extension 204 Warehouse and can tell you '
        'more.',
      ),
    );
    await tester.tap(
      find.text(_ios ? 'Contact my admin' : 'Ask my admin to upgrade'),
    );
    await tester.pumpAndSettle();
    expect(auth.calls, ['askAdminToUpgrade']);
    expect(
      find.text(
        "We've ${_ios ? 'contacted' : 'asked'} your admin. They'll get a "
        'notification and an email.',
      ),
      findsOneWidget,
    );
    expect(_selling, _ios ? findsNothing : findsWidgets);
  }, variant: _both);

  // App Review 3.1.1 and 3.1.3(f): nothing on an iPhone may name a plan, or
  // send people to buy one outside the app.
  testWidgets('sign-in: who sets up the account, and no licence, on iPhone', (
    tester,
  ) async {
    usePhone(tester);
    await tester.pumpWidget(await appUnderTest(auth: const NotSignedIn()));
    await tester.pumpAndSettle();
    expect(_selling, _ios ? findsNothing : findsOneWidget);
    _expectOn(
      ios: true,
      what: find.text(
        "Your organisation sets up your account. If you don't have one, ask "
        'your administrator at work.',
      ),
    );
  }, variant: _both);

  testWidgets('Me names no plan on iPhone', (tester) async {
    usePhone(tester);
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    await tester.tap(
      find.descendant(of: find.byType(VpTabBar), matching: find.text('Me')),
    );
    await _settle(tester);
    _expectOn(ios: false, what: find.text('202 · Demo Co · Advanced'));
    _expectOn(ios: true, what: find.text('202 · Demo Co'));
  }, variant: _both);

  for (final wide in [false, true]) {
    testWidgets('Messages: WhatsApp card on Android only (wide $wide)', (
      tester,
    ) async {
      usePhone(tester);
      if (wide) tester.view.physicalSize = const Size(1024, 1366) * 2;
      await tester.pumpWidget(await appUnderTest());
      await _settle(tester);
      await tester.tap(
        wide
            ? find.text('Messages').first
            : find.descendant(
                of: find.byType(VpTabBar),
                matching: find.text('Messages'),
              ),
      );
      await _settle(tester);
      expect(find.byType(MessagesScreen), findsOneWidget);
      expect(find.text('Olivia Chen'), findsWidgets);
      _expectOn(
        ios: false,
        what: find.textContaining('WhatsApp', findRichText: true),
      );
    }, variant: _both);
  }

  testWidgets('wide call panel: folding is for Android', (tester) async {
    usePhone(tester);
    tester.view.physicalSize = const Size(1024, 1366) * 2;
    final e = FakeCallEngine(
      outgoing: OutgoingScript.manual,
      registerAfter: Duration.zero,
    );
    await e.start();
    await e.register(
      const SipAccount(
        authUsername: 'mock-202',
        password: 'test-password',
        domain: 'sip.demo-co.example',
        outboundProxy: 'sip:sip.voiceplatform.example:5061;transport=tls',
        displayName: 'Ava Nguyen',
        expiresSeconds: 600,
        instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
      ),
    );
    await tester.pumpWidget(await appUnderTest(engine: e));
    await _settle(tester);
    await tester.runAsync(
      () async => e.simulateIncoming(remoteNumber: '+61491570737'),
    );
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    expect(find.byType(CallDetailsPanel), findsOneWidget);
    _expectOn(ios: false, what: find.textContaining('Fold the phone'));
    // Android says what is still to come. On an iPhone those rows aren't there.
    expect(find.text('Not shown yet'), _ios ? findsNothing : findsNWidgets(2));
    expect(find.text('Calls this month'), _ios ? findsNothing : findsOneWidget);
    _expectOn(ios: false, what: find.text('Call quality'));
    await tester.pumpWidget(const SizedBox());
    await e.dispose();
  }, variant: _both);
}
