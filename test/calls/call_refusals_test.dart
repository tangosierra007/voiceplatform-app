// In-call buttons the engine refuses, one audio route, and the status bar
// over the ink call screens. The same on both phones.
import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpMergeRefusal;

import '../support/app_harness.dart';
import '../support/phone.dart';

final _both = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

/// Refuses what is named in [refuse].
class _Engine extends FakeCallEngine {
  _Engine({this.fixedAudio})
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);
  final AudioState? fixedAudio;
  final refuse = <String>{};
  final asked = <String>[];

  Future<void> _do(String what, Future<void> Function() then) async {
    asked.add(what);
    if (refuse.contains(what)) throw const InvalidState('refused');
    await then();
  }

  @override
  Stream<AudioState> get audio =>
      fixedAudio == null ? super.audio : Stream.value(fixedAudio!);

  /// Set, a call shows as dialling until this says how it went.
  Completer<void>? lateRefusal;

  @override
  Future<String> call(String number, {String? callerId}) async {
    final id = await super.call(number, callerId: callerId);
    await lateRefusal?.future;
    return id;
  }

  @override
  Future<void> hold(String id) => _do('hold', () => super.hold(id));
  @override
  Future<void> resume(String id) => _do('resume', () => super.resume(id));
  @override
  Future<void> setMuted(bool m) => _do('mute', () => super.setMuted(m));
  bool noCall = false;
  @override
  Future<void> sendDtmf(String id, String digits) => _do('key', () {
    if (noCall) throw NoSuchCall(id);
    return super.sendDtmf(id, digits);
  });
  @override
  Future<void> setAudioRoute(AudioRoute r) =>
      _do('route', () => super.setAudioRoute(r));
  @override
  Future<void> merge(String a, String b) => _do('merge', () {
    // As liblinphone: a call that is in the conference can't be added again.
    if (merged.contains(a) && merged.contains(b)) {
      throw const InvalidState('Merge failed');
    }
    return super.merge(a, b);
  });
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<_Engine> _answered(
  WidgetTester tester, {
  AudioState? audio,
  ThemePreference theme = ThemePreference.light,
}) async {
  usePhone(tester);
  final e = _Engine(fixedAudio: audio);
  await e.start();
  await e.register(
    const SipAccount(
      authUsername: 'mock-202-pixel8',
      password: 'test-password',
      domain: 'sip.demo-co.example',
      outboundProxy: 'sip:sip.voiceplatform.example:5061;transport=tls',
      displayName: 'Ava Nguyen',
      expiresSeconds: 600,
      instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
    ),
  );
  await tester.pumpWidget(await appUnderTest(engine: e, theme: theme));
  await _settle(tester);
  await tester.runAsync(
    () async => e.simulateIncoming(remoteNumber: '+61491570737'),
  );
  await _settle(tester);
  return e;
}

Future<void> _end(WidgetTester t, _Engine e) async {
  await t.pumpWidget(const SizedBox());
  await e.dispose();
}

Brightness? _bar() => SystemChrome.latestStyle?.statusBarBrightness;

