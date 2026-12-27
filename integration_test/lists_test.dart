// Recents, voicemail, contacts and messages.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/directory.dart';

import '../test/support/call_fakes.dart';
import 'support/real_app.dart';

void main() {
  handsetTest('1', 'Recents: filters, details and calling back', (app) async {
    await app.start();
    await app.tab('Recents');
    await app.see(find.text('Westgate Supplies'));
    await app.shot('AppRecents');
    await app.tapText('Missed 2');
    await app.gone(find.text('Jordan Price'));
    expect(find.text('Private'), findsOneWidget);
    await app.tapText('Mine only');
    await app.see(find.text('Priya Shah'));
    await app.tapText('All');
    await app.tapLabel('Details for Westgate Supplies');
    await app.see(find.text('Recent calls with Westgate Supplies'));
    await app.shot('AppRecents', 'details');
    await app.tapLabel('Back to Recents');
    await app.tapLabel(RegExp('^Call back Jordan Price'));
    await app.see(app.label('Hang up'));
    expect(app.engine.asked.single.number, '+61491570737');
  });

  handsetTest('8', 'Voicemail: play, heard, delete', (app) async {
    await app.start();
    await app.tab('Recents');
    await app.tapText('Voicemail 2');
    await app.see(find.text('Sales 1'));
    await app.tapLabel('Play');
    await app.until(() => app.player.state.playing, 'the player');
    expect(app.player.opened.single.$1.path, contains('/media/'));
    // Heard at the server too: the count comes back lower.
    await app.see(find.text('Voicemail 1'));
    await app.gone(find.text('Sales 1'));
    await app.shot('AppVoicemail');
    await app.tapLabel('Pause');
    expect(app.player.state.playing, isFalse);
    await app.tapLabel('Delete');
    await app.see(find.text('Delete this voicemail?'));
    await app.shot('AppVoicemail', 'delete');
    await app.tap(find.widgetWithText(TextButton, 'Delete'));
    await app.gone(find.text('Westgate Supplies'));
  });

  handsetTest('17', 'Contacts: asked once, and refusing leaves the rest', (
    app,
  ) async {
    final contacts = FixedPhoneContacts(
      const [],
      granted: false,
      grantOnRequest: false,
    );
    await app.start(contacts: contacts);
    await app.tab('Contacts');
    await app.see(find.text('Mia Rossi'));
    expect(contacts.requests, 0, reason: 'asked on Phone contacts only');
    await app.shot('AppContacts');
    await app.tapText('Phone contacts');
    await app.see(find.textContaining("Your phone's contacts aren't shown"));
    expect(contacts.requests, 1);
    expect(find.text('Jordan Price'), findsOneWidget, reason: 'phonebook');
    await app.shot('AppContacts', 'phone-refused');
    await app.tapText('Teams');
    await app.see(find.text('3 TEAMS'));
    await app.tapText('Phone contacts');
    expect(contacts.requests, 1, reason: 'never asked twice');
    await app.tapText('Open Settings');
    expect(app.mic.settingsOpened, 1);
    await app.tapText('Colleagues');
    await app.tapLabel('Call Mia Rossi');
    await app.see(app.label('Hang up'));
    expect(app.engine.asked.single.number, '206');
  });

  handsetTest('17', 'Contacts allowed: the name shows on a call', (app) async {
    await app.start(
      contacts: FixedPhoneContacts(const [
        PhoneContact('Sam at home', ['0491 570 110']),
      ]),
    );
    await app.tab('Contacts');
    await app.tapText('Phone contacts');
    await app.see(find.text('Sam at home'));
    app.engine.simulateIncoming(remoteNumber: '+61491570110');
    await app.see(app.label('Answer'));
    await app.see(find.text('Sam at home'));
    await app.shot('AppIncoming', 'phone-contact');
  });

  handsetTest('1', "A colleague's page", (app) async {
    await app.start();
    await app.tab('Contacts');
    await app.tapText('Priya Shah');
    await app.see(find.textContaining('302'));
    await app.shot('AppContactDetail');
  });

  handsetTest('14', 'Messages: read a thread and send a text', (app) async {
    await app.start();
    await app.tab('Messages');
    await app.see(find.text('Olivia Chen'));
    await app.shot('AppMessages');
    await app.tapText('Olivia Chen');
    await app.see(find.text('Texting Sales mobile'));
    await app.shot('AppThread');
    await app.enter('See you Thursday');
    await app.tapLabel('Send');
    // The field is empty again and the text is in the thread.
    await app.see(find.text('See you Thursday'));
    expect(
      app.tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });
}
