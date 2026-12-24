// VpWordSafeText at large text: how large a name is drawn beside a word that is
// too wide for the room.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/widgets/vp_controls.dart';

/// Each letter of the test font is as wide as the text is high: at 10 px, a word
/// of 10 letters is 100 px wide.
Future<double> _drawnAt(
  WidgetTester t,
  String text, {
  required double scale,
  required double width,
  bool heading = false,
}) async {
  await t.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Center(
          child: SizedBox(
            width: width,
            child: VpWordSafeText(
              text,
              heading: heading,
              maxLines: 2,
              style: const TextStyle(fontFamily: 'FlutterTest', fontSize: 10),
            ),
          ),
        ),
      ),
    ),
  );
  final drawn = t.widget<Text>(
    find.descendant(
      of: find.byType(VpWordSafeText),
      matching: find.byType(Text),
    ),
  );
  return drawn.textScaler!.scale(10) / 10;
}

void main() {
  testWidgets('a name in a list: every word fits, so nothing shrinks', (
    t,
  ) async {
    expect(await _drawnAt(t, 'Sam Example', scale: 2, width: 200), 2);
  });

  testWidgets('a name in a list: a word that fits when smaller is made so', (
    t,
  ) async {
    final at = await _drawnAt(t, 'Sam Abcdefghij', scale: 2, width: 150);
    expect(at, closeTo(1.47, 0.01));
  });

  testWidgets('a name in a list: a word that is too wide at ordinary size too '
      'leaves the text large', (t) async {
    expect(await _drawnAt(t, 'Sam Abcdefghij', scale: 2, width: 90), 2);
    expect(await _drawnAt(t, 'Sam Abcdefghij', scale: 1, width: 90), 1);
    // The next word fits when smaller, and is made so.
    final at = await _drawnAt(t, 'Abcdefgh Abcdefghij', scale: 2, width: 90);
    expect(at, closeTo(1.1, 0.01));
  });

  testWidgets('a heading shrinks as far as it must', (t) async {
    final at = await _drawnAt(
      t,
      'Abcdefghij',
      scale: 2,
      width: 90,
      heading: true,
    );
    expect(at, closeTo(0.88, 0.01));
  });
}
