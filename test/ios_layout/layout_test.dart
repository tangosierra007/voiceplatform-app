// Every screen drawn as an iPhone draws it: sizes, safe areas,
// light and dark, 100% and 200% text. A fault that isn't in
// [knownLayoutFaults] fails.
//
// Tagged: it takes minutes on a small machine, more than the normal suite
// should wait for. Leave it out with `flutter test -x ios-layout`.
//
// The normal run draws the sizes that find the most, to stay quick. All of
// them, light and dark (about ten times as long):
//   flutter test test/ios_layout/layout_test.dart --dart-define=IOS_FULL=true
@Tags(['ios-layout'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/phone.dart';
import 'ios_checks.dart';
import 'ios_devices.dart';
import 'ios_screens.dart';
import 'known_faults.dart';

const _full = bool.fromEnvironment('IOS_FULL');

/// Prints each finding, for docs/ios/SCREENS.md.
const _list = bool.fromEnvironment('IOS_LIST');

typedef _Look = (IosDevice, double, Brightness);

final _looks = <_Look>[
  if (_full)
    for (final d in [...phones, ...wides])
      for (final text in [1.0, 2.0])
        for (final b in Brightness.values) (d, text, b)
  else ...[
    // One change of theme: it redraws everything, so it costs the most.
    (iPhoneSE3, 1, Brightness.light),
    (iPhoneSE3, 2, Brightness.light),
    (iPhone16Pro, 2, Brightness.light),
    (duoOuter, 1, Brightness.light),
    (duoInner, 1, Brightness.light),
    (duoInnerLandscape, 2, Brightness.dark),
    (iPhone16Pro, 1, Brightness.dark),
  ],
];

void main() {
  setUpAll(loadAppFonts);
  final seen = <String>{};
  final done = <String>{};

  for (final screen in iosScreens) {
    testWidgets(
      screen.name,
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        final h = tester.ensureSemantics();
        final stage = Stage(tester);
        final found = <Finding, String>{};
        void add(_Look at, List<Finding> list) {
          for (final f in list) {
            found[f] = '${at.$1}, ${(at.$2 * 100).toInt()}%';
          }
        }

        final first = _looks.first;
        useDevice(tester, first.$1);
        useBrightness(tester, first.$3);
        add(first, await overflowsIn(() => screen.open(stage)));

        _Look? was;
        for (final look in _looks) {
          final (d, text, b) = look;
          final wide = d.width >= 600;
          // The theme fades across, and the tab bar turns into the rail.
          final settles =
              was == null || was.$3 != b || (was.$1.width >= 600) != wide;
          was = look;
          add(
            look,
            await overflowsIn(() async {
              useDevice(tester, d);
              useText(tester, text);
              useBrightness(tester, b);
              await tester.pump();
              if (settles) {
                // An unfolded conversation moves beside the list and back: a
                // page that starts to slide a frame after the size changes.
                await tester.pump(const Duration(milliseconds: 300));
                await tester.pump(const Duration(milliseconds: 300));
                await tester.pump(const Duration(milliseconds: 300));
              }
              await scrollAll(tester, toEnd: false);
            }),
          );
          add(look, [
            ...statusBar(darkTop: screen.ink || b == Brightness.dark),
            ...unsafeControls(tester, d, atEnd: false),
            ...smallTargets(tester, atEnd: false),
            ...badText(tester, d),
            ...unlabelled(tester),
            ...readTwice(tester),
            ...pickedRows(tester),
            ...stiffScrolling(tester),
            ...androidWording(tester),
            if (screen.heading) ...noHeading(tester),
            if (screen.phoneWidth && wide) ...stretched(tester, d),
            if (!wide)
              ...notAtOnce(
                tester,
                text == 1 ? screen.atOnce : screen.atOnceLarge,
              ),
          ]);
          add(look, await overflowsIn(() => scrollAll(tester, toEnd: true)));
          add(look, [
            ...unsafeControls(tester, d, atEnd: true),
            ...smallTargets(tester, atEnd: true),
            ...badText(tester, d),
            ...readTwice(tester),
          ]);
        }
        await stage.end();
        h.dispose();
        resetDevice(tester);

        final fresh = <String>[];
        for (final MapEntry(key: f, value: at) in found.entries) {
          final id = knownLayoutFault(screen.name, f);
          if (id != null) seen.add(id);
          final line = '$f ($at)';
          if (_list) debugPrint('${id ?? 'NEW'} | ${screen.name} | $line');
          if (id == null) fresh.add(line);
        }
        done.add(screen.name);
        expect(fresh, isEmpty, reason: '${screen.name} on iOS');
      },
    );
  }

  tearDownAll(() {
    if (done.length < iosScreens.length) return; // Only some screens ran.
    for (final k in knownLayoutFaults) {
      if (!seen.contains(k.id)) sayFixed(k.id);
    }
  });
}
