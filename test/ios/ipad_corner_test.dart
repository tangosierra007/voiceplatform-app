// IOS-72. iPadOS lays two round buttons over the bottom right of every iPhone
// app. On an iPad nothing of ours that can be tapped may lie under them, and
// nothing changes on any iPhone or on Android.
import 'package:call_engine/call_engine.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/platform/device_model.dart';
import 'package:voiceplatform_app/screens/me/me_screen.dart';
import 'package:voiceplatform_app/shell/ipad_corner.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:voiceplatform_app/widgets/vp_icons.dart';

import '../ios_layout/ios_checks.dart';
import '../ios_layout/ios_devices.dart';
import '../ios_layout/ios_screens.dart';
import '../support/app_harness.dart';
import '../support/phone.dart';

class _DeviceInfo extends Fake implements DeviceInfoPlugin {
  _DeviceInfo(this.model);
  final String model;

  @override
  Future<IosDeviceInfo> get iosInfo async => IosDeviceInfo.setMockInitialValues(
    name: model,
    systemName: 'iOS',
    systemVersion: '27.3',
    model: model,
    modelName: 'Unknown',
    localizedModel: model,
    freeDiskSize: 1,
    totalDiskSize: 1,
    isPhysicalDevice: true,
    isiOSAppOnMac: false,
    isiOSAppOnVision: false,
    physicalRamSize: 1,
    availableRamSize: 1,
    utsname: IosUtsname.setMockInitialValues(
      sysname: 'Darwin',
      nodename: '',
      release: '',
      version: '',
      machine: 'arm64',
    ),
  );
}

/// The app's window on the iPad Pro 11 inch: upright, turned, and the smallest.
const _tall = Size(417, 1210);
const _turned = Size(417, 834);
const _smallest = Size(375, 486);

/// iPadOS's rotate and full screen buttons, as measured: 49 across, 20 from
/// the right and the bottom, 15 apart.
List<Rect> _theirs(Size window) => [
  for (final right in [20.0, 20.0 + 49 + 15])
    Rect.fromLTWH(
      window.width - right - 49,
      window.height - 20 - 49,
      49,
      49,
    ),
];

