// The largest text on small phones: the Ends of a merged call keep clear of
// Hang up and leave the callers their names, no word stands alone under the
// crash report line, and an email address breaks only where it may.
import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/screens/me/me_pages.dart';
import 'package:voiceplatform_app/screens/me/me_screen.dart';
import 'package:voiceplatform_app/screens/signin/sign_in_screen.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

/// Size, status bar, bottom inset. The first is an iPhone SE, the second the
/// same with Larger Display.
const _iPhones = [
  (Size(375, 667), 20.0, 0.0),
  (Size(320, 568), 20.0, 0.0),
  (Size(390, 844), 47.0, 34.0),
];
const _androids = [
  (Size(360, 640), 24.0, 48.0),
  (Size(320, 568), 24.0, 48.0),
  (Size(412, 915), 24.0, 24.0),
];

typedef _Phone = (Size, double, double);

/// Every phone at 100, 200 and, on an iPhone, the largest 310 %.
void _everywhere(
  String what,
  Future<void> Function(WidgetTester t, _Phone phone, double text) body, {
  List<double> texts = const [1, 1.35, 2, 3.1],
}) {
  for (final (platform, phones) in [
    (TargetPlatform.iOS, _iPhones),
    (TargetPlatform.android, _androids),
  ]) {
    for (final phone in phones) {
      for (final text in texts) {
        if (text > 2 && platform == TargetPlatform.android) continue;
        final size = phone.$1;
        testWidgets('${size.width.toInt()} x ${size.height.toInt()} at '
            '${(text * 100).round()} %: $what', (t) async {
          _set(t, phone, text);
          await body(t, phone, text);
        }, variant: TargetPlatformVariant.only(platform));
      }
    }
  }
}

void _set(WidgetTester t, _Phone phone, double text) {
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

const _callers = {
  'Jordan Smith': '+61355501999',
  'Priya Shah': '+61355501998',
  'Alexandra Papadopoulos': '+61355501997',
};

/// A merged call with [names], the last one on the screen.
Future<FakeCallEngine> _merged(
  WidgetTester t, [
  List<String> names = const ['Jordan Smith', 'Priya Shah'],
]) async {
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
  for (final (i, name) in names.indexed) {
    final id = e.simulateIncoming(
      remoteNumber: _callers[name]!,
      remoteName: name,
    );
    await _settle(t);
    for (final c in e.activeCalls) {
      if (c.state == CallState.connected) await e.hold(c.id);
    }
    await e.answer(id);
    await _settle(t);
    if (i == 0) continue;
    final merge = find.bySemanticsLabel('Merge');
    await t.ensureVisible(merge);
    await _settle(t);
    await t.tap(merge);
    await _settle(t);
  }
  _page(t).jumpTo(0);
  await _settle(t);
  expect(_ends, findsNWidgets(names.length));
  return e;
}

Future<void> _close(WidgetTester t, FakeCallEngine e) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 2));
  await e.dispose();
}

final _ends = find.bySemanticsLabel(RegExp('^End call with '));
final _hangUp = find.bySemanticsLabel('Hang up');

/// What the Ends scroll in.
ScrollPosition _page(WidgetTester t) =>
    Scrollable.of(t.element(_ends.first), axis: Axis.vertical).position;

Rect _window(WidgetTester t) =>
    t.getRect(find.byWidget(Scrollable.of(t.element(_ends.first)).widget));

/// Closer than this, a finger covers both.
const _apart = 8.0;

/// The words of [text] that are drawn over two lines.
List<String> _broken(RenderParagraph p) {
  final text = p.text.toPlainText(includeSemanticsLabels: false);
  return [
    for (final w in RegExp(r'\S+').allMatches(text))
      if (p
              .getBoxesForSelection(
                TextSelection(baseOffset: w.start, extentOffset: w.end),
              )
              .map((b) => b.top.round())
              .toSet()
              .length >
          1)
        w[0]!,
  ];
}

Iterable<RenderParagraph> _paragraphs(Finder of) => find
    .descendant(of: of, matching: find.byType(RichText), matchRoot: true)
    .evaluate()
    .map((e) => e.renderObject! as RenderParagraph);

