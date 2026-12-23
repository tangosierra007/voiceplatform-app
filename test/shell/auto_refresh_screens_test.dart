// Gap 10: Recents, voicemail and Messages, with their badges, refresh by
// themselves. Here on the real screens: what is on show is fetched again once
// and stays put meanwhile; the other tabs wait until they are opened.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/screens/messages/thread_screen.dart';
import 'package:voiceplatform_app/screens/recents/recent_detail.dart';
import 'package:voiceplatform_app/screens/recents/voicemail_view.dart';
import 'package:voiceplatform_app/shell/vp_nav_rail.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

/// Longer than the wait for further causes, shorter than the second look
/// after a call.
const _settled = Duration(milliseconds: 2500);

Finder _tab(String label) =>
    find.descendant(of: find.byType(VpTabBar), matching: find.text(label));

Future<void> _pump(WidgetTester t) async {
  await t.runAsync(() => Future<void>.delayed(Duration.zero));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

HistoryEntry _call(int n, {String? number}) => HistoryEntry.fromJson({
  'id': '70000000-0000-4000-8000-${'$n'.padLeft(12, '0')}',
  'at': DateTime.utc(
    2026,
    10,
    27,
    1,
  ).add(Duration(minutes: n)).toIso8601String(),
  'direction': 'incoming',
  'outcome': 'answered',
  'number': number ?? '+61355501${'$n'.padLeft(3, '0')}',
  'name': 'Caller $n',
  'durationSeconds': 60,
});

/// Counts what the app asks for, and can hold an answer back.
class _Server extends VoicemailServer {
  _Server({int calls = 3}) {
    items = [for (var n = calls; n > 0; n--) _call(n)];
  }
  late List<HistoryEntry> items;
  final asked = <String>[];
  int recents = 2;

  int count(String what) => asked.where((a) => a == what).length;

  @override
  HistoryPage history({String filter = 'all', bool mine = false}) {
    asked.add('history');
    return HistoryPage(
      items: [...items],
      counts: Counts(missed: 0, voicemail: newCount),
    );
  }

  @override
  List<VoicemailBox> boxes() {
    asked.add('boxes');
    return super.boxes();
  }

  @override
  List<VoicemailMessage> messages({String? box}) {
    asked.add('voicemail');
    return super.messages(box: box);
  }

  @override
  Me me() {
    asked.add('me');
    final m = super.me().toJson();
    return Me.fromJson({
      ...m,
      'badges': {'recents': recents, 'messages': 1},
    });
  }

  /// The oldest conversation has had a new text, so it's first now.
  bool texted = false;

  ThreadPage threads(String? line) {
    asked.add('threads');
    final page = fixtureThreads(lineId: line);
    if (!texted) return page;
    return ThreadPage(
      items: [page.items.last, ...page.items.take(page.items.length - 1)],
      unreadTotal: page.unreadTotal + 1,
    );
  }
}

class _App {
  _App(this.server, this.engine, this.stream);
  final _Server server;
  final FakeCallEngine engine;
  final StreamController<ServerEvent> stream;

  void badges(int recents, int messages) => stream.add(
    ServerEvent('badges', {'recents': recents, 'messages': messages}),
  );
}

Future<_App> _open(WidgetTester tester, {int calls = 3, Size? window}) async {
  usePhone(tester);
  if (window != null) tester.view.physicalSize = window * 2;
  final server = _Server(calls: calls);
  final engine = FakeCallEngine(
    outgoing: OutgoingScript.manual,
    registerAfter: Duration.zero,
  );
  await engine.start();
  final stream = StreamController<ServerEvent>.broadcast();
  await tester.pumpWidget(
    await appUnderTest(
      status: null,
      engine: engine,
      voicemail: server,
      threads: server.threads,
      api: FakeApi(server.routes),
      player: FakeMediaPlayer(),
      live: LiveEvents(
        connect: () => stream.stream,
        poll: (_) async => (items: null, etag: null),
      ),
    ),
  );
  await _pump(tester);
  return _App(server, engine, stream);
}

void _lifecycle(WidgetTester tester, List<AppLifecycleState> states) {
  for (final s in states) {
    tester.binding.handleAppLifecycleStateChanged(s);
  }
}

void _away(WidgetTester t) => _lifecycle(t, [
  AppLifecycleState.inactive,
  AppLifecycleState.hidden,
  AppLifecycleState.paused,
]);

void _back(WidgetTester t) => _lifecycle(t, [
  AppLifecycleState.hidden,
  AppLifecycleState.inactive,
  AppLifecycleState.resumed,
]);

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a finished call shows in Recents by itself', (tester) async {
    final app = await _open(tester);
    await tester.tap(_tab('Recents'));
    await _pump(tester);
    final id = app.engine.simulateIncoming(remoteNumber: '+61355501004');
    await _pump(tester);
    app.server.items.insert(0, _call(4));
    app.server.recents = 3;
    app.engine.remoteHangup(id);
    await _pump(tester);
    app.server.asked.clear();
    await tester.pump(_settled);
    await _pump(tester);
    expect(find.text('Caller 4'), findsOneWidget);
    expect(app.server.count('history'), 1);
    expect(app.server.count('me'), 1);
    expect(find.bySemanticsLabel(RegExp('^Recents, 3 new')), findsOneWidget);
    // The record is there: no second look.
    await tester.pump(const Duration(seconds: 30));
    expect(app.server.count('history'), 1);
  });

  testWidgets('back in front: only the tab on show is fetched', (tester) async {
    final app = await _open(tester);
    await tester.tap(_tab('Recents'));
    await _pump(tester);
    await tester.tap(_tab('Messages'));
    await _pump(tester);
    app.server.asked.clear();
    _away(tester);
    await tester.pump(const Duration(minutes: 1));
    expect(app.server.asked, isEmpty);
    _back(tester);
    await tester.pump(_settled);
    await _pump(tester);
    expect(app.server.asked..sort(), ['me', 'threads']);
    // Recents was marked stale, so opening it fetches it.
    app.server.asked.clear();
    await tester.tap(_tab('Recents'));
    await _pump(tester);
    expect(app.server.asked, ['history']);
  });

  testWidgets('a badge that moves fetches the list behind it', (tester) async {
    final app = await _open(tester);
    await tester.tap(_tab('Recents'));
    await _pump(tester);
    app.server.asked.clear();
    app.badges(2, 1);
    await tester.pump(_settled);
    await _pump(tester);
    expect(app.server.asked, isEmpty, reason: 'nothing changed');
    app.badges(3, 1);
    await _pump(tester);
    expect(find.bySemanticsLabel(RegExp('^Recents, 3 new')), findsOneWidget);
    await tester.pump(_settled);
    await _pump(tester);
    expect(app.server.asked, ['history']);
  });

  testWidgets('the list keeps its place while it is fetched', (tester) async {
    final app = await _open(tester, calls: 40);
    await tester.tap(_tab('Recents'));
    await _pump(tester);
    await tester.drag(find.text('Caller 36'), const Offset(0, -900));
    await tester.pumpAndSettle();
    final list = tester.state<ScrollableState>(
      find.byType(Scrollable).hitTestable().last,
    );
    final before = list.position.pixels;
    expect(before, greaterThan(500));
    app.badges(3, 1);
    // Every frame through the fetch: rows on show, no spinner.
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Caller '), findsWidgets);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    }
    expect(app.server.count('history'), greaterThan(1));
    expect(list.mounted, isTrue);
    expect(list.position.pixels, before);
  });

  testWidgets('a new voicemail does not take the card from the open one', (
    tester,
  ) async {
    final app = await _open(tester);
    await tester.tap(_tab('Recents'));
    await _pump(tester);
    await tester.tap(find.text('Voicemail 2'));
    await _pump(tester);
    // The newest is open, unasked. It goes, as if a newer one took its
    // place at the top, and comes back below.
    final first = fixtureVoicemails().first;
    final second = fixtureVoicemails()[1];
    app.server.deleted.add(first.id);
    app.badges(1, 1);
    await tester.pump(_settled);
    await _pump(tester);
    bool open(VoicemailMessage m) => find
        .byWidgetPredicate(
          (w) => w is VoicemailPlayerCard && w.message.id == m.id,
        )
        .evaluate()
        .isNotEmpty;
    expect(open(second), isTrue);
    app.server.deleted.clear();
    app.badges(2, 1);
    await tester.pump(_settled);
    await _pump(tester);
    expect(open(second), isTrue, reason: 'still the one being looked at');
  });

  group('unfolded, nothing picked', () {
    Finder rail(String label) =>
        find.descendant(of: find.byType(VpNavRail), matching: find.text(label));

    testWidgets('a new call joins the list, the detail stays', (tester) async {
      final app = await _open(tester, window: const Size(884, 1030));
      await tester.tap(rail('Recents'));
      await _pump(tester);
      String? shown() =>
          tester.widget<RecentDetail>(find.byType(RecentDetail)).entry.name;
      expect(shown(), 'Caller 3');
      app.server.items.insert(0, _call(4));
      app.badges(3, 1);
      await tester.pump(_settled);
      await _pump(tester);
      expect(find.text('Caller 4'), findsOneWidget);
      expect(shown(), 'Caller 3');
    });

    testWidgets('a new text joins the list, the conversation stays', (
      tester,
    ) async {
      final app = await _open(tester, window: const Size(884, 1030));
      await tester.tap(rail('Messages'));
      await _pump(tester);
      String shown() =>
          tester.widget<ThreadView>(find.byType(ThreadView)).threadId;
      final first = fixtureThreads().items.first.id;
      expect(shown(), first);
      app.server.asked.clear();
      app.server.texted = true;
      app.badges(2, 2);
      await tester.pump(_settled);
      await _pump(tester);
      expect(app.server.count('threads'), greaterThan(0));
      expect(shown(), first);
    });
  });
}
