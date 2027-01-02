// Random stories of calls answered on an iPhone before they are here (IOS-75):
// answers, INVITEs, failures, callers who give up, swaps, taps on the bar, Add call,
// ordinary calls and the emergency sheet, in any order and often in the same frame.
// After each step:
// - a call that is up can be hung up on this screen, or on the one a tap away;
// - no screen of a waiting call without a waiting call, and none without buttons;
// - what was answered or hung up never rings;
// - one note at most for each call that never came.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/held_answer.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/calls/call_widgets.dart';
import 'package:voiceplatform_app/screens/calls/not_connected_sheet.dart';

import '../support/app_harness.dart';
import '../support/held_answers_channel.dart';
import '../support/phone.dart';

/// More: `VP_MODEL_RUNS=2000 VP_MODEL_FROM=100 flutter test test/model/held_answer_model_test.dart`.
final _runs = int.tryParse(Platform.environment['VP_MODEL_RUNS'] ?? '') ?? 25;
final _from = int.tryParse(Platform.environment['VP_MODEL_FROM'] ?? '') ?? 1;

class _Broken implements Exception {
  _Broken(this.rule);
  final String rule;
}

class _Story {
  _Story(this.t, int seed) : dice = Random(seed);
  final WidgetTester t;
  final Random dice;
  final done = <String>[];
  final seen = <String>{};

  late final FakeHeldAnswers swift;
  late final FakeCallEngine engine;
  late final ProviderContainer c;

  /// Swift's side: those that wait, and those whose call is here.
  final waiting = <String>[];
  final came = <String, String>{};
  var _held = 0;
  var _calls = 0;

  /// Calls that must never ring in the app: answered, or hung up here.
  final answered = <String>{};

  /// How many never came, and how often the note has been seen to open.
  var failed = 0;
  var notes = 0;
  var _noteOpen = false;

  bool roll(int of) => dice.nextInt(of) == 0;
  T pick<T>(List<T> from) => from[dice.nextInt(from.length)];

  Future<void> start() async {
    swift = FakeHeldAnswers();
    engine = FakeCallEngine(
      outgoing: OutgoingScript.manual,
      registerAfter: Duration.zero,
    );
    await engine.start();
    await t.pumpWidget(await appUnderTest(engine: engine, held: swift.dart));
    await settle();
    c = ProviderScope.containerOf(t.element(find.byType(Navigator).first));
  }

