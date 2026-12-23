// AppMessages' list states on a phone and in a window that splits (about
// 680 dp): no texts, texts that didn't load, pull down to load again, the
// line picker beside the list, and New message. The whole app with the
// fixture texts in memory; nothing is sent.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/messages/thread_screen.dart';
import 'package:voiceplatform_app/shell/vp_nav_rail.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

final _now = DateTime.utc(2026, 10, 27, 4, 40);
const _phone = Size(390, 844);
const _unfolded = Size(884, 1030);

void _window(WidgetTester t, Size size) {
  t.view.physicalSize = size * 2;
  t.view.devicePixelRatio = 2;
  t.view.padding = const FakeViewPadding(top: artboardStatusBar * 2);
  t.view.viewPadding = const FakeViewPadding(top: artboardStatusBar * 2);
  addTearDown(t.view.reset);
}

Future<void> _openMessages(WidgetTester t) async {
  await t.pumpAndSettle();
  final rail = find.descendant(
    of: find.byType(VpNavRail),
    matching: find.text('Messages'),
  );
  await t.tap(
    rail.evaluate().isNotEmpty
        ? rail
        : find.descendant(
            of: find.byType(VpTabBar),
            matching: find.text('Messages'),
          ),
  );
  await t.pumpAndSettle();
}

/// Pulls the thread list down far enough to load it again.
Future<void> _pullDown(WidgetTester t) async {
  await t.fling(
    find.byKey(const PageStorageKey<String>('messages-threads')),
    const Offset(0, 400),
    1500,
  );
  await t.pumpAndSettle();
}

void main() {
  for (final (name, size) in [('phone', _phone), ('unfolded', _unfolded)]) {
    group('$name:', () {
      testWidgets('no texts says so; pulling down asks again', (t) async {
        _window(t, size);
        final asked = <String?>[];
        await t.pumpWidget(
          await appUnderTest(
            clock: () => _now,
            threads: (line) {
              asked.add(line);
              return const ThreadPage(items: [], unreadTotal: 0);
            },
          ),
        );
        await _openMessages(t);
        expect(find.text('No texts yet.'), findsOneWidget);
        final before = asked.length;
        await _pullDown(t);
        expect(asked.length, greaterThan(before));
        expect(find.text('No texts yet.'), findsOneWidget);
      });

      testWidgets('texts that fail to load say how to try again', (t) async {
        _window(t, size);
        var fail = true;
        await t.pumpWidget(
          await appUnderTest(
            clock: () => _now,
            threads: (line) {
              if (fail) throw StateError('offline');
              return fixtureThreads(lineId: line);
            },
          ),
        );
        await _openMessages(t);
        expect(
          find.text("Messages didn't load. Pull down to try again."),
          findsOneWidget,
        );
        fail = false;
        await _pullDown(t);
        expect(
          find.text("Messages didn't load. Pull down to try again."),
          findsNothing,
        );
        expect(find.text('Olivia Chen'), findsWidgets);
      });

      testWidgets('New message opens the new text page', (t) async {
        _window(t, size);
        await t.pumpWidget(await appUnderTest(clock: () => _now));
        await _openMessages(t);
        await t.tap(find.bySemanticsLabel('New message'));
        await t.pumpAndSettle();
        expect(find.byType(NewMessageScreen), findsOneWidget);
      });
    });
  }

  testWidgets('unfolded: the line picker beside the list filters by line', (
    t,
  ) async {
    _window(t, _unfolded);
    final asked = <String?>[];
    await t.pumpWidget(
      await appUnderTest(
        clock: () => _now,
        threads: (line) {
          asked.add(line);
          return fixtureThreads(lineId: line);
        },
      ),
    );
    await _openMessages(t);
    expect(asked, contains(null));
    final service = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w.runtimeType.toString().startsWith('VpSeg'),
      ),
      matching: find.text('Service mobile'),
    );
    await t.ensureVisible(service);
    await t.pumpAndSettle();
    await t.tap(service);
    await t.pumpAndSettle();
    expect(asked.where((l) => l != null), isNotEmpty);
    expect(find.text('Dana Ho'), findsWidgets);
  });
}
