// How the screens behave under an iPhone's own gestures: swipe back, the
// keyboard and number pad, the status bar, and VoiceOver.
import 'package:call_engine/call_engine.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/nav/routes.dart';

import '../support/phone.dart';
import 'ios_checks.dart';
import 'ios_devices.dart';
import 'ios_screens.dart';
import 'known_faults.dart';

final _ios = TargetPlatformVariant.only(TargetPlatform.iOS);

/// Runs [body] on an iPhone, with the screen called [screen] open.
void _on(
  String description,
  String screen,
  Future<void> Function(WidgetTester tester, Stage s) body, {
  IosDevice device = iPhone16Pro,
  double text = 1,
  Brightness brightness = Brightness.light,
}) => testWidgets(description, variant: _ios, (tester) async {
  final h = tester.ensureSemantics();
  useDevice(tester, device);
  useText(tester, text);
  useBrightness(tester, brightness);
  final s = Stage(tester);
  await iosScreens.firstWhere((x) => x.name == screen).open(s);
  await body(tester, s);
  await s.end();
  h.dispose();
  resetDevice(tester);
});

/// The labels VoiceOver walks through, first to last.
List<String> _spoken(WidgetTester tester) => [
  for (final n in tester.semantics.simulatedAccessibilityTraversal())
    n.getSemanticsData().label.replaceAll('\n', ' '),
];

/// Labels VoiceOver reads out by itself when they change.
List<String> _live(WidgetTester tester) => [
  for (final n in tester.semantics.simulatedAccessibilityTraversal())
    if (n.getSemanticsData().flagsCollection.isLiveRegion)
      n.getSemanticsData().label,
];

