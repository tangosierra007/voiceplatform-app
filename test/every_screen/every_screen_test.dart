// Every screen, sheet and dialog of the app, walked from top to end, as small
// and as large as text and windows get. A fault that isn't in [knownFaults]
// fails.
//
// The normal run has the windows that find the most. All of them:
//   flutter test test/every_screen --dart-define=EVERY=true
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/phone.dart';
import 'checks.dart';
import 'known.dart';
import 'screens.dart';

const _every = bool.fromEnvironment('EVERY');
const _list = bool.fromEnvironment('LIST');

/// A window: its size, what the system keeps at the top and the bottom.
class Window {
  const Window(
    this.name,
    this.size, {
    this.top = 24,
    this.bottom = 48,
    this.keys = 0,
  });
  final String name;
  final Size size;
  final double top, bottom;

  /// The keyboard, for the screens with something to type in.
  final double keys;
}

/// A sideways phone too (it is asked to stay upright, and may not), and split
/// windows. Android's largest text is 200%.
const _windows = [
  Window('320 x 568', Size(320, 568)),
  Window('360 x 640', Size(360, 640)),
  Window('360 x 640, typing', Size(360, 640), keys: 260),
  Window('360 x 800', Size(360, 800)),
  Window('412 x 915', Size(412, 915)),
  Window('440 x 956', Size(440, 956)),
  Window('640 x 360, sideways', Size(640, 360), bottom: 24),
  Window('915 x 412, sideways', Size(915, 412), bottom: 24),
  Window('360 x 400, split', Size(360, 400), bottom: 24),
  Window('412 x 366, split', Size(412, 366), bottom: 24),
  Window('600 x 480, split', Size(600, 480), bottom: 24),
  Window('800 x 1280, tablet', Size(800, 1280), bottom: 24),
  Window('1280 x 800, tablet', Size(1280, 800), bottom: 24),
];

const _most = {
  '360 x 640',
  '360 x 640, typing',
  '412 x 366, split',
  '640 x 360, sideways',
};

void main() {
  setUpAll(loadAppFonts);

  for (final screen in appScreens) {
    testWidgets(screen.name, (tester) async {
      final h = tester.ensureSemantics();
      final stage = Stage(tester);
      final found = <String, (Finding, Set<String>)>{};
      void add(String at, Iterable<Finding> list) {
        for (final f in list) {
          final key = '${f.kind} | ${f.what}';
          (found[key] ??= (f, {})).$2.add('$at ${f.detail}');
        }
      }

      void window(Window w) {
        final pad = FakeViewPadding(top: w.top * 2, bottom: w.bottom * 2);
        final keys = w.keys > 0;
        tester.view
          ..devicePixelRatio = 2
          ..physicalSize = w.size * 2
          ..viewInsets = FakeViewPadding(bottom: w.keys * 2)
          ..padding = keys ? FakeViewPadding(top: w.top * 2) : pad
          ..viewPadding = pad;
      }

      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;

      // Opened on an ordinary phone, then the window changes around it.
      window(_windows[3]);
      await overflowsIn(() => screen.open(stage));

      var wide = false;
      for (final w in _windows) {
        if (!_every && !_most.contains(w.name)) continue;
        if (w.keys > 0 && find.byType(EditableText).evaluate().isEmpty) {
          continue;
        }
        for (final text in [1.0, 2.0]) {
          final at = '${w.name} ${(text * 100).round()}%:';
          add(
            at,
            (await overflowsIn(() async {
              window(w);
              tester.platformDispatcher.textScaleFactorTestValue = text;
              await tester.pump();
              await tester.pump();
              if (wide != w.size.width >= 600) {
                wide = !wide;
                await tester.pump(const Duration(seconds: 1));
              }
              final walk = Walk(tester, least: 48);
              await walkDown(
                tester,
                () => add(at, walk.step()),
                along: walk.along,
              );
              add(at, walk.end());
            })),
          );
        }
      }

      // Colours: on an ordinary phone, light and dark, down the page.
      window(_windows[3]);
      tester.platformDispatcher.textScaleFactorTestValue = 1;
      for (final b in Brightness.values) {
        tester.platformDispatcher.platformBrightnessTestValue = b;
        // The theme fades, then what follows it does.
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        await walkDown(
          tester,
          () async => add('${b.name}:', await faintText(tester)),
          most: 5,
        );
      }

      await stage.end();
      h.dispose();

      final fresh = <String>[];
      for (final (f, at) in found.values) {
        final known = knownFaults
            .where((k) => k.covers(screen.name, f))
            .firstOrNull;
        final where = at.length > 6
            ? '${at.take(6).join('; ')}; and ${at.length - 6} more'
            : at.join('; ');
        final line = '${f.kind} | ${f.what} | $where';
        if (_list) {
          debugPrint(
            'FOUND|${known == null ? 'NEW' : 'known'}|'
            '${screen.name}|$line',
            wrapWidth: 4000,
          );
        }
        if (known == null) fresh.add(line);
      }
      if (!_list) expect(fresh, isEmpty, reason: screen.name);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
}
