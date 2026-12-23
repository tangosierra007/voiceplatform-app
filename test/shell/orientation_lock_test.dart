// Phones stay upright; folding phones (unfolded) and tablets turn (TJ,
// 23 Dec 2026, for 1.0.10). The rule by the window's shorter side, what the
// app asks Android for as the window changes (fold, unfold, turning), and
// the ask before the first frame.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/shell/layout.dart';
import 'package:voiceplatform_app/shell/orientation_lock.dart';

import '../support/app_harness.dart';

const portrait = ['portraitUp'];
const free = <String>[];

const phone = Size(390, 844);
const a53 = Size(412, 915);
const cover = Size(368, 904); // a folding phone's cover screen
const unfolded = Size(884, 1030);
const tablet = Size(1280, 800);

/// The window at [size] dp, 2x.
void useWindow(WidgetTester tester, Size size) {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

Future<void> resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size * 2;
  await tester.pump();
}

/// Every orientation ask, in order, as the platform channel gets it
/// (`portraitUp`, ...; empty is no lock).
List<List<String>> recordAsks(WidgetTester tester) {
  final asks = <List<String>>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'SystemChrome.setPreferredOrientations') {
      asks.add([
        for (final o in call.arguments as List) (o as String).split('.').last,
      ]);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return asks;
}

Future<void> pumpLock(WidgetTester tester) =>
    tester.pumpWidget(const OrientationLock(child: SizedBox.expand()));

void main() {
  group('the rule', () {
    for (final (size, upright) in [
      (const Size(360, 800), true),
      (phone, true),
      (a53, true),
      (const Size(915, 412), true), // the same phone turned sideways
      (cover, true),
      (const Size(599, 960), true),
      (const Size(600, 960), false),
      (const Size(960, 600), false),
      (unfolded, false),
      (const Size(1030, 884), false),
      (tablet, false),
    ]) {
      test('${size.width.toInt()} x ${size.height.toInt()}: '
          '${upright ? 'portrait only' : 'free'}', () {
        expect(
          orientationsFor(size),
          upright ? [DeviceOrientation.portraitUp] : isEmpty,
        );
      });
    }

    test('no window size yet: nothing to ask', () {
      expect(orientationsFor(Size.zero), isNull);
    });

    test('the line is the wide layout\'s, 600 dp', () {
      expect(portraitLockBelow, 600);
      expect(portraitLockBelow, wideLayoutMinWidth);
    });
  });

  group('what the app asks', () {
    testWidgets('a phone: portrait, once', (tester) async {
      useWindow(tester, a53);
      final asks = recordAsks(tester);
      await pumpLock(tester);
      await pumpLock(tester);
      expect(asks, [portrait]);
    });

    testWidgets('a phone already sideways: portrait', (tester) async {
      useWindow(tester, const Size(915, 412));
      final asks = recordAsks(tester);
      await pumpLock(tester);
      expect(asks, [portrait]);
    });

    testWidgets('a phone turning asks nothing new', (tester) async {
      useWindow(tester, phone);
      final asks = recordAsks(tester);
      await pumpLock(tester);
      await resize(tester, const Size(844, 390));
      await resize(tester, phone);
      expect(asks, [portrait]);
    });

    testWidgets('unfolded or a tablet: free, and turning asks nothing new', (
      tester,
    ) async {
      useWindow(tester, unfolded);
      final asks = recordAsks(tester);
      await pumpLock(tester);
      await resize(tester, const Size(1030, 884));
      await resize(tester, tablet);
      await resize(tester, const Size(800, 1280));
      expect(asks, [free]);
    });

    testWidgets('fold, unfold, fold: portrait, free, portrait', (
      tester,
    ) async {
      useWindow(tester, cover);
      final asks = recordAsks(tester);
      await pumpLock(tester);
      await resize(tester, unfolded);
      await resize(tester, cover);
      expect(asks, [portrait, free, portrait]);
    });

    testWidgets('a window with no size yet asks nothing', (tester) async {
      useWindow(tester, Size.zero);
      final asks = recordAsks(tester);
      await pumpLock(tester);
      expect(asks, isEmpty);
      await resize(tester, phone);
      expect(asks, [portrait]);
    });
  });

  group('before the first frame', () {
    testWidgets('a phone: portrait', (tester) async {
      useWindow(tester, const Size(915, 412));
      final asks = recordAsks(tester);
      await askStartOrientation();
      expect(asks, [portrait]);
    });

    testWidgets('unfolded: free', (tester) async {
      useWindow(tester, unfolded);
      final asks = recordAsks(tester);
      await askStartOrientation();
      expect(asks, [free]);
    });

    testWidgets('no window size yet: nothing', (tester) async {
      useWindow(tester, Size.zero);
      final asks = recordAsks(tester);
      await askStartOrientation();
      expect(asks, isEmpty);
    });
  });

  group('the whole app', () {
    testWidgets('on a phone it asks for portrait', (tester) async {
      useWindow(tester, a53);
      final asks = recordAsks(tester);
      await tester.pumpWidget(await appUnderTest());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(asks, [portrait]);
    });

    testWidgets('unfolded it leaves turning free; folded, portrait', (
      tester,
    ) async {
      useWindow(tester, unfolded);
      final asks = recordAsks(tester);
      await tester.pumpWidget(await appUnderTest());
      await tester.pumpAndSettle();
      await resize(tester, cover);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(asks, [free, portrait]);
    });
  });
}
