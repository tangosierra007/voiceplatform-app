// The call screens and the keypad on small phones, and what a screen reader
// says by itself. On both platforms: the screens are the same.
import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/calls/call_widgets.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/shell/me_failed_banner.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

const _account = SipAccount(
  authUsername: 'mock-202-pixel8',
  password: 'test-password',
  domain: 'sip.demo-co.example',
  outboundProxy: 'sip:sip.voiceplatform.example:5061;transport=tls',
  displayName: 'Ava Nguyen',
  expiresSeconds: 600,
  instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
);

final _both = TargetPlatformVariant(const {
  TargetPlatform.android,
  TargetPlatform.iOS,
});

/// An iPhone SE, and a small Android phone with three buttons.
const _small = [(Size(375, 667), 20.0, 0.0), (Size(360, 640), 24.0, 48.0)];

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

Future<FakeCallEngine> _app(
  WidgetTester tester,
  (Size, double, double) phone, {
  double text = 1,
  bool notConnected = false,
  bool meFailed = false,
}) async {
  final (size, top, bottom) = phone;
  final pad = FakeViewPadding(top: top, bottom: bottom);
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size
    ..padding = pad
    ..viewPadding = pad;
  tester.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final e = FakeCallEngine(
    outgoing: OutgoingScript.manual,
    registerAfter: Duration.zero,
  );
  await e.start();
  await e.register(_account);
  await tester.pumpWidget(
    meFailed
        ? await appUnderTest(
            engine: e,
            status: null,
            me: () async => throw const MeUnavailable(),
          )
        : await appUnderTest(engine: e, notConnected: notConnected),
  );
  await _settle(tester);
  return e;
}

