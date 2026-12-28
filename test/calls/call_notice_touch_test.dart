// The notice at the top of a call screen ("Couldn't hang up"): a touch on it goes
// no further, and it never covers Hang up, or Answer and Decline.
import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/calls_together.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/screens/calls/call_widgets.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

/// Size, status bar, bottom inset.
const _phones = [
  (Size(320, 568), 20.0, 0.0),
  (Size(375, 667), 20.0, 0.0),
  (Size(390, 844), 47.0, 34.0),
  (Size(360, 640), 24.0, 48.0),
  (Size(568, 320), 0.0, 21.0),
  (Size(640, 360), 24.0, 24.0),
];
const _small = (Size(320, 568), 20.0, 0.0);
const _texts = [1.0, 1.31, 2.0, 3.1];

/// The longest there is among them.
const _notices = [hangUpRefused, holdRefused, mergeHiddenNumber];

final _both = TargetPlatformVariant(const {
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void _set(WidgetTester t, (Size, double, double) phone, double text) {
  final (size, top, bottom) = phone;
  final pad = FakeViewPadding(top: top, bottom: bottom);
  t.view
    ..devicePixelRatio = 1
    ..physicalSize = size
    ..padding = pad
    ..viewPadding = pad;
  t.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 600));
  await t.pump();
}

Future<FakeCallEngine> _app(WidgetTester t) async {
  final e = FakeCallEngine(
    outgoing: OutgoingScript.manual,
    registerAfter: Duration.zero,
  );
  await e.start();
  await e.register(
    const SipAccount(
      authUsername: 'mock-202',
      password: 'test-password',
      domain: 'sip.demo-co.example',
      outboundProxy: 'sips:edge.example.test:5061',
      displayName: 'Ava Nguyen',
      expiresSeconds: 600,
      instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
    ),
  );
  await t.pumpWidget(await appUnderTest(engine: e));
  await _settle(t);
  return e;
}

Future<String> _up(WidgetTester t, FakeCallEngine e, String name, int n) async {
  final id = e.simulateIncoming(
    remoteNumber: '+6135550199$n',
    remoteName: name,
  );
  await _settle(t);
  for (final c in e.activeCalls) {
    if (c.state == CallState.connected) await e.hold(c.id);
  }
  await e.answer(id);
  await _settle(t);
  return id;
}

/// Jordan Smith and Priya Shah in one call.
Future<FakeCallEngine> _merged(WidgetTester t) async {
  final e = await _app(t);
  await _up(t, e, 'Jordan Smith', 8);
  await _up(t, e, 'Priya Shah', 9);
  final merge = find.bySemanticsLabel('Merge');
  await t.ensureVisible(merge);
  await _settle(t);
  await t.tap(merge);
  await _settle(t);
  Scrollable.of(t.element(_ends.first), axis: Axis.vertical).position.jumpTo(0);
  await _settle(t);
  return e;
}

Future<void> _say(WidgetTester t, String text) async {
  ProviderScope.containerOf(t.element(find.byType(CallScaffold)))
      .read(callNoticeProvider.notifier)
      .say(text);
  await t.pump();
}

/// The bar, border and all.
Rect _bar(WidgetTester t, String text) => t.getRect(
  find.ancestor(of: find.text(text), matching: find.byType(DecoratedBox)).first,
);

Future<void> _close(WidgetTester t, FakeCallEngine e) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 5));
  await e.dispose();
}

final _ends = find.bySemanticsLabel(RegExp('^End call with '));

Map<String, (CallState, bool)> _calls(FakeCallEngine e) => {
  for (final c in e.activeCalls) c.id: (c.state, c.muted),
};