void _useWindow(WidgetTester tester, Size size, {double text = 1}) {
  tester.view
    ..physicalSize = size * 2
    ..devicePixelRatio = 2
    ..padding = const FakeViewPadding(top: 24 * 2, bottom: 20 * 2)
    ..viewPadding = const FakeViewPadding(top: 24 * 2, bottom: 20 * 2);
  tester.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> _settle(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

Finder _tab(String label) =>
    find.descendant(of: find.byType(VpTabBar), matching: find.text(label));

void _clear(WidgetTester tester, Finder f, Size window, String what) {
  final ours = tester.getRect(f);
  for (final b in _theirs(window)) {
    expect(ours.overlaps(b), isFalse, reason: '$what at $ours, under $b');
  }
}

/// Where [e] can be seen: what has scrolled out of its list doesn't count.
Rect _seen(WidgetTester tester, Element e) {
  Rect rect(Element x) =>
      tester.getRect(find.byElementPredicate((other) => other == x));
  var at = rect(e);
  e.visitAncestorElements((a) {
    if (a.widget is Scrollable) at = at.intersect(rect(a));
    return true;
  });
  return at.isEmpty ? Rect.zero : at;
}

final _ios = TargetPlatformVariant.only(TargetPlatform.iOS);

void main() {
  setUpAll(loadAppFonts);
  setUp(forgetIpad);
  tearDown(forgetIpad);

  Future<void> on(String model) async =>
      expect(await isIpad(_DeviceInfo(model)), model == 'iPad');

  for (final window in [_tall, _turned, _smallest]) {
    for (final text in [1.0, 2.0]) {
      testWidgets('iPad, ${window.width.round()} x ${window.height.round()} '
          'at ${(text * 100).round()}%: every tab is clear, and Me opens with '
          'a tap in its middle', (tester) async {
        await on('iPad');
        _useWindow(tester, window, text: text);
        await tester.pumpWidget(await appUnderTest());
        await _settle(tester);
        for (final t in AppTab.values) {
          final item = find.ancestor(
            of: _tab(t.label),
            matching: find.byType(InkResponse),
          );
          _clear(tester, item, window, t.label);
        }
        await tester.tap(
          find.ancestor(of: _tab('Me'), matching: find.byType(InkResponse)),
        );
        await _settle(tester);
        expect(find.byType(MeScreen), findsOneWidget);
      }, variant: _ios);
    }
  }

  testWidgets('iPad: the end of Me can be reached above the buttons', (
    tester,
  ) async {
    await on('iPad');
    _useWindow(tester, _smallest);
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    await tester.tap(_tab('Me'));
    await _settle(tester);
    for (final words in ['Sign out', 'Open source licences', 'Privacy policy']) {
      await tester.scrollUntilVisible(
        find.text(words),
        100,
        scrollable: find.byType(Scrollable).hitTestable().first,
      );
      await _settle(tester);
      expect(find.text(words).hitTestable(), findsOneWidget, reason: words);
      _clear(tester, find.text(words), _smallest, words);
    }
  }, variant: _ios);

  testWidgets('iPad, the smallest window: every key and Call can be tapped', (
    tester,
  ) async {
    await on('iPad');
    _useWindow(tester, _smallest);
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    for (final key in ['4', '7', '9', 'Star', '0', 'Hash']) {
      final f = find.bySemanticsLabel(RegExp('^$key( |,|\$)'));
      expect(f.hitTestable(), findsWidgets, reason: key);
    }
    expect(find.bySemanticsLabel('Call').hitTestable(), findsWidgets);
  }, variant: _ios);

  testWidgets("iPad: a conversation's Send", (tester) async {
    await on('iPad');
    _useWindow(tester, _tall);
    await tester.pumpWidget(await appUnderTest());
    await _settle(tester);
    await tester.tap(_tab('Messages'));
    await _settle(tester);
    await tester.tap(find.text('Olivia Chen'));
    await _settle(tester);
    _clear(tester, find.bySemanticsLabel('Send'), _tall, 'Send');
  }, variant: _ios);

  testWidgets("iPad: Transfer's two buttons, and Hang up", (tester) async {
    await on('iPad');
    _useWindow(tester, _tall);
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
        outboundProxy: 'sip:sip.voiceplatform.example:5061;transport=tls',
        displayName: 'Ava Nguyen',
        expiresSeconds: 600,
        instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
      ),
    );
    await tester.pumpWidget(await appUnderTest(engine: e));
    await _settle(tester);
    await tester.runAsync(
      () async => e.simulateIncoming(remoteNumber: '+61491570737'),
    );
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Answer'));
    await _settle(tester);
    _clear(tester, find.bySemanticsLabel('Hang up'), _tall, 'Hang up');
    await tester.tap(find.bySemanticsLabel('Transfer'));
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('^Mia Rossi')));
    await _settle(tester);
    _clear(tester, find.text('Send now'), _tall, 'Send now');
    _clear(tester, find.text('Talk to Mia first'), _tall, 'Talk first');
    await tester.pumpWidget(const SizedBox());
    await e.dispose();
  }, variant: _ios);

  // Each window with its own top inset, and the dots where they then are. The
  // last has none, as nobody has read what iPadOS gives a small window.
  for (final (window, dots) in [
    (
      const IosDevice('the tall window', _tall, dpr: 2, top: 32, bottom: 20),
      const Rect.fromLTRB(20, 42, 63, 66),
    ),
    (
      const IosDevice('the smallest', _smallest, dpr: 2, top: 10, bottom: 20),
      const Rect.fromLTRB(20, 20, 63, 44),
    ),
    (
      const IosDevice('the smallest, no inset', _smallest, dpr: 2),
      const Rect.fromLTRB(20, 20, 63, 44),
    ),
  ]) {
    for (final screen in iosScreens) {
      testWidgets('iPad, $window: ${screen.name} has nothing under the dots', (
        tester,
      ) async {
        await on('iPad');
        final stage = Stage(tester);
        useDevice(tester, window);
        final over = await overflowsIn(() async {
          try {
            await screen.open(stage);
          } on StateError {
            // In the smallest window the row to pick is out of the opener's
            // reach, with this inset or without. The sheet is up by then.
            if (screen.name != 'Transfer' || window.size != _smallest) rethrow;
          }
        });
        final under = <String>{
          for (final f in [
            find.byType(RichText),
            find.byType(VpSvgIcon),
            find.byType(IconButton),
            find.byType(InkResponse),
            find.byType(InkWell),
          ])
            for (final e in f.hitTestable().evaluate())
              if (_seen(tester, e)
                  case final at when at.overlaps(dots))
                '${e.widget is RichText ? (e.widget as RichText).text.toPlainText() : e.widget.runtimeType} at $at',
        };
        await stage.end();
        resetDevice(tester);
        expect(under, isEmpty);
        expect(over, isEmpty, reason: 'no room left');
      }, variant: _ios);
    }
  }

  // An iPhone, an open folding one, one iOS hasn't named yet, and Android.
  for (final (name, model, size) in [
    ('an iPhone', 'iPhone', const Size(402, 874)),
    ('an open folding iPhone', 'iPhone', const Size(669, 951)),
    ('an iPhone as wide as the iPad window', 'iPhone', _tall),
    ('a phone iOS has not named', null, const Size(402, 874)),
  ]) {
    testWidgets('$name: the same insets, and nothing added', (tester) async {
      if (model != null && defaultTargetPlatform == TargetPlatform.iOS) {
        await on(model);
      }
      _useWindow(tester, size);
      late MediaQueryData outside, inside;
      final child = Builder(
        builder: (c) {
          inside = MediaQuery.of(c);
          return const SizedBox();
        },
      );
      await tester.pumpWidget(
        Builder(
          builder: (c) {
            outside = MediaQuery.of(c);
            return IpadCorner(child: child);
          },
        ),
      );
      expect(inside, outside);
      expect(
        find.descendant(
          of: find.byType(IpadCorner),
          matching: find.byType(MediaQuery),
        ),
        findsNothing,
      );
    }, variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android}));
  }

  testWidgets('iPad: the keyboard takes the place of the room', (tester) async {
    await on('iPad');
    _useWindow(tester, _tall);
    late MediaQueryData inside;
    Future<void> pump() => tester.pumpWidget(
      IpadCorner(
        child: Builder(
          builder: (c) {
            inside = MediaQuery.of(c);
            return const SizedBox();
          },
        ),
      ),
    );
    await pump();
    expect((inside.padding.bottom, inside.viewPadding.bottom), (74, 74));
    expect((inside.padding.top, inside.viewPadding.top), (60, 60));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300 * 2);
    await pump();
    await tester.pump();
    expect((inside.padding.bottom, inside.viewPadding.bottom), (0, 74));
  }, variant: _ios);

  testWidgets('an answer that comes after the first screen changes nothing', (
    tester,
  ) async {
    _useWindow(tester, _tall);
    late double bottom;
    Widget app() => IpadCorner(
      child: Builder(
        builder: (c) {
          bottom = MediaQuery.viewPaddingOf(c).bottom;
          return const SizedBox();
        },
      ),
    );
    await tester.pumpWidget(app());
    await on('iPad');
    await tester.pumpWidget(app());
    expect(bottom, 20);
  }, variant: _ios);
}