Future<void> _ring(WidgetTester tester, FakeCallEngine e, String name) async {
  await tester.runAsync(
    () async => e.simulateIncoming(
      remoteNumber: '+61355501999',
      remoteName: name,
      info: const IncomingInfo(
        calledNumber: '+61355501201',
        calledLabel: 'Sales group',
        repeatCount: 3,
        lastAnsweredBy: 'Tom Walsh',
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _end(WidgetTester tester, FakeCallEngine e) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 2));
  await e.dispose();
}

Finder _label(String l) => find.bySemanticsLabel(l).hitTestable();

/// In view and in reach as the screen stands, and big enough to hit.
void _inReach(WidgetTester tester, String label, Size size) {
  expect(_label(label), findsOneWidget, reason: label);
  final r = tester.getRect(_label(label));
  expect(r.top, greaterThanOrEqualTo(0), reason: label);
  expect(r.bottom, lessThanOrEqualTo(size.height), reason: label);
  expect(r.height, greaterThanOrEqualTo(48), reason: label);
}

/// Nothing up or down to scroll to.
void _fits(WidgetTester tester) {
  for (final s in tester.stateList<ScrollableState>(find.byType(Scrollable))) {
    if (axisDirectionToAxis(s.axisDirection) != Axis.vertical) continue;
    expect(s.position.maxScrollExtent, 0);
  }
}

/// The keypad's words while the phone isn't registered, in view as it opens.
Finder _wontRing() => find
    .textContaining("Calls won't ring on this phone", findRichText: true)
    .hitTestable();

/// What [label] scrolls with on the keypad; null when it stays put.
ScrollPosition? _keypadScroll(WidgetTester tester, String label) =>
    Scrollable.maybeOf(
      tester.element(find.bySemanticsLabel(label)),
      axis: Axis.vertical,
    )?.position;

void main() {
  setUpAll(loadAppFonts);

  for (final phone in _small) {
    final at = '${phone.$1.width.toInt()} x ${phone.$1.height.toInt()}';

    testWidgets('$at: every call control shows, and Hang up stays put', (
      tester,
    ) async {
      final h = tester.ensureSemantics();
      final e = await _app(tester, phone);
      await _ring(tester, e, 'Westgate Supplies');
      await tester.tap(_label('Answer'));
      await _settle(tester);
      for (final c in [
        ...['Mute', 'Keypad', 'Speaker', 'Hold', 'Transfer', 'Add call'],
        'Hang up',
      ]) {
        _inReach(tester, c, phone.$1);
      }
      _fits(tester);
      final hangUp = tester.getRect(_label('Hang up'));
      await tester.tap(_label('Keypad'));
      await _settle(tester);
      for (final c in ['1', 'Star', 'Hash', 'Hide keypad', 'Hang up']) {
        _inReach(tester, c, phone.$1);
      }
      _fits(tester);
      expect(tester.getRect(_label('Hang up')), hangUp);
      await tester.tap(_label('Hash'));
      await _settle(tester);
      expect(tester.getRect(_label('Hang up')), hangUp);
      h.dispose();
      await _end(tester, e);
    }, variant: _both);

    testWidgets('$at: the whole keypad shows, and Call stays put', (
      tester,
    ) async {
      final h = tester.ensureSemantics();
      final e = await _app(tester, phone);
      var call = tester.getRect(_label('Call'));
      final c = ProviderScope.containerOf(
        tester.element(find.byType(KeypadScreen)),
      );
      void all() {
        for (final k in ['1', 'Star', 'Hash', 'Delete', 'Call']) {
          _inReach(tester, k, phone.$1);
        }
        _fits(tester);
        expect(tester.getRect(_label('Call')), call);
      }

      c.read(dialledProvider.notifier).set('0491570737');
      await _settle(tester);
      all();
      // On a call, with the strip back to it.
      await _ring(tester, e, 'Westgate Supplies');
      await tester.tap(_label('Answer'));
      await _settle(tester);
      c.read(routerProvider).go('${Routes.keypad}?add=1');
      await _settle(tester);
      expect(
        tester
            .getSize(
              find.bySemanticsLabel(RegExp('Back to the call')).hitTestable(),
            )
            .height,
        greaterThanOrEqualTo(48),
      );
      // The strip may have moved it; typing doesn't.
      call = tester.getRect(_label('Call'));
      c.read(dialledProvider.notifier).set('0491570737');
      await _settle(tester);
      all();
      h.dispose();
      await _end(tester, e);
    }, variant: _both);

    testWidgets('$at: "Calls won\'t ring" shows, with every key and Call', (
      tester,
    ) async {
      final h = tester.ensureSemantics();
      final e = await _app(tester, phone, notConnected: true);
      expect(_wontRing(), findsOneWidget);
      for (final k in ['1', 'Star', 'Hash', 'Call']) {
        _inReach(tester, k, phone.$1);
      }
      _fits(tester);
      h.dispose();
      await _end(tester, e);
    });

    testWidgets('$at at 200%: who is ringing, Decline and Answer show', (
      tester,
    ) async {
      final h = tester.ensureSemantics();
      final e = await _app(tester, phone, text: 2);
      await _ring(tester, e, 'Westgate Supplies');
      _inReach(tester, 'Decline', phone.$1);
      _inReach(tester, 'Answer', phone.$1);
      _inReach(tester, 'Westgate Supplies', phone.$1);
      expect(
        tester.getRect(_label('Westgate Supplies')).bottom,
        lessThanOrEqualTo(tester.getRect(_label('Answer')).top),
      );
      expect(tester.takeException(), isNull);
      h.dispose();
      await _end(tester, e);
    }, variant: _both);
  }

  // The emergency sheet by itself (no number is typed, nothing is dialled) and
  // the keypad, in the windows with the least room.
  for (final (size, bottom) in const [
    (Size(568, 320), 24.0),
    (Size(640, 360), 24.0),
    (Size(360, 640), 48.0),
  ]) {
    for (final text in [1.0, 1.3, 2.0]) {
      final at =
          '${size.width.toInt()} x ${size.height.toInt()} at '
          '${(text * 100).toInt()}%';

      for (final failed in [false, true]) {
        testWidgets(
          '$at${failed ? ", can't reach VoicePlatform" : ''}: Call and '
          'a row of keys can be reached',
          (tester) async {
            final h = tester.ensureSemantics();
            final e = await _app(
              tester,
              (size, 24, bottom),
              text: text,
              meFailed: failed,
            );
            expect(
              find.byType(MeFailedBanner).evaluate(),
              hasLength(failed ? 1 : 0),
            );
            final c = ProviderScope.containerOf(
              tester.element(find.byType(KeypadScreen)),
            );
            if (failed) {
              await tester.ensureVisible(find.text('Try again'));
              await tester.pump();
              expect(find.text('Try again').hitTestable(), findsOneWidget);
            }
            final was = tester.getRect(find.bySemanticsLabel('Call'));
            final pinned = _keypadScroll(tester, 'Call') == null;
            for (final number in ['', '049157073704915707370491570737']) {
              c.read(dialledProvider.notifier).set(number);
              await _settle(tester);
              expect(tester.takeException(), isNull);
              // Typing never moves it.
              expect(tester.getRect(find.bySemanticsLabel('Call')), was);
              final keys = ['1', '2 ABC', '3 DEF'];
              if (pinned) {
                for (final k in [...keys, 'Call']) {
                  _inReach(tester, k, size);
                }
              }
              for (final row in [
                keys,
                ['Star', '0, hold for plus', 'Hash'],
                if (number.isNotEmpty) ['Delete'],
                ['Call'],
              ]) {
                await tester.ensureVisible(find.bySemanticsLabel(row.first));
                await tester.pump();
                for (final k in row) {
                  expect(_label(k), findsOneWidget, reason: k);
                }
              }
              await tester.tap(_label('Call'));
              await _settle(tester);
              // Empty, Call does nothing; else the call's own screen is up.
              expect(e.activeCalls, hasLength(number.isEmpty ? 0 : 1));
              if (number.isNotEmpty) break;
              _keypadScroll(tester, '1')?.jumpTo(0);
              await tester.pump();
            }
            h.dispose();
            await _end(tester, e);
          },
        );
      }

      testWidgets('$at, not connected: it says that calls won\'t ring, also '
          'on a call, and Call can be reached', (tester) async {
        final h = tester.ensureSemantics();
        final e = await _app(
          tester,
          (size, 24, bottom),
          text: text,
          notConnected: true,
        );
        Future<void> all() async {
          expect(tester.takeException(), isNull);
          expect(_wontRing(), findsOneWidget);
          for (final k in ['1', 'Star', 'Hash', 'Call']) {
            await tester.ensureVisible(find.bySemanticsLabel(k));
            await tester.pump();
            expect(_label(k), findsOneWidget, reason: k);
          }
        }

        await all();
        await _ring(tester, e, 'Westgate Supplies');
        await tester.tap(_label('Answer'));
        await _settle(tester);
        ProviderScope.containerOf(tester.element(find.byType(Navigator).first))
            .read(routerProvider)
            .go('${Routes.keypad}?add=1');
        await _settle(tester);
        await all();
        h.dispose();
        await _end(tester, e);
      });

      testWidgets('$at: "Call 000 now" shows without a scroll', (tester) async {
        final h = tester.ensureSemantics();
        final e = await _app(tester, (size, 24, bottom), text: text);
        unawaited(
          showEmergencySheet(tester.element(find.byType(KeypadScreen)), ''),
        );
        await _settle(tester);
        for (final l in ['Call 000 now', 'Cancel']) {
          _inReach(tester, l, Size(size.width, size.height - bottom));
        }
        expect(tester.takeException(), isNull);
        h.dispose();
        await _end(tester, e);
      }, variant: _both);
    }
  }

  testWidgets("a screen reader hears who is calling, not their initials", (
    tester,
  ) async {
    final h = tester.ensureSemantics();
    final e = await _app(tester, _small.first);
    await _ring(tester, e, 'Westgate Supplies');
    expect(_label('Westgate Supplies'), findsOneWidget);
    expect(find.bySemanticsLabel('WS'), findsNothing);
    await tester.tap(_label('Answer'));
    await _settle(tester);
    expect(find.bySemanticsLabel('WS'), findsNothing);
    h.dispose();
    await _end(tester, e);
  });

  testWidgets('each state of a call is said once, and not again', (
    tester,
  ) async {
    final h = tester.ensureSemantics();
    final e = await _app(tester, _small.first);
    // What the phone would say: a live node that is new or has new words.
    final said = <String>[];
    var last = '';
    void listen() {
      final live = [
        for (final n in tester.semantics.simulatedAccessibilityTraversal())
          if (n.getSemanticsData().flagsCollection.isLiveRegion &&
              n.getSemanticsData().label != 'No number entered')
            n.getSemanticsData().label,
      ];
      final now = live.join('|');
      if (now != last && now.isNotEmpty) said.add(now);
      last = now;
    }

    Future<void> after(Future<void> Function() act) async {
      await tester.runAsync(act);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      // Frame by frame over three seconds, as the timer ticks.
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        listen();
      }
    }

    Future<void> tap(String label) async {
      await tester.tap(_label(label));
      await after(() async {});
    }

    late String id;
    await after(() async => id = await e.call('0491570737'));
    await after(() async => e.remoteRinging(id));
    await after(() async => e.remoteAnswer(id));
    expect(said, ['Calling', 'Ringing', 'Connected']);

    // The keypad, a sheet over the call, and the call's screen opened again.
    await tap('Keypad');
    await tap('Hide keypad');
    await after(() async {
      e.simulateAudioDevices({
        AudioRoute.earpiece,
        AudioRoute.speaker,
        AudioRoute.bluetooth,
      }, route: AudioRoute.bluetooth);
    });
    await tap('Audio: Bluetooth');
    await tester.tapAt(const Offset(100, 60));
    await after(() async {});
    expect(_label('Mute'), findsOneWidget);
    final router = ProviderScope.containerOf(
      tester.element(find.byType(Navigator).first),
    ).read(routerProvider);
    await after(() async => router.go(Routes.keypad));
    await after(() async => router.go(Routes.inCall(id)));
    expect(said, ['Calling', 'Ringing', 'Connected']);

    await tap('Hold');
    await tap('Hold');
    expect(said.skip(3), ['On hold', 'Connected']);
    h.dispose();
    await _end(tester, e);
  }, variant: _both);

  // Lit with the sound in a headset, Speaker said the loudspeaker was on.
  for (final (size, text) in [
    (const Size(375, 667), 1.0),
    (const Size(375, 667), 3.1),
    (const Size(640, 360), 1.0),
    (const Size(640, 360), 3.1),
  ]) {
    testWidgets('${size.width.toInt()} x ${size.height.toInt()} at '
        '${(text * 100).toInt()}%: Speaker is lit for the loudspeaker alone, '
        'and with a list to open it names the route', (tester) async {
      final h = tester.ensureSemantics();
      final e = await _app(tester, (size, 20, 0), text: text);
      await _ring(tester, e, 'Westgate Supplies');
      await tester.tap(_label('Answer'));
      await _settle(tester);

      Future<void> shows(
        AudioRoute route, {
        required String word,
        required String spoken,
        required Tristate toggled,
      }) async {
        final button = find.widgetWithText(CallControl, word);
        await tester.ensureVisible(button);
        await _settle(tester);
        // The details beside the call have the route as well, sideways.
        final words = find.descendant(of: button, matching: find.text(word));
        expect(words.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(words).width,
          lessThanOrEqualTo(96),
          reason: 'cut off',
        );
        expect(
          tester
              .widget<Material>(
                find.descendant(of: button, matching: find.byType(Material)),
              )
              .color,
          route == AudioRoute.speaker
              ? VpCallColours.controlOn
              : VpCallColours.control,
          reason: '$route',
        );
        final said = tester.getSemantics(
          find.descendant(of: button, matching: find.bySemanticsLabel(spoken)),
        );
        expect(said.flagsCollection.isToggled, toggled, reason: '$route');
        expect(tester.takeException(), isNull);
      }

      const plain = {AudioRoute.earpiece, AudioRoute.speaker};
      for (final route in plain) {
        await tester.runAsync(
          () async => e.simulateAudioDevices(plain, route: route),
        );
        await _settle(tester);
        await shows(
          route,
          word: 'Speaker',
          spoken: 'Speaker',
          toggled: route == AudioRoute.speaker
              ? Tristate.isTrue
              : Tristate.isFalse,
        );
      }
      for (final route in AudioRoute.values) {
        await tester.runAsync(
          () async =>
              e.simulateAudioDevices(AudioRoute.values.toSet(), route: route),
        );
        await _settle(tester);
        final name = audioRouteName(route);
        await shows(
          route,
          word: name,
          spoken: 'Audio: $name',
          toggled: Tristate.none,
        );
        await tester.tap(
          find.descendant(
            of: find.widgetWithText(CallControl, name),
            matching: find.byType(InkWell),
          ),
        );
        await _settle(tester);
        expect(find.byIcon(Icons.check), findsOneWidget, reason: name);
        tester.state<NavigatorState>(find.byType(Navigator).first).pop();
        await _settle(tester);
      }
      h.dispose();
      await _end(tester, e);
    }, variant: _both);
  }
}