void main() {
  setUpAll(loadAppFonts);

  // Fault A of the review of the largest text.
  for (final text in _texts) {
    testWidgets('$text: a tap on what the notice says ends nobody', (t) async {
      _set(t, _small, text);
      final e = await _merged(t);
      await _say(t, hangUpRefused);
      await t.tapAt(t.getCenter(find.text(hangUpRefused)));
      await _settle(t);
      expect(e.activeCalls, hasLength(2));
      await _close(t, e);
    }, variant: _both);
  }

  for (final text in _texts) {
    testWidgets('$text: a tap anywhere on it changes nothing, and once it has '
        'gone End works again', (t) async {
      _set(t, _small, text);
      final e = await _merged(t);
      final before = _calls(e);
      await _say(t, mergeHiddenNumber);
      final bar = _bar(t, mergeHiddenNumber).deflate(1);
      final router = ProviderScope.containerOf(
        t.element(find.byType(CallScaffold)),
      ).read(routerProvider);
      String here() => router.routerDelegate.currentConfiguration.uri.path;
      final was = here();
      for (var y = bar.top; y <= bar.bottom; y += 12) {
        for (var x = bar.left; x <= bar.right; x += 20) {
          await t.tapAt(Offset(x, y));
        }
      }
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump();
      expect(_calls(e), before);
      expect(here(), was);
      await t.pump(CallNotice.shownFor);
      await _settle(t);
      expect(find.text(mergeHiddenNumber), findsNothing);
      await t.tap(_ends.first);
      await _settle(t);
      expect(e.activeCalls, hasLength(1));
      await _close(t, e);
    }, variant: _both);
  }

  for (final phone in _phones) {
    final at = '${phone.$1.width.toInt()} x ${phone.$1.height.toInt()}';
    for (final text in _texts) {
      testWidgets('$at at $text: it is all there, and clear of the buttons at '
          'the bottom', (t) async {
        _set(t, phone, text);
        final e = await _app(t);
        final id = e.simulateIncoming(
          remoteNumber: '+61355501998',
          remoteName: 'Jordan Smith',
        );
        await _settle(t);

        Future<void> clear(List<String> buttons) async {
          for (final notice in _notices) {
            await _say(t, notice);
            final bar = _bar(t, notice), words = t.getRect(find.text(notice));
            for (final b in buttons) {
              final button = t.getRect(find.bySemanticsLabel(b));
              expect(bar.overlaps(button), isFalse, reason: '$b: $bar $button');
              expect(find.bySemanticsLabel(b).hitTestable(), findsOneWidget);
            }
            expect(bar.height, lessThan(phone.$1.height / 1.5));
            final p = t.renderObject(find.text(notice)) as RenderBox;
            expect(
              p.getMaxIntrinsicHeight(words.width),
              lessThanOrEqualTo(words.height + 0.5),
              reason: 'cut off: $notice',
            );
          }
        }

        await clear(['Answer', 'Decline', 'To voicemail']);
        await e.answer(id);
        await _settle(t);
        await clear(['Hang up']);
        await t.tap(find.bySemanticsLabel('Hang up'));
        await _settle(t);
        expect(e.activeCalls, isEmpty);
        expect(t.takeException(), isNull);
        await _close(t, e);
      }, variant: _both);
    }
  }

  testWidgets('over Transfer too, with the keyboard up on its side', (t) async {
    _set(t, (const Size(568, 320), 0, 21), 1);
    final e = await _app(t);
    final id = await _up(t, e, 'Jordan Smith', 8);
    ProviderScope.containerOf(t.element(find.byType(CallScaffold)))
        .read(routerProvider)
        .push(Routes.transfer(id))
        .ignore();
    await _settle(t);
    t.view.viewInsets = const FakeViewPadding(bottom: 180);
    await _settle(t);
    expect(find.byType(TransferScreen), findsOneWidget);
    ProviderScope.containerOf(t.element(find.byType(TransferScreen)))
        .read(callNoticeProvider.notifier)
        .say(transferRefused);
    await t.pump();
    final words = t.getRect(find.text(transferRefused).last);
    expect(words.height, greaterThanOrEqualTo(20));
    await t.tapAt(words.center);
    await _settle(t);
    expect(find.byType(TransferScreen), findsOneWidget);
    expect(e.activeCalls, hasLength(1));
    await _close(t, e);
  }, variant: _both);
}
