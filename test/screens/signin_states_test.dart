// Sign-in states the screen tests leave out, against a ScriptedAuth (no
// network): a refused "Ask my admin", a refused "Send again", Back from
// the code, the QR scanner's three outcomes, and the update banner.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/flutter_zxing.dart' show Code, ReaderWidget;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/links.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/phone.dart';
import 'package:voiceplatform_app/screens/signin/code_screen.dart';
import 'package:voiceplatform_app/screens/signin/qr_screen.dart';
import 'package:voiceplatform_app/screens/signin/sign_in_screen.dart';
import 'package:voiceplatform_app/screens/signin/update_screen.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _t0 = DateTime.utc(2026, 12, 23, 10, 0, 0);

Future<void> _toCode(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField), 'ava@democo.example');
  await tester.tap(find.text('Email me a sign-in link'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

/// What the camera would hand the scanner.
Future<void> _scan(WidgetTester tester, String text) async {
  final reader = tester.widget<ReaderWidget>(find.byType(ReaderWidget));
  reader.onScan!(Code(text: text, isValid: true));
  await tester.pump();
  await tester.pump();
}

void main() {
  group('qrSignInToken', () {
    test('only vpapp://signin/<token>, trimmed', () {
      expect(qrSignInToken('vpapp://signin/tok-1'), 'tok-1');
      expect(qrSignInToken('  vpapp://signin/tok-1/  '), 'tok-1');
      expect(qrSignInToken('vpapp://signin/'), isNull);
      expect(qrSignInToken('vpapp://signin/a/b'), isNull);
      expect(qrSignInToken('vpapp://other/tok-1'), isNull);
      expect(qrSignInToken('https://signin/tok-1'), isNull);
      expect(qrSignInToken(''), isNull);
    });

    test('the email link has exactly four parts and https', () {
      final link = parseSignInLink(
        Uri.parse('https://portal.test.example/app/signin/r1/t1'),
      );
      expect(link, isA<EmailSignInLink>());
      final email = link! as EmailSignInLink;
      expect(email.requestId, 'r1');
      expect(email.linkToken, 't1');
      expect(
        parseSignInLink(
          Uri.parse('http://portal.test.example/app/signin/r1/t1'),
        ),
        isNull,
      );
      expect(
        parseSignInLink(Uri.parse('https://portal.test.example/app/signin/r1')),
        isNull,
      );
      expect(parseSignInLink(Uri.parse('vpapp://signin/t1')), isNull);
    });
  });

  group('AppBasic', () {
    testWidgets("a refused Ask my admin shows the server's words and no "
        'thanks', (tester) async {
      usePhone(tester);
      final auth = ScriptedAuth(
        const LicenceRefused(warehouseRefusal),
        script: (call, _) => throw const SignInFailure(
          'Your admin has already been asked today.',
        ),
      );
      await tester.pumpWidget(await appUnderTest(authController: auth));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask my admin to upgrade'));
      await tester.pumpAndSettle();
      expect(auth.calls, ['askAdminToUpgrade']);
      expect(
        find.text('Your admin has already been asked today.'),
        findsOneWidget,
      );
      expect(find.textContaining("We've asked your admin"), findsNothing);
    });
  });

  group('AppCode', () {
    testWidgets("a refused Send again shows the server's words", (
      tester,
    ) async {
      usePhone(tester);
      var now = _t0;
      final auth = ScriptedAuth(
        const NotSignedIn(),
        script: (call, _) {
          if (call == 'resend') {
            throw const SignInFailure('Too many emails. Try again later.');
          }
        },
      );
      await tester.pumpWidget(
        await appUnderTest(authController: auth, clock: () => now),
      );
      await tester.pumpAndSettle();
      await _toCode(tester);
      now = _t0.add(const Duration(seconds: 61));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Send again'));
      await tester.pump();
      await tester.pump();
      expect(auth.calls.last, 'resend');
      expect(find.text('Too many emails. Try again later.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Back goes to AppSignIn with nothing sent', (tester) async {
      usePhone(tester);
      final auth = ScriptedAuth(const NotSignedIn());
      await tester.pumpWidget(
        await appUnderTest(authController: auth, clock: () => _t0),
      );
      await tester.pumpAndSettle();
      await _toCode(tester);
      expect(find.byType(CodeScreen), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(CodeScreen), findsNothing);
      expect(find.byType(SignInScreen), findsOneWidget);
      expect(auth.calls, ['requestEmail']);
    });
  });

  group('QR sign-in', () {
    Future<ScriptedAuth> openScanner(
      WidgetTester tester, {
      Object? failure,
    }) async {
      usePhone(tester);
      final auth = ScriptedAuth(
        const NotSignedIn(),
        script: (call, _) {
          if (call == 'completeWithQr' && failure != null) throw failure;
        },
      );
      await tester.pumpWidget(await appUnderTest(authController: auth));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scan the QR code instead'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(QrScreen), findsOneWidget);
      expect(find.text('Scan the QR code'), findsOneWidget);
      expect(
        find.text(
          'In the portal, open "Sign in the VoicePlatform app" and point the '
          'camera at the code.',
        ),
        findsOneWidget,
      );
      return auth;
    }

    testWidgets('a code that is not ours says so and signs nothing in', (
      tester,
    ) async {
      final auth = await openScanner(tester);
      await _scan(tester, 'https://example.com/menu');
      expect(
        find.text("That isn't a VoicePlatform sign-in code."),
        findsOneWidget,
      );
      expect(auth.calls, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a sign-in code completes with its token', (tester) async {
      final auth = await openScanner(tester);
      await _scan(tester, 'vpapp://signin/qr-token-1');
      expect(auth.calls, ['completeWithQr']);
      expect(
        find.text("That isn't a VoicePlatform sign-in code."),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets("a refused code shows the server's words", (tester) async {
      final auth = await openScanner(
        tester,
        failure: const SignInFailure('This code has expired. Make a new one.'),
      );
      await _scan(tester, 'vpapp://signin/qr-token-2');
      expect(auth.calls, ['completeWithQr']);
      expect(
        find.text('This code has expired. Make a new one.'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('UpdateBanner', () {
    Future<(FakePhone, SharedPreferences)> banner(WidgetTester tester) async {
      usePhone(tester);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final phone = FakePhone();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            clockProvider.overrideWithValue(() => _t0),
            phoneLauncherProvider.overrideWithValue(phone),
            apiConfigProvider.overrideWithValue(
              const ApiConfig(
                baseUrl: 'https://api.test.example/app/v1',
                platform: 'android',
                appVersion: '1.0.0',
              ),
            ),
            appConfigProvider.overrideWith(
              () => NoConfigCheck(
                configWithMinimum('0.9.0', recommended: '1.0.5'),
              ),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(body: UpdateBanner()),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('A new version of the app is ready.'), findsOneWidget);
      return (phone, prefs);
    }

    testWidgets('Update opens the store and hides it for today', (
      tester,
    ) async {
      final (phone, prefs) = await banner(tester);
      await tester.tap(find.text('Update'));
      await tester.pump();
      expect(phone.opened, [
        'https://play.google.com/store/apps/details?id=au.com.voiceplatform.app',
      ]);
      expect(find.text('A new version of the app is ready.'), findsNothing);
      expect(prefs.getString(UpdateBannerNotifier.storageKey), isNotNull);
    });

    testWidgets('Not now hides it for today without the store', (tester) async {
      final (phone, prefs) = await banner(tester);
      await tester.tap(find.text('Not now'));
      await tester.pump();
      expect(phone.opened, isEmpty);
      expect(find.text('A new version of the app is ready.'), findsNothing);
      expect(prefs.getString(UpdateBannerNotifier.storageKey), '2026-12-23');
    });
  });
}
