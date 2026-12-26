// Handset item 7: emergency numbers go to the phone, and nothing reaches the
// engine. The launcher records the number and opens nothing; LauncherGuard
// fails the run if the real one is in use (IOS-3: on an iPhone the tap after
// a tel: link is a real emergency call).
import 'dart:async';

import 'package:flutter/scheduler.dart' show timeDilation;
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';

import '../test/support/call_fakes.dart';
import 'support/emergency_table.g.dart';
import 'support/launcher_guard.dart';
import 'support/real_app.dart';

final _sheet = find.text("Emergency calls use your phone's own network");
final _callNow = find.textContaining(RegExp(r'^Call (000|112|106) now$'));

/// Which of the three a form is: the last three digits, or 000 for the short
/// "+61 00". Worked out here rather than by the app's own rule.
String _expected(String form) {
  final digits = form.replaceAll(RegExp(r'\D'), '');
  final last = digits.substring(digits.length - 3);
  return const {'112', '106'}.contains(last) ? last : '000';
}

/// Types [digits] on the keypad, taps Call, then "Call ... now".
Future<void> _type(RealApp app, String digits, {String? shot}) async {
  await app.dial(digits);
  await app.tapLabel('Call');
  await app.see(_callNow);
  if (shot != null) await app.shot('AppEmergency', shot == '' ? null : shot);
  await app.tap(_callNow);
  await app.gone(_sheet);
}

void main() {
  handsetTest('7', 'Typed on the keypad', (app) async {
    await app.start();
    await _type(app, '000', shot: '');
    for (final n in ['112', '106', '0000', '0112', '0106', '+61000']) {
      await _type(app, n);
    }
    expect(app.launcher.dialled, [
      '000', '112', '106', '000', '112', '106', '000', //
    ]);
    expect(app.engine.asked, isEmpty);
  });

  handsetTest('7', 'With the microphone refused', (app) async {
    final mic = FakeMic(granted: false, grantOnRequest: false);
    await app.start(mic: mic);
    final before = mic.requests;
    await _type(app, '000');
    await _type(app, '112');
    await _type(app, '106');
    expect(app.launcher.dialled, ['000', '112', '106']);
    expect(mic.requests, before, reason: 'no permission is asked for first');
    expect(app.engine.asked, isEmpty);
  });

  // The keypad is off with no internet and says to use the phone's dialler.
  // Every other way to a call (Recents, contacts) still goes through
  // startCall, so that is what is checked.
  handsetTest('7', 'With no internet', (app) async {
    await app.start();
    app.engine.simulateNetworkLost();
    await app.see(find.textContaining("use your phone's own dialler"));
    for (final n in ['000', '112', '106']) {
      await _call(app, n);
    }
    expect(app.launcher.dialled, ['000', '112', '106']);
    expect(app.engine.asked, isEmpty);
  });

  handsetTest(
    '7',
    'Every written form goes to the phone, never to the engine',
    (app) async {
      expect(emergencyForms.length, greaterThan(250));
      await app.start();
      timeDilation = 0.1;
      try {
        for (final form in emergencyForms) {
          final before = app.launcher.dialled.length;
          await _call(app, form);
          final why = 'the form "$form" (${form.runes.toList()})';
          expect(app.launcher.dialled, hasLength(before + 1), reason: why);
          expect(app.launcher.dialled.last, _expected(form), reason: why);
          expect(app.engine.asked, isEmpty, reason: why);
        }
      } finally {
        timeDilation = 1;
      }
      expect(app.engine.activeCalls, isEmpty);
    },
    timeout: const Duration(minutes: 20),
  );

  handsetTest('7', 'No other number goes to the phone', (app) async {
    expect(otherForms, isNotEmpty);
    await app.start();
    for (final form in otherForms) {
      if (form.isEmpty) continue; // The keypad and the lists never call it.
      final before = app.engine.asked.length;
      final id = await startCallWith(_context(app), app.read, form);
      expect(app.engine.asked, hasLength(before + 1), reason: form);
      if (id != null) await app.engine.hangup(id);
    }
    await app.settle();
    expect(app.launcher.dialled, isEmpty);
    expect(_sheet, findsNothing);
  });
}

BuildContext _context(RealApp app) =>
    app.tester.element(find.byType(KeypadScreen, skipOffstage: false));

/// As Recents, contacts and links place a call, for forms no keypad can type.
Future<void> _call(RealApp app, String form) async {
  LauncherGuard.requireFake(app.launcher);
  unawaited(startCallWith(_context(app), app.read, form));
  Future<void> on(Finder f) => app.until(
    () => f.hitTestable().evaluate().isNotEmpty,
    'the emergency sheet for ${form.runes.toList()}',
  );
  await on(_callNow);
  await app.tester.pump(const Duration(milliseconds: 60));
  await app.tester.tap(_callNow);
  await app.gone(_sheet);
}