void main() {
  setUpAll(loadAppFonts);

  group('swipe back', () {
    for (final (screen, to) in [
      ('Check your email', Routes.signIn),
      ('Greeting', Routes.recents),
      ("When I don't answer", Routes.me),
      ('Recordings', Routes.me),
      ('Signed-in devices', Routes.me),
      ('Conversation', Routes.messages),
      ('New message', Routes.messages),
    ]) {
      _on('$screen goes back', screen, (tester, s) async {
        await swipeBack(tester);
        expect(s.location, to);
      });
    }

    _on('Open source licences goes back', 'Open source licences', (
      tester,
      s,
    ) async {
      expect(find.byType(LicensePage), findsOneWidget);
      await swipeBack(tester);
      expect(find.byType(LicensePage), findsNothing);
    });

    // A call's or contact's own page is drawn in the tab, not pushed.
    for (final (id, screen, back) in [
      ('', 'Call details', 'Back to Recents'),
      ('', 'Colleague', 'Back to Contacts'),
      ('', 'Phone contact', 'Back to Contacts'),
    ]) {
      _on('$screen goes back', screen, (tester, s) async {
        expect(find.bySemanticsLabel(back), findsOneWidget);
        await swipeBack(tester);
        await unlessKnown(
          id,
          () => expect(find.bySemanticsLabel(back), findsNothing),
        );
      });
    }

    _on('Transfer goes back to the call, off hold', 'Transfer', (
      tester,
      s,
    ) async {
      expect(s.engine!.activeCalls.single.state, CallState.heldByMe);
      await swipeBack(tester);
      expect(s.location, startsWith('/in-call/'));
      expect(s.location, isNot(endsWith('transfer')));
      // Cancel takes the caller off hold; leaving by a swipe must too.
      expect(s.engine!.activeCalls.single.state, CallState.connected);
    });

    for (final screen in [
      'Sign in',
      'Basic licence',
      'Signed out',
      'Update',
      'Incoming',
      'In call, calling',
      'In call',
      'In call, keypad',
    ]) {
      _on('$screen stays', screen, (tester, s) async {
        final here = s.location;
        await swipeBack(tester);
        expect(s.location, here);
      });
    }
  });

  group('keyboard', () {
    // The field you type in and the button that uses it, both in reach.
    for (final (screen, action) in [
      ('Sign in', 'Email me a sign-in link'),
      ('Check your email', null),
      ('Transfer', 'Send now'),
      ('Colleagues', null),
      ('Conversation', 'Send'),
      ('New message', 'Send'),
      ("When I don't answer", 'Save'),
    ]) {
      for (final d in [iPhoneSE3, iPhone16Pro]) {
        for (final text in [1.0, 2.0]) {
          _on(
            '$screen on $d at ${(text * 100).toInt()}%',
            screen,
            device: d,
            text: text,
            (tester, s) async {
              final fields = find.byType(EditableText);
              final known = screen == 'Transfer' && text == 2 ? 'S18' : '';
              for (var i = 0; i < fields.evaluate().length; i++) {
                useDevice(tester, d);
                await tester.pump();
                // The code boxes are drawn over their one field.
                await tester.ensureVisible(fields.at(i));
                await tester.pump();
                await tester.tap(fields.at(i), warnIfMissed: false);
                await tester.pump();
                final over = await overflowsIn(() async {
                  useDevice(tester, d, keyboard: true);
                  await tester.pump();
                  await tester.pump(const Duration(milliseconds: 400));
                });
                await unlessKnown(known, () {
                  expect(over, isEmpty);
                  final r = tester.getRect(fields.at(i));
                  final top = d.height - d.keyboard;
                  // A tall field may run on below; the line typed on may not.
                  final line = r.height > 48 ? r.top + 48 : r.bottom;
                  expect(line, lessThanOrEqualTo(top), reason: 'field $i');
                  expect(
                    r.top,
                    greaterThanOrEqualTo(d.top),
                    reason: 'field $i',
                  );
                });
                if (action != null) {
                  final button = find.bySemanticsLabel(action);
                  await s.reach(button);
                  await unlessKnown(
                    known,
                    () => expect(
                      tester.getRect(button.last).bottom,
                      lessThanOrEqualTo(d.height - d.keyboard + 0.5),
                      reason: '$action behind the keyboard, field $i',
                    ),
                  );
                }
              }
            },
          );
        }
      }
    }

    // iOS has no key to put the keyboard away: no Done on the number pad,
    // and Return is a new line in a text. The app must give a way.
    for (final (screen, field) in [
      ('Sign in', 0),
      ('Check your email', 0),
      ('Transfer', 0),
      ('Colleagues', 0),
      ('Conversation', 0),
      ('New message', 0),
      ('New message', 1),
      ("When I don't answer", 0),
      ("When I don't answer", 1),
    ]) {
      _on(
        '$screen, field ${field + 1}: a tap elsewhere puts the keyboard '
        'away',
        screen,
        (tester, s) async {
          final f = find.byType(EditableText).at(field);
          await tester.tap(f, warnIfMissed: false);
          await tester.pump();
          expect(tester.testTextInput.isVisible, isTrue);
          final title = find
              .byWidgetPredicate(
                (w) => w is Semantics && w.properties.header == true,
              )
              .first;
          await tester.tapAt(tester.getCenter(title));
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.testTextInput.isVisible, isFalse);
        },
      );
    }

    // On 23 December a tap on Send now was lost on an iPhone, with the keyboard
    // up. A page that moves under the finger isn't why: Flutter gives the tap to
    // what the finger came down on.
    for (final (screen, field, action) in [
      ('Sign in', 0, 'Email me a sign-in link'),
      ('Transfer', 0, 'Send now'),
      ('Conversation', 0, 'Send'),
      ('New message', 1, 'Send'),
      ("When I don't answer", 0, 'Save'),
    ]) {
      for (final (how, height) in [
        ('goes away', 0.0),
        ('grows by its suggestion bar', 381.0),
      ]) {
        _on('$screen: the keyboard $how during a press on $action', screen, (
          tester,
          s,
        ) async {
          const d = iPhone16Pro;
          if (screen == "When I don't answer") {
            await tester.enterText(
              find.byType(EditableText).first,
              '0491570156',
            );
          }
          await tester.tap(find.byType(EditableText).at(field));
          useDevice(tester, d, keyboard: true);
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pump();
          final button = find.bySemanticsLabel(action);
          await s.reach(button);
          final before = tester.getCenter(button.last);
          var taps = 0;
          final print = debugPrint;
          debugPrint = (m, {wrapWidth}) {
            if (m?.contains('calling onTap callback') ?? false) taps++;
          };
          debugPrintRecognizerCallbacksTrace = true;
          try {
            final finger = await tester.startGesture(before);
            for (var i = 1; i <= 8; i++) {
              tester.view.viewInsets = FakeViewPadding(
                bottom: (d.keyboard + (height - d.keyboard) * i / 8) * d.dpr,
              );
              await tester.pump(const Duration(milliseconds: 16));
            }
            await finger.up();
          } finally {
            debugPrintRecognizerCallbacksTrace = false;
            debugPrint = print;
          }
          expect(taps, 1);
          // Not the tap beside a button that puts the keyboard away.
          if (screen != 'Transfer') {
            expect(tester.testTextInput.isVisible, isTrue);
          }
          if (screen == 'Transfer') {
            expect(s.engine!.transferredTo.values, ['206']);
          }
          await tester.pump(const Duration(seconds: 1));
        });
      }
    }

    for (final (screen, field) in [
      ('Colleagues', 0),
      ('Conversation', 0),
      ("When I don't answer", 0),
    ]) {
      _on(
        '$screen: scrolling puts the keyboard away',
        screen,
        device: iPhoneSE3,
        (tester, s) async {
          await tester.tap(find.byType(EditableText).at(field));
          await tester.pump();
          expect(tester.testTextInput.isVisible, isTrue);
          useDevice(tester, iPhoneSE3, keyboard: true);
          await tester.pump();
          await tester.drag(
            find
                .byWidgetPredicate(
                  (w) =>
                      w is Scrollable && w.axisDirection != AxisDirection.right,
                )
                .hitTestable()
                .first,
            const Offset(0, -120),
          );
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.testTextInput.isVisible, isFalse);
        },
      );
    }
  });

  group('status bar', () {
    for (final (screen, path) in [
      ('Recents', null),
      ('Colleagues', null),
      ('Me', null),
      ("When I don't answer", null),
    ]) {
      _on(
        '$screen: a tap on it scrolls to the top',
        screen,
        device: iPhoneSE3,
        text: 2,
        (tester, s) async {
          await scrollAll(tester, toEnd: true);
          double offset() => tester
              .stateList<ScrollableState>(find.byType(Scrollable).hitTestable())
              .where((x) => x.axisDirection == AxisDirection.down)
              .fold(0, (m, x) => x.position.pixels > m ? x.position.pixels : m);
          expect(offset(), greaterThan(0), reason: 'nothing to scroll $path');
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            SystemChannels.statusBar.name,
            SystemChannels.statusBar.codec.encodeMethodCall(
              const MethodCall('handleScrollToTop'),
            ),
            (_) {},
          );
          await tester.pump();
          await tester.pump(const Duration(seconds: 2));
          await unlessKnown('S16', () => expect(offset(), 0));
        },
      );
    }

    _on('after a call the text is dark on the light keypad again', 'In call', (
      tester,
      s,
    ) async {
      await s.tap(s.inCall('Hang up'));
      expect(s.location, Routes.keypad);
      expect(statusBar(darkTop: false), isEmpty);
    });

    _on(
      'after the licences the text is light on dark again',
      'Open source licences',
      brightness: Brightness.dark,
      (tester, s) async {
        await swipeBack(tester);
        expect(statusBar(darkTop: true), isEmpty);
      },
    );
  });

  group('VoiceOver', () {
    _on('the unlock screen hides the app behind it', 'Unlock', (
      tester,
      s,
    ) async {
      final said = _spoken(tester);
      expect(said.join(), contains('Unlock'));
      expect(said, isNot(contains('Call')), reason: '$said');
    });

    _on('in call: the caller, the time, then the controls', 'In call', (
      tester,
      s,
    ) async {
      final said = _spoken(tester);
      int at(Pattern p) => said.indexWhere((l) => l.contains(p));
      final order = [
        at('SALES'),
        at('Westgate Supplies'),
        at('Call time'),
        at('Mute'),
        at('Keypad'),
        at('Speaker'),
        at('Hold'),
        at('Transfer'),
        at('Add call'),
        at('Hang up'),
      ];
      expect(order, everyElement(greaterThanOrEqualTo(0)), reason: '$said');
      expect(order, orderedEquals([...order]..sort()), reason: '$said');
    });

    _on('incoming: who, then Decline, To voicemail, Answer', 'Incoming', (
      tester,
      s,
    ) async {
      final said = _spoken(tester);
      int at(Pattern p) => said.indexWhere((l) => l.contains(p));
      final order = [
        at('INCOMING'),
        at('Westgate Supplies'),
        at('Also ringing'),
        at('3rd call'),
        at('Decline'),
        at('To voicemail'),
        at('Answer'),
      ];
      expect(order, everyElement(greaterThanOrEqualTo(0)), reason: '$said');
      expect(order, orderedEquals([...order]..sort()), reason: '$said');
    });

    _on('a call being placed says so as it changes', 'In call, calling', (
      tester,
      s,
    ) async {
      await unlessKnown(
        'S09',
        () => expect(_live(tester), contains(matches('Calling|Ringing'))),
      );
    });

    _on('putting the caller on hold is read out', 'In call', (tester, s) async {
      await s.tap(s.inCall('Hold'));
      await unlessKnown(
        'S09',
        () => expect(_live(tester), contains(contains('On hold'))),
      );
    });

    for (final screen in [
      'Sign in',
      'Check your email',
      'Basic licence',
      'Signed out',
      'Update',
      'Emergency',
      'Microphone',
      'Incoming',
      'In call',
      'Transfer',
      'Recents',
      'Call details',
      'Voicemail',
      'Greeting',
      'Record greeting',
      'Colleagues',
      'Colleague',
      'Messages',
      'Conversation',
      'New message',
      'Me',
      "When I don't answer",
      'Recordings',
      'Signed-in devices',
    ]) {
      _on('$screen has a heading to jump to', screen, (tester, s) async {
        expect(
          tester.semantics.simulatedAccessibilityTraversal().where(
            (n) =>
                n.getSemanticsData().flagsCollection.isHeader &&
                n.label.trim().isNotEmpty,
          ),
          isNotEmpty,
        );
      });
    }
  });
}