  Future<void> close() async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
    await engine.dispose();
  }

  Future<void> settle() async {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    await t.pump();
    // Sheets slide.
    await t.pump(const Duration(milliseconds: 600));
  }

  String get here =>
      c.read(routerProvider).routerDelegate.currentConfiguration.uri.path;
  List<CallSnapshot> get calls => engine.activeCalls;
  bool get emergency => c.read(emergencyOpenProvider);
  Finder control(String label) => find.byWidgetPredicate(
    (w) =>
        w is CallControl &&
        (w.semanticLabel ?? w.label) == label &&
        w.onPressed != null,
  );

  Future<bool> tap(Finder f, String what) async {
    final there = f.hitTestable();
    if (there.evaluate().isEmpty) return false;
    done.add('tap $what');
    seen.add(what);
    await t.tap(there.first, warnIfMissed: false);
    return true;
  }

  Future<void> hold() async {
    for (final o in calls) {
      if (o.state == CallState.connected) await engine.hold(o.id);
    }
  }

  String ring() {
    final id = engine.simulateIncoming(remoteNumber: '+61355501200');
    if (id != 'fake-${++_calls}') {
      throw StateError('the fake numbers otherwise');
    }
    return id;
  }

  /// Something the phone, the platform or the user does.
  Future<void> act() async {
    switch (dice.nextInt(16)) {
      case 0 || 1 || 2:
        if (waiting.length + came.length + calls.length > 2) return;
        // iOS puts the other on hold for it, or there is no time for that yet.
        if (!roll(4)) await hold();
        final id = 'h${++_held}';
        waiting.add(id);
        done.add('$id is answered');
        await swift.say(id, 'waiting');
      case 3 || 4:
        if (waiting.isEmpty) return;
        final id = waiting.removeAt(dice.nextInt(waiting.length));
        final call = came[id] = 'fake-${_calls + 1}';
        answered.add(call);
        done.add('$id comes as $call');
        seen.add('came');
        await swift.say(id, 'came', callId: call);
        // The user is quick, before the engine has said a word.
        if (roll(4)) await tap(control('Hang up'), 'Hang up at once');
        ring();
        came.remove(id);
        if (swift.ended.contains(id)) {
          engine.remoteHangup(call);
        } else if (!roll(4)) {
          await hold();
          await engine.answer(call);
        }
      case 5 || 6:
        if (waiting.isEmpty) return;
        final id = waiting.removeAt(dice.nextInt(waiting.length));
        final how = pick(['failed', 'failed', 'cancelled', 'ended']);
        if (how == 'failed') failed++;
        done.add('$id $how');
        seen.add(how);
        await swift.say(id, how);
      case 7:
        // An ordinary call.
        if (calls.length + waiting.length > 2 ||
            calls.any((o) => o.state == CallState.incoming)) {
          return;
        }
        final id = ring();
        done.add('$id rings');
        if (roll(2)) {
          await settle();
          await hold();
          await engine.answer(id);
        }
      case 8:
        final ringing = calls.where((o) => o.state == CallState.incoming);
        if (ringing.isEmpty) return;
        done.add('${ringing.first.id} is answered');
        await hold();
        await engine.answer(ringing.first.id);
      case 9:
        if (calls.isEmpty) return;
        final id = pick(calls).id;
        done.add('$id hangs up');
        engine.remoteHangup(id);
      case 10:
        await tap(control('Hang up'), 'Hang up');
      case 11:
        await tap(find.text('Swap'), 'Swap') ||
            await tap(find.text('Show'), 'Show');
      case 12:
        await tap(control('Add call'), 'Add call') ||
            await tap(find.text('Back to call'), 'Back to call');
      case 13:
        if (emergency) {
          // Not when it has only just been asked for, or closed.
          final sheet = find.byType(EmergencySheet).hitTestable();
          if (sheet.evaluate().isEmpty) return;
          done.add('the emergency sheet closes');
          Navigator.of(t.element(sheet)).pop();
          await settle();
        } else {
          done.add('the emergency sheet opens');
          seen.add('emergency');
          unawaited(
            showEmergencySheet(t.element(find.byType(Navigator).last), '000'),
          );
        }
      case 14:
        await tap(find.text('Close'), 'Close');
      default:
        final ms = pick([100, 1000, 1600, 3100]);
        done.add('$ms ms');
        await t.pump(Duration(milliseconds: ms));
    }
  }

  Future<void> check() async {
    final e = t.takeException();
    if (e != null) throw _Broken('uncaught $e');
    // Swift hears of a hang up in the app.
    waiting.removeWhere(swift.ended.contains);

    final note = find.byType(NotConnectedSheet).evaluate().length;
    if (note > 1) throw _Broken('two notes at once');
    if (note == 1 && !_noteOpen) {
      seen.add('note');
      if (++notes > failed) {
        throw _Broken('more notes than calls that never came');
      }
      if (calls.isNotEmpty) throw _Broken('a note during a call');
    }
    _noteOpen = note == 1;

    if (emergency) return;
    final where = here;
    if (where.startsWith('/incoming/')) {
      final id = where.split('/')[2];
      if (answered.contains(id)) throw _Broken('an answered call rings');
      if (!calls.any((o) => o.id == id)) throw _Broken('nobody rings here');
      return;
    }
    final ringing = calls.any(
      (o) => o.state == CallState.incoming && !answered.contains(o.id),
    );
    if (where.startsWith('/in-call/')) {
      final id = where.split('/')[2];
      final itsOver = c.read(heldAnswerProvider)?.over != null;
      if (!calls.any((o) => o.id == id) && !waiting.contains(id) && !itsOver) {
        throw _Broken('a screen with no call behind it');
      }
      if (itsOver) {
        if (calls.isNotEmpty) throw _Broken('what is over covers a call');
        // After another call its buttons wait for half a second (CallTapGuard).
      } else if (control('Hang up').hitTestable().evaluate().isEmpty) {
        await t.pump(const Duration(milliseconds: 600));
        if (control('Hang up').hitTestable().evaluate().isEmpty) {
          throw _Broken('a call screen with no Hang up');
        }
      }
    } else if (waiting.isNotEmpty && calls.isEmpty) {
      throw _Broken('a call waits, and nothing shows it');
    }
    if (ringing) return;
    for (final o in calls) {
      final onIt = where == Routes.inCall(o.id);
      final way = [
        for (final words in ['Swap', 'Show', 'Back to call'])
          ...find.text(words).hitTestable().evaluate(),
      ];
      if (!onIt && way.isEmpty) throw _Broken('no way to hang up a call');
    }
  }

  Future<void> end() async {
    if (emergency) {
      Navigator.of(t.element(find.byType(EmergencySheet))).pop();
      await settle();
    }
    for (final id in [...waiting]) {
      await swift.say(id, 'cancelled');
      waiting.remove(id);
    }
    for (final o in calls) {
      engine.remoteHangup(o.id);
    }
    await t.pump(const Duration(seconds: 4));
    await settle();
    await check();
    if (here.startsWith('/in-call') || here.startsWith('/incoming')) {
      throw _Broken('left on a call screen');
    }
    if (c.read(heldAnswerProvider) != null) throw _Broken('something waits on');
  }
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets(
    'calls that are answered and not here yet, in any order',
    (t) async {
      usePhone(t);
      final broken = <String, List<String>>{};
      final seen = <String, int>{};
      for (var seed = _from; seed < _from + _runs; seed++) {
        final s = _Story(t, seed);
        await s.start();
        try {
          for (var i = 0; i < 30; i++) {
            await s.act();
            // Now and then two things in one frame.
            if (s.roll(4)) await s.act();
            await s.settle();
            await s.check();
          }
          await s.end();
        } on _Broken catch (e) {
          broken
              .putIfAbsent(e.rule.split('\n').first, () => [])
              .add('seed $seed: ${s.done.join(', ')}');
        }
        for (final what in s.seen) {
          seen[what] = (seen[what] ?? 0) + 1;
        }
        await s.close();
      }
      if (_runs >= 25) {
        // One that never gets anywhere finds nothing.
        for (final what in [
          ...['came', 'failed', 'cancelled', 'ended', 'note', 'emergency'],
          ...['Hang up', 'Hang up at once', 'Swap', 'Show', 'Add call'],
          'Back to call',
        ]) {
          expect(seen[what] ?? 0, greaterThan(0), reason: '$what: $seen');
        }
      }
      if (broken.isEmpty) return;
      fail(
        [
          for (final MapEntry(:key, value: all) in broken.entries)
            '${all.length} x $key\n    ${(all..sort((x, y) => x.length.compareTo(y.length))).first}',
        ].join('\n'),
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