void main() {
  setUpAll(loadAppFonts);

  testWidgets('refused hold, mute and speaker are said, briefly', (
    tester,
  ) async {
    final e = await _answered(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    e.refuse.addAll(['hold', 'mute', 'route']);
    for (final (button, text) in [
      ('Hold', "Couldn't put the call on hold."),
      ('Mute', "Couldn't mute. They may still hear you."),
      ('Speaker', "Couldn't change where the call plays."),
    ]) {
      final hangUp = tester.getRect(find.bySemanticsLabel('Hang up'));
      await tester.tap(find.bySemanticsLabel(button));
      await _settle(tester);
      expect(find.text(text), findsOneWidget);
      // Nothing moves, and Hang up isn't covered.
      expect(tester.getRect(find.bySemanticsLabel('Hang up')), hangUp);
      expect(tester.getRect(find.text(text)).overlaps(hangUp), isFalse);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text(text), findsNothing);
    }
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  }, variant: _both);

  // An iPhone asks CallKit first, and iOS can refuse once the call screen is up.
  testWidgets('a call refused after its screen has opened is said', (
    tester,
  ) async {
    final e = await _answered(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    final first = e.activeCalls.single.id;
    for (final (error, text) in [
      (const InvalidState('refused'), "The call didn't start. Try again."),
      (const NotRegistered(), 'Not connected yet. Try again in a moment.'),
    ]) {
      e.lateRefusal = Completer<void>();
      String? got = 'none yet';
      final from = tester.element(find.byType(InCallScreen));
      final started = startCallWith(
        from,
        ProviderScope.containerOf(from).read,
        '0491570737',
      ).then((id) => got = id);
      await _settle(tester);
      expect(e.activeCalls, hasLength(2));
      expect(e.activeCalls.first.state, CallState.heldByMe);
      expect(find.text('Calling'), findsOneWidget);
      await tester.runAsync(() async {
        e.remoteEnd(
          e.activeCalls.singleWhere((c) => c.id != first).id,
          EndReason.failed,
        );
        e.lateRefusal!.completeError(error);
        await started;
      });
      await _settle(tester);
      expect(got, isNull);
      expect(find.text(text), findsOneWidget);
      expect(
        tester
            .getRect(find.text(text))
            .overlaps(tester.getRect(find.bySemanticsLabel('Hang up'))),
        isFalse,
      );
      expect(e.activeCalls.single.id, first);
      expect(e.activeCalls.single.state, CallState.connected);
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
    }

    // The only call, from the keypad: said there, with the number kept.
    await tester.runAsync(() async => e.remoteHangup(first));
    await _settle(tester);
    for (final d in '0491570737'.split('')) {
      final key = RegExp('^$d( |,|\$)');
      await tester.tap(
        find
            .byWidgetPredicate(
              (w) =>
                  w is Semantics &&
                  w.properties.button == true &&
                  key.hasMatch(w.properties.label ?? ''),
            )
            .first,
      );
      await tester.pump();
    }
    e.lateRefusal = Completer<void>();
    await tester.tap(find.bySemanticsLabel('Call'));
    await _settle(tester);
    expect(find.byType(InCallScreen), findsOneWidget);
    await tester.runAsync(() async {
      e.remoteEnd(e.activeCalls.single.id, EndReason.failed);
      e.lateRefusal!.completeError(const InvalidState('refused'));
    });
    await _settle(tester);
    await _settle(tester);
    expect(find.byType(InCallScreen), findsNothing);
    expect(find.text("The call didn't start. Try again."), findsOneWidget);
    expect(find.text('0491 570 737'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });

  testWidgets('a key that is refused is said once', (tester) async {
    final e = await _answered(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Keypad'));
    await _settle(tester);
    final id = e.activeCalls.single.id;
    const text = "Couldn't send that key.";
    Future<void> press(String label) async {
      await tester.tap(find.bySemanticsLabel(label));
      await _settle(tester);
    }

    await press('1');
    expect(e.dtmfSent[id], '1');
    expect(find.text(text), findsNothing);

    // Refused, but the call is up: whatever it was has passed, and the user can
    // do nothing about it.
    e.refuse.add('key');
    await press('2');
    expect(find.text(text), findsNothing);
    e.refuse.clear();

    // On hold from the system's own screen, with the keypad still open.
    await tester.runAsync(() => e.hold(id));
    await _settle(tester);
    final hangUp = tester.getRect(find.bySemanticsLabel('Hang up'));
    for (final key in ['3', '4', 'Hash']) {
      await press(key);
      expect(find.text(text), findsOneWidget);
    }
    expect(tester.getRect(find.bySemanticsLabel('Hang up')), hangUp);
    expect(e.dtmfSent[id], '1');
    await tester.pump(const Duration(seconds: 4));
    expect(find.text(text), findsNothing);

    // The engine has lost the call, and the screen hasn't heard yet.
    await tester.runAsync(() => e.resume(id));
    await _settle(tester);
    e.noCall = true;
    await press('5');
    expect(find.text(text), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  }, variant: _both);

  testWidgets('refused resume and unmute are said', (tester) async {
    final e = await _answered(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Mute'));
    await tester.tap(find.bySemanticsLabel('Hold'));
    await _settle(tester);
    e.refuse.addAll(['resume', 'mute']);
    await tester.tap(find.bySemanticsLabel('Hold'));
    await _settle(tester);
    expect(find.text("Couldn't take the call off hold."), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Mute'));
    await _settle(tester);
    expect(
      find.text("Couldn't unmute. They may not hear you."),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });

  // Android's engine no longer reports a failure for a merge that worked (#111).
  testWidgets('a refused merge is said, and one that works is not', (
    tester,
  ) async {
    final e = await _answered(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Hold'));
    await _settle(tester);
    await tester.runAsync(
      () async => e.simulateIncoming(remoteNumber: '+61491571266'),
    );
    await _settle(tester);
    // With a call up, the screen counts no touch at first.
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    final before = [for (final c in e.activeCalls) (c.id, c.state)];
    expect(before, hasLength(2));

    e.refuse.add('merge');
    await tester.tap(find.bySemanticsLabel('Merge'));
    await _settle(tester);
    expect(find.text(mergeRefused), findsOneWidget);
    expect([for (final c in e.activeCalls) (c.id, c.state)], before);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text(mergeRefused), findsNothing);

    e.refuse.clear();
    await tester.tap(find.bySemanticsLabel('Merge'));
    await _settle(tester);
    expect(e.asked.where((a) => a == 'merge'), hasLength(2));
    expect(e.merged, hasLength(2));
    expect(find.text(mergeRefused), findsNothing);
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  }, variant: _both);

  // liblinphone would hang up one of the two, so the engine doesn't ask it.
  for (final (number, words) in [
    ('+61491571266', mergeSameNumber),
    ('anonymous', mergeHiddenNumber),
  ]) {
    testWidgets('Merge with two calls from $number: refused, and why', (
      tester,
    ) async {
      final e = await _answered(tester);
      await tester.tap(find.bySemanticsLabel('Answer'));
      await _settle(tester);
      await tester.runAsync(() => e.hangup(e.activeCalls.single.id));
      await _settle(tester);
      for (var i = 0; i < 2; i++) {
        await tester.runAsync(
          () async => e.simulateIncoming(remoteNumber: number),
        );
        await _settle(tester);
        await tester.pump(const Duration(milliseconds: 600));
        await tester.tap(find.bySemanticsLabel('Answer'));
        await _settle(tester);
        if (i == 0) {
          await tester.tap(find.bySemanticsLabel('Hold'));
          await _settle(tester);
        }
      }
      final before = [for (final c in e.activeCalls) (c.id, c.state)];
      expect(
        before.map((c) => c.$2),
        unorderedEquals([CallState.heldByMe, CallState.connected]),
      );
      await tester.tap(find.bySemanticsLabel('Merge'));
      await _settle(tester);
      expect(find.text(words), findsOneWidget);
      expect(find.text(mergeRefused), findsNothing);
      expect([for (final c in e.activeCalls) (c.id, c.state)], before);
      expect(e.merged, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 4));
      await _end(tester, e);
    }, variant: _both);
  }

  test('the words for a refused merge are short, and plain', () {
    expect(mergeRefusedText(VpMergeRefusal.sameNumber), mergeSameNumber);
    expect(mergeRefusedText(VpMergeRefusal.hiddenNumber), mergeHiddenNumber);
    expect(mergeRefusedText('Merge failed'), mergeRefused);
    expect(mergeRefusedText(null), mergeRefused);
    for (final words in [mergeSameNumber, mergeHiddenNumber]) {
      expect(words.length, lessThanOrEqualTo(90));
      expect(words, isNot(contains('\u2014')));
    }
  });

  // The other call's bar stays after a merge, and so does Merge: a second tap is
  // likely, and nothing has gone wrong then.
  testWidgets('Merge again once merged: nothing is said to have failed', (
    tester,
  ) async {
    final e = await _answered(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Hold'));
    await _settle(tester);
    await tester.runAsync(
      () async => e.simulateIncoming(remoteNumber: '+61491571266'),
    );
    await _settle(tester);
    // With a call up, the screen counts no touch at first.
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);

    await tester.tap(find.bySemanticsLabel('Merge'));
    await _settle(tester);
    expect(e.merged, hasLength(2));
    await tester.tap(find.bySemanticsLabel('Merge'));
    await _settle(tester);
    expect(find.text(mergeRefused), findsNothing);
    expect(e.merged, hasLength(2));
    await tester.pump(const Duration(seconds: 4));
    await _end(tester, e);
  }, variant: _both);

  testWidgets('a refused route from the sheet is said', (tester) async {
    final e = await _answered(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    await tester.runAsync(
      () async =>
          e.simulateAudioDevices({AudioRoute.speaker, AudioRoute.bluetooth}),
    );
    await _settle(tester);
    e.refuse.add('route');
    await tester.tap(find.bySemanticsLabel(RegExp('^Audio: ')));
    await _settle(tester);
    await tester.tap(find.text('Bluetooth'));
    await _settle(tester);
    await _settle(tester);
    expect(find.text("Couldn't change where the call plays."), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });

  testWidgets('Transfer: a refused hold is said; a refused resume still goes '
      'back to the call', (tester) async {
    final e = await _answered(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    e.refuse.add('hold');
    await tester.tap(find.bySemanticsLabel('Transfer'));
    await _settle(tester);
    expect(find.byType(TransferScreen), findsOneWidget);
    expect(find.text("Couldn't put the call on hold."), findsWidgets);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(find.byType(TransferScreen), findsNothing);

    e.refuse
      ..clear()
      ..add('resume');
    await tester.tap(find.bySemanticsLabel('Transfer'));
    await _settle(tester);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(find.byType(TransferScreen), findsNothing);
    expect(find.byType(InCallScreen), findsOneWidget);
    expect(find.text("Couldn't take the call off hold."), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _end(tester, e);
  });

  testWidgets('one route: Speaker is on, disabled, and still read as on', (
    tester,
  ) async {
    final h = tester.ensureSemantics();
    final e = await _answered(
      tester,
      audio: const AudioState(
        route: AudioRoute.speaker,
        available: {AudioRoute.speaker},
      ),
    );
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    final speaker = find.bySemanticsLabel('Speaker');
    final flags = tester.getSemantics(speaker).flagsCollection;
    expect(flags.isToggled, Tristate.isTrue);
    expect(flags.isEnabled, Tristate.isFalse);
    await tester.tap(speaker);
    await _settle(tester);
    expect(e.asked, isEmpty);
    h.dispose();
    await _end(tester, e);
  }, variant: _both);

  for (final theme in [ThemePreference.light, ThemePreference.dark]) {
    testWidgets('light status bar text on every call screen, and the theme\'s '
        'own after (${theme.name})', (tester) async {
      final e = await _answered(tester, theme: theme);
      // statusBarBrightness is the background's: dark means light text.
      expect(_bar(), Brightness.dark, reason: 'incoming');
      await tester.tap(find.bySemanticsLabel('Answer'));
      await _settle(tester);
      expect(_bar(), Brightness.dark, reason: 'in call');
      await tester.tap(find.bySemanticsLabel('Transfer'));
      await _settle(tester);
      expect(_bar(), Brightness.dark, reason: 'transfer');
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Hang up'));
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(InCallScreen), findsNothing);
      expect(
        _bar(),
        theme == ThemePreference.light ? Brightness.light : Brightness.dark,
        reason: 'back in the app',
      );
      await _end(tester, e);
    }, variant: _both);
  }
}
