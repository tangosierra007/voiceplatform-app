// Every phone artboard again, in dark. The other suites take them in light.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../test/support/call_fakes.dart';
import '../tool/mock_server/fixtures.dart';
import 'support/real_app.dart';

const _dark = ThemePreference.dark;

void main() {
  handsetTest('1', 'Dark: sign-in and code', (app) async {
    await app.start(signedIn: false, theme: _dark);
    await app.see(find.text('Sign in with your work email'));
    await app.enter(SignInFixtures.advancedEmail);
    await app.shot('AppSignIn');
    await app.tapText('Email me a sign-in link');
    await app.see(find.text('Check your email'));
    await app.enter('4819');
    await app.shot('AppCode');
  });

  handsetTest('1', 'Dark: Basic', (app) async {
    await app.start(
      refreshToken: SignInFixtures.basicRefreshToken,
      theme: _dark,
    );
    await app.see(
      find.text(
        defaultTargetPlatform == TargetPlatform.iOS
            ? "This app isn't available on your extension"
            : 'This app needs an Advanced licence',
      ),
    );
    await app.shot('AppBasic');
  });

  handsetTest('1', 'Dark: update', (app) async {
    await app.start(minimumVersion: '1.0.2', theme: _dark);
    await app.see(find.text('Update to keep calling'));
    await app.shot('AppUpdate');
  });

  handsetTest('1', 'Dark: signed out', (app) async {
    await app.start(
      refreshToken: SignInFixtures.revokedRefreshToken,
      theme: _dark,
    );
    await app.see(find.textContaining('Priya Shah, your admin'));
    await app.shot('AppSignedOut');
  });

  handsetTest('1', 'Dark: the five tabs', (app) async {
    await app.start(theme: _dark);
    await app.dial('0491570737');
    await app.see(find.text('Jordan Price, Harbour Cafe'));
    await app.shot('AppKeypad');
    await app.tab('Recents');
    await app.see(find.text('Westgate Supplies'));
    await app.shot('AppRecents');
    await app.tapText('Voicemail 2');
    await app.see(find.text('Sales 1'));
    await app.tapLabel('Play');
    await app.see(find.text('Voicemail 1'));
    await app.shot('AppVoicemail');
    await app.tab('Contacts');
    await app.see(find.text('Mia Rossi'));
    await app.shot('AppContacts');
    await app.tab('Messages');
    await app.see(find.text('Olivia Chen'));
    await app.shot('AppMessages');
    await app.tab('Me');
    await app.see(find.text('Office hours'));
    await app.shot('AppMe');
    await app.tab('Messages');
    await app.tapText('Olivia Chen');
    await app.see(find.text('Texting Sales mobile'));
    await app.shot('AppThread');
  });

  handsetTest('1', "Dark: a colleague's page", (app) async {
    await app.start(theme: _dark);
    await app.tab('Contacts');
    await app.tapText('Priya Shah');
    await app.see(find.textContaining('302'));
    await app.shot('AppContactDetail');
  });

  handsetTest('1', 'Dark: calls', (app) async {
    await app.start(theme: _dark);
    final ringing = app.ringAsArtboard();
    await app.see(find.text('INCOMING · SALES GROUP'));
    await app.shot('AppIncoming');
    app.engine.remoteHangup(ringing);
    await app.gone(find.text('INCOMING · SALES GROUP'));
    await app.settle();
    await app.answerJordan();
    await app.shot('AppInCall');
    await app.tapLabel('Transfer');
    await app.tapLabel(RegExp('^Mia Rossi'));
    await app.shot('AppTransfer');
  });

  handsetTest('1', 'Dark: microphone refused', (app) async {
    await app.start(
      mic: FakeMic(granted: false, grantOnRequest: false),
      theme: _dark,
    );
    await app.dial('0491570737');
    await app.tapLabel('Call');
    await app.see(find.text('Let the app use the microphone'));
    await app.shot('AppMicrophone');
  });

  handsetTest('1', 'Dark: offline', (app) async {
    await app.start(theme: _dark);
    app.engine.simulateNetworkLost();
    await app.see(app.label('Call, unavailable while offline'));
    await app.shot('AppOffline');
  });

  handsetTest('1', 'Dark: emergency', (app) async {
    await app.start(theme: _dark);
    await app.dial('000');
    await app.tapLabel('Call');
    await app.see(find.text('Call 000 now'));
    await app.shot('AppEmergency');
    await app.tapText('Cancel');
    expect(app.launcher.dialled, isEmpty);
    expect(app.engine.asked, isEmpty);
  });
}
