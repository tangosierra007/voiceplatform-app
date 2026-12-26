// Getting in, and being kept out: the code, Basic, the minimum version, a
// revoked phone and no network.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';

import '../tool/mock_server/fixtures.dart';
import 'support/real_app.dart';

Future<void> _askForCode(RealApp app, String email) async {
  await app.start(signedIn: false);
  await app.see(find.text('Sign in with your work email'));
  await app.enter(email);
  await app.tapText('Email me a sign-in link');
  await app.see(find.text('Check your email'));
}

// An iPhone says nothing about licences or upgrades (test/ios/wording_test.dart),
// and doesn't open the mock's link, which isn't Apple's.
bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;

void main() {
  handsetTest('2', 'Sign in by code, after a wrong one', (app) async {
    await app.start(signedIn: false);
    await app.see(find.text('Sign in with your work email'));
    await app.enter(SignInFixtures.advancedEmail);
    await app.shot('AppSignIn');
    await app.tapText('Email me a sign-in link');
    await app.see(find.text('Check your email'));
    await app.enter('4819');
    await app.shot('AppCode');
    await app.enter('481907');
    await app.see(find.text("That code isn't right. 4 tries left."));
    await app.shot('AppCode', 'wrong-code');
    await app.enter(SignInFixtures.code);
    await app.see(find.byType(KeypadScreen));
    expect(app.read(authProvider), isA<SignedIn>());
    expect(app.store.session, isNotNull);
    await app.until(() => app.engine.registeredAs != null, 'the engine');
  });

  handsetTest('3', 'Basic is refused, and the admin can be asked', (app) async {
    await _askForCode(app, SignInFixtures.basicEmail);
    await app.enter(SignInFixtures.code);
    await app.see(
      find.text(
        _ios
            ? "This app isn't available on your extension"
            : 'This app needs an Advanced licence',
      ),
    );
    expect(find.textContaining('204'), findsOneWidget);
    await app.shot('AppBasic');
    await app.tapText(_ios ? 'Contact my admin' : 'Ask my admin to upgrade');
    await app.see(
      find.textContaining(
        _ios ? "We've contacted your admin" : "We've asked your admin",
      ),
    );
    await app.shot('AppBasic', 'asked');
    expect(app.store.session, isNull, reason: 'nothing kept');
    expect(app.engine.registeredAs, isNull);
    await app.tapText('Use a different email');
    await app.see(find.text('Sign in with your work email'));
  });

  handsetTest('11', 'Below the minimum version only Update opens', (app) async {
    await app.start(minimumVersion: '1.0.2');
    await app.see(find.text('Update to keep calling'));
    await app.shot('AppUpdate');
    await app.tapText('Update now');
    if (_ios) {
      await app.see(find.textContaining('TestFlight or the App Store'));
      expect(app.launcher.opened, isEmpty);
    } else {
      expect(app.launcher.opened, hasLength(1));
      expect(Uri.parse(app.launcher.opened.single).scheme, 'https');
    }
    expect(app.launcher.dialled, isEmpty);
    expect(app.engine.registeredAs, isNull);
  });

  handsetTest('10', 'Signed out from the portal, found on opening', (
    app,
  ) async {
    await app.start(refreshToken: SignInFixtures.revokedRefreshToken);
    await app.see(find.textContaining('Priya Shah, your admin'));
    await app.shot('AppSignedOut');
    expect(app.store.session, isNull, reason: 'the session is forgotten');
    expect(app.engine.registeredAs, isNull);
    await app.tapText('Sign in again');
    await app.see(find.text('Sign in with your work email'));
  });

  handsetTest('1', 'No internet: calls are off and 000 is explained', (
    app,
  ) async {
    await app.start();
    app.engine.simulateNetworkLost();
    await app.see(
      find.textContaining('No internet on this phone', findRichText: true),
    );
    expect(app.label('Call, unavailable while offline'), findsOneWidget);
    expect(find.textContaining('For 000, use your phone'), findsOneWidget);
    await app.shot('AppOffline');
  });
}
