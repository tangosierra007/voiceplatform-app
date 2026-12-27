// Me: status, office hours, call logs, dark mode and signing out.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/screens/me/me_screen.dart';

import 'support/real_app.dart';

void main() {
  handsetTest('9', 'Me: status and office hours', (app) async {
    await app.start();
    await app.tab('Me');
    await app.see(find.text('Office hours'));
    await app.shot('AppMe');
    await app.tapLabel('Do not disturb');
    await app.shot('AppMe', 'until-when');
    await app.tapText('For 1 hour');
    await app.see(find.textContaining('Do not disturb until'));
    await app.tapText('Change');
    await app.shot('AppMe', 'office-hours');
    await app.tapText('Closed until changed back');
    await app.see(find.text('Closed until changed back'));
    await app.tapText('Change');
    await app.tapText('Follow the schedule');
    await app.see(find.text('Following the schedule, open now'));
  });

  handsetTest('12', 'Send call logs', (app) async {
    await app.start();
    await app.answerJordan();
    await app.tapLabel('Hang up');
    await app.tab('Me');
    await app.tapText('Send call logs to support');
    await app.see(find.text('Sent. Quote LOG-7F3K9Q to support.'));
  });

  handsetTest('1', 'Dark mode from the Me switch, and signing out', (
    app,
  ) async {
    await app.start();
    await app.tab('Me');
    await app.tapText('Dark');
    await app.until(
      () =>
          Theme.of(app.tester.element(find.byType(MeScreen))).brightness ==
          Brightness.dark,
      'the dark theme',
    );
    app.wentDark();
    await app.shot('AppMe', 'dark-switch');
    await app.tapLabel('Sign out');
    await app.see(find.text('Sign out of this phone?'));
    await app.tap(find.widgetWithText(TextButton, 'Sign out'));
    await app.see(find.text('Sign in with your work email'));
    expect(app.store.session, isNull);
    await app.until(
      () => app.engine.registeredAs == null,
      'the engine to stop',
    );
  });
}