/// How each point of the page about deleting an account begins.
const _points = [
  "Your workplace's administrator",
  'Your phone provider',
  'Us, by email',
  'Call and billing',
  'Our record of',
  'What belongs to',
];

/// The text of each drawn line.
List<String> _lines(RenderParagraph p) {
  final text = p.text.toPlainText(includeSemanticsLabels: false);
  final out = <double, StringBuffer>{};
  for (var i = 0; i < text.length; i++) {
    final b = p.getBoxesForSelection(
      TextSelection(baseOffset: i, extentOffset: i + 1),
    );
    if (b.isEmpty) continue;
    (out[b.first.top.roundToDouble()] ??= StringBuffer()).write(text[i]);
  }
  return [for (final l in out.values) l.toString().trim()];
}

void main() {
  setUpAll(loadAppFonts);

  group('a merged call:', () {
    _everywhere('each End is whole and clear of Hang up as it opens', (
      t,
      phone,
      text,
    ) async {
      final e = await _merged(t);
      final round = t.getRect(_hangUp);
      final window = _window(t);
      for (var i = 0; i < 2; i++) {
        final end = t.getRect(_ends.at(i));
        expect(end.height, greaterThan(47.9));
        expect(end.top, greaterThanOrEqualTo(window.top));
        expect(end.bottom, lessThanOrEqualTo(window.bottom), reason: '$end');
        expect(end.inflate(_apart).overlaps(round), isFalse, reason: '$end');
        expect(_ends.at(i).hitTestable(), findsOneWidget);
      }
      expect(t.takeException(), isNull);
      await _close(t, e);
    });

    for (final names in [
      ['Jordan Smith', 'Priya Shah'],
      _callers.keys.toList(),
    ]) {
      _everywhere('scrolled anywhere, no End reaches Hang up '
          '(${names.length} callers)', (t, phone, text) async {
        final e = await _merged(t, names);
        final page = _page(t);
        final round = t.getRect(_hangUp);
        for (var y = 0.0; ; y += 6) {
          page.jumpTo(y.clamp(0, page.maxScrollExtent));
          await t.pump();
          final window = _window(t);
          for (var i = 0; i < names.length; i++) {
            final seen = t.getRect(_ends.at(i)).intersect(window);
            if (seen.width <= 0 || seen.height <= 0) continue;
            expect(
              seen.inflate(_apart).overlaps(round),
              isFalse,
              reason: 'End $i at $y: $seen, Hang up $round',
            );
          }
          if (y >= page.maxScrollExtent) break;
        }
        await _close(t, e);
      });
    }

    _everywhere('both names can be read whole', (t, phone, text) async {
      final e = await _merged(t);
      for (final name in ['Jordan Smith', 'Priya Shah']) {
        final said = _paragraphs(find.textContaining(name))
            .where((p) => p.hasSize)
            .toList();
        expect(said, isNotEmpty);
        for (final p in said) {
          expect(_lines(p).join(' '), contains(name));
          // At ordinary size on a narrow phone, how the call stands may be cut.
          if (text > 1) expect(p.didExceedMaxLines, isFalse, reason: name);
          expect(_broken(p), isEmpty);
        }
      }
      await _close(t, e);
    });

    _everywhere('a long name has two lines at least', (t, phone, text) async {
      final e = await _merged(t, ['Alexandra Papadopoulos', 'Jordan Smith']);
      final p = _paragraphs(find.textContaining('Alexandra')).first;
      final drawn = _lines(p).join(' ');
      expect(drawn, contains('Alexandra'));
      expect(p.didExceedMaxLines, isFalse, reason: drawn);
      expect(_broken(p), isEmpty);
      await _close(t, e);
    }, texts: [1.35, 2, 3.1]);
  });

  group('the crash report line:', () {
    for (final width in [320, 360, 375, 390, 393, 402, 412, 430, 440]) {
      for (final text in [1.0, 2.0, 3.1]) {
        testWidgets(
          '$width wide at ${(text * 100).round()} %: no word alone on '
          'its last line',
          (t) async {
            _set(t, (Size(width.toDouble(), 844), 47, 34), text);
            await t.pumpWidget(
              await appUnderTest(auth: const NotSignedIn(), crashReports: true),
            );
            await t.pumpAndSettle();
            final line = find.text(crashReportsLine);
            await t.ensureVisible(line);
            await t.pumpAndSettle();
            final p = _paragraphs(line).single;
            final lines = _lines(p);
            expect(lines.join(' '), crashReportsLine);
            if (lines.length > 1) {
              expect(
                lines.last.split(' ').length,
                greaterThan(1),
                reason: '$lines',
              );
            }
            expect(_broken(p), isEmpty);
            expect(t.getRect(line).center.dx, closeTo(width / 2, 1));
            expect(t.takeException(), isNull);
          },
          variant: TargetPlatformVariant.only(TargetPlatform.iOS),
        );
      }
    }
  });

  group('Ask to delete my account:', () {
    Future<void> open(WidgetTester t) async {
      await t.pumpWidget(await appUnderTest());
      await t.pumpAndSettle();
      await t.tap(
        find.descendant(of: find.byType(VpTabBar), matching: find.text('Me')),
      );
      await t.pumpAndSettle();
      final row = find.text(askDeleteTitle);
      await t.scrollUntilVisible(
        row,
        150,
        scrollable: find
            .descendant(
              of: find.byType(MeScreen),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: 100,
      );
      await t.ensureVisible(row);
      await t.pumpAndSettle();
      await t.tap(row);
      await t.pumpAndSettle();
      expect(find.byType(AskDeleteScreen), findsOneWidget);
    }

    _everywhere('every point has its dot, no word is broken, and the address '
        'only after the @ or a dot', (t, phone, text) async {
      final h = t.ensureSemantics();
      await open(t);
      final page = find.byType(AskDeleteScreen);
      final scroll = find
          .descendant(of: page, matching: find.byType(Scrollable))
          .first;
      final dotted = <String>{};
      var address = <String>[];
      for (var i = 0; i < 120; i++) {
        for (final p in _paragraphs(page)) {
          final words = p.text.toPlainText(includeSemanticsLabels: false);
          final plain = words.replaceAll('\u200B', '');
          expect(
            _broken(p).where((w) => !w.contains('@')),
            isEmpty,
            reason: plain,
          );
          if (plain.contains(supportEmail)) address = _lines(p);
        }
        for (final start in _points) {
          final point = find.descendant(
            of: page,
            matching: find.textContaining(RegExp('^$start')),
          );
          if (point.evaluate().isEmpty) continue;
          final row = find.ancestor(of: point, matching: find.byType(Row));
          if (row.evaluate().isEmpty) continue;
          final dot = find.descendant(of: row.first, matching: find.text('•'));
          if (dot.evaluate().isNotEmpty) dotted.add(start);
        }
        await t.drag(scroll, const Offset(0, -120));
        await t.pumpAndSettle();
      }
      expect(dotted, _points.toSet());
      final whole = address.join('\n').replaceAll('\u200B', '');
      final pieces = RegExp(
        supportEmail.split('').map(RegExp.escape).join(r'\n?'),
      ).firstMatch(whole)![0]!.split('\n');
      for (final p in pieces.take(pieces.length - 1)) {
        expect(p, matches(RegExp(r'[@.]$')), reason: whole);
      }
      expect(find.bySemanticsLabel(RegExp('•|\u200B')), findsNothing);
      expect(t.takeException(), isNull);
      h.dispose();
    });

    testWidgets('the address is read out and found as it is', (t) async {
      _set(t, _iPhones[1], 3.1);
      final h = t.ensureSemantics();
      await open(t);
      final said = find.bySemanticsLabel(RegExp('Us, by email to '));
      await t.scrollUntilVisible(
        said,
        100,
        scrollable: find
            .descendant(
              of: find.byType(AskDeleteScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(
        t.getSemantics(said).label,
        'Us, by email to $supportEmail, with the subject "Delete my data".',
      );
      h.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });
}
