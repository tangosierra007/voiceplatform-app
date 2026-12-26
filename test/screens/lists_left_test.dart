// What the lists do when they are left and come back to: found by the random
// model (test/model/lists_model_test.dart), each by its name here.
import 'dart:async';
import 'dart:io' show SocketException;

import 'package:dio/dio.dart' show DioException, RequestOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/shell/vp_nav_rail.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

Finder tab(String name) =>
    find.descendant(of: find.byType(VpTabBar), matching: find.text(name));

Finder button(String label) => find.byWidgetPredicate(
  (w) =>
      w is Semantics &&
      w.properties.button == true &&
      w.properties.label == label,
);

Future<void> settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> go(WidgetTester t, Finder f) async {
  await t.tap(f);
  await settle(t);
}

/// The fixture calls, with [missed] of them not seen yet.
class _Missed extends VoicemailServer {
  _Missed(this.missed);
  final int Function() missed;

  @override
  HistoryPage history({String filter = 'all', bool mine = false}) {
    final page = super.history(filter: filter, mine: mine);
    return HistoryPage(
      items: page.items,
      counts: Counts(missed: missed(), voicemail: page.counts.voicemail),
    );
  }
}

void main() {
  testWidgets('missed calls are marked seen once, when a list shows them', (
    t,
  ) async {
    usePhone(t);
    var seen = 0;
    var missed = 0;
    await t.pumpWidget(
      await appUnderTest(
        voicemail: _Missed(() => missed),
        onHistorySeen: () async => seen++,
      ),
    );
    await settle(t);
    final c = ProviderScope.containerOf(t.element(find.byType(VpTabBar)));
    final filters = c.read(recentsFilterProvider.notifier);
    Future<void> fetched() async {
      c.invalidate(historyProvider);
      await settle(t);
      await settle(t);
    }

    await go(t, tab('Recents'));
    expect(seen, 0, reason: 'nothing unseen');
    await go(t, tab('Contacts'));

    missed = 1;
    filters.set(RecentsFilter.voicemail);
    await fetched();
    await go(t, tab('Recents'));
    expect(seen, 0, reason: 'Voicemail lists no missed call');
    await t.ensureVisible(find.text('Mine only'));
    await go(t, find.text('Mine only'));
    expect(seen, 0);
    await t.ensureVisible(find.text('Missed 1'));
    await go(t, find.text('Missed 1'));
    await settle(t);
    expect(seen, 1);

    // The lists on the phone still count it.
    await t.ensureVisible(find.text('All'));
    await go(t, find.text('All'));
    await go(t, tab('Contacts'));
    await go(t, tab('Recents'));
    expect(seen, 1);

    // Another one, and a list that comes after Recents was opened.
    await go(t, tab('Contacts'));
    c.invalidate(historyProvider);
    await go(t, tab('Recents'));
    await settle(t);
    expect(seen, 2);
  });

  testWidgets('a mark that failed goes again at the next opening', (t) async {
    usePhone(t);
    final api = FakeApi({'POST /history/seen': (_) => (503, null)});
    await t.pumpWidget(await appUnderTest(api: api, realHistorySeen: true));
    await settle(t);
    int sent() => api.requests.where((r) => r.path == '/history/seen').length;
    await go(t, tab('Recents'));
    await settle(t);
    expect(sent(), 1);
    await go(t, tab('Contacts'));
    await go(t, tab('Recents'));
    await settle(t);
    expect(sent(), 2);
  });

  testWidgets('leaving Recents for another tab stops the voicemail', (t) async {
    usePhone(t);
    final player = FakeMediaPlayer();
    final voicemail = VoicemailServer();
    await t.pumpWidget(
      await appUnderTest(
        player: player,
        voicemail: voicemail,
        api: FakeApi(voicemail.routes),
      ),
    );
    await settle(t);
    await go(t, tab('Recents'));
    await go(t, find.textContaining('Voicemail').first);
    await go(t, button('Play'));
    expect(player.state.playing, isTrue);
    await go(t, tab('Contacts'));
    expect(player.state.playing, isFalse);
  });

  testWidgets("a voicemail that didn't delete is said at once, not when the "
      'lists have loaded again', (t) async {
    usePhone(t);
    final voicemail = VoicemailServer();
    var asked = 0;
    await t.pumpWidget(
      await appUnderTest(
        voicemail: voicemail,
        api: FakeApi(voicemail.routes),
        // As with no network: tried again and again.
        me: () async =>
            asked++ == 0 ? voicemail.me() : await Completer<Me?>().future,
      ),
    );
    await settle(t);
    await go(t, tab('Recents'));
    await go(t, find.textContaining('Voicemail').first);
    voicemail.failNext = true;
    await go(t, button('Delete'));
    await go(t, find.widgetWithText(TextButton, 'Delete'));
    expect(find.text("It didn't delete. Try again."), findsOneWidget);
  });

  testWidgets('the event stream back after it was lost: what the screen shows '
      'is fetched again', (t) async {
    usePhone(t);
    final streams = <StreamController<ServerEvent>>[];
    var asked = 0;
    await t.pumpWidget(
      await appUnderTest(
        live: LiveEvents(
          connect: () {
            streams.add(StreamController());
            return streams.last.stream;
          },
          poll: (_) async => (items: null, etag: null),
        ),
        threads: (line) {
          asked++;
          return fixtureThreads(lineId: line);
        },
      ),
    );
    await settle(t);
    await go(t, tab('Messages'));
    const snapshot = ServerEvent('presence.snapshot', {'items': <Object?>[]});
    streams.single.add(snapshot);
    await t.pump(const Duration(seconds: 3));
    final before = asked;
    streams.single.addError(StateError('lost'));
    await t.pump(const Duration(seconds: 3));
    streams.last.add(snapshot);
    await t.pump(const Duration(seconds: 3));
    await t.pump();
    expect(streams, hasLength(2));
    expect(asked, before + 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a conversation that didn't load can be tried again", (t) async {
    usePhone(t);
    var fails = true;
    await t.pumpWidget(
      await appUnderTest(
        threadMessages: (id) =>
            fails ? throw StateError('no') : fixtureThreadMessages(id),
      ),
    );
    await settle(t);
    await go(t, tab('Messages'));
    await go(t, find.text('Olivia Chen'));
    expect(find.text("This conversation didn't load."), findsOneWidget);
    fails = false;
    await go(t, find.text('Try again'));
    expect(find.text('Yes please, and do you install?'), findsOneWidget);
  });

  testWidgets("a text whose answer was lost isn't said to have failed", (
    t,
  ) async {
    usePhone(t);
    Object why = const SocketException('gone');
    Future<Object?> fails(SeenRequest _) => Future.error(why);
    await t.pumpWidget(
      await appUnderTest(api: FakeApi({'POST /messages/send': fails})),
    );
    await settle(t);
    await go(t, tab('Messages'));
    await go(t, find.text('Olivia Chen'));
    await t.enterText(find.byType(TextField), 'On my way');
    await settle(t);
    await go(t, button('Send'));
    expect(find.textContaining('This text may have gone.'), findsOneWidget);
    expect(find.textContaining("didn't send"), findsNothing);
    // No connection at all: it didn't.
    why = DioException.connectionError(
      requestOptions: RequestOptions(),
      reason: 'no network',
      error: const SocketException('no network'),
    );
    await go(t, button('Send'));
    expect(find.text("The text didn't send. Try again."), findsOneWidget);
  });

  testWidgets("leaving a call's page stops its voicemail", (t) async {
    usePhone(t);
    final player = FakeMediaPlayer();
    final voicemail = VoicemailServer();
    await t.pumpWidget(
      await appUnderTest(
        player: player,
        voicemail: voicemail,
        api: FakeApi(voicemail.routes),
      ),
    );
    await settle(t);
    await go(t, tab('Recents'));
    await go(t, button('Details for Westgate Supplies'));
    await go(t, button('Play'));
    expect(player.state.playing, isTrue);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(player.state.playing, isFalse);
  });

  testWidgets('folding while a voicemail is being deleted: that it failed is '
      'still said', (t) async {
    usePhone(t);
    final voicemail = VoicemailServer();
    await t.pumpWidget(
      await appUnderTest(voicemail: voicemail, api: FakeApi(voicemail.routes)),
    );
    await settle(t);
    await go(t, tab('Recents'));
    await go(t, find.textContaining('Voicemail').first);
    final answer = voicemail.hold = Completer<void>();
    voicemail.failNext = true;
    await go(t, button('Delete'));
    await go(t, find.widgetWithText(TextButton, 'Delete'));
    t.view.physicalSize = const Size(884, 1030) * t.view.devicePixelRatio;
    await settle(t);
    answer.complete();
    await settle(t);
    expect(find.text("It didn't delete. Try again."), findsOneWidget);
  });

  testWidgets('New message says when the lines to text from did not load, and '
      'tries again', (t) async {
    usePhone(t);
    var fails = true;
    await t.pumpWidget(
      await appUnderTest(
        smsLines: () => fails ? throw StateError('no') : fixtureLines(),
      ),
    );
    await settle(t);
    await go(t, tab('Messages'));
    await go(t, button('New message'));
    expect(find.text("Your numbers to text from didn't load."), findsOneWidget);
    fails = false;
    await go(t, find.text('Try again'));
    expect(find.textContaining("didn't load"), findsNothing);
    expect(find.text('Sales mobile'), findsOneWidget);
  });

  testWidgets('a voicemail whose sound comes after Recents was left stays '
      'silent', (t) async {
    usePhone(t);
    final player = FakeMediaPlayer();
    final voicemail = VoicemailServer();
    final url = Completer<Object?>();
    await t.pumpWidget(
      await appUnderTest(
        player: player,
        voicemail: voicemail,
        api: FakeApi({
          for (final k in voicemail.routes.keys)
            k: k.endsWith('/media-url')
                ? (_) => url.future
                : voicemail.routes[k]!,
        }),
      ),
    );
    await settle(t);
    await go(t, tab('Recents'));
    await go(t, find.textContaining('Voicemail').first);
    await go(t, button('Play'));
    await go(t, tab('Contacts'));
    url.complete({
      'url': '/app/v1/media/x',
      'expiresAt': '2026-10-27T00:15:00Z',
    });
    await settle(t);
    expect(player.state.playing, isFalse);
    expect(voicemail.newCount, 2);
  });

  testWidgets('folding with a call nobody picked beside the list stops its '
      'voicemail', (t) async {
    usePhone(t);
    t.view.physicalSize = const Size(884, 1030) * t.view.devicePixelRatio;
    final player = FakeMediaPlayer();
    final voicemail = VoicemailServer();
    await t.pumpWidget(
      await appUnderTest(
        player: player,
        voicemail: voicemail,
        api: FakeApi(voicemail.routes),
      ),
    );
    await settle(t);
    await go(
      t,
      find.descendant(
        of: find.byType(VpNavRail),
        matching: find.text('Recents'),
      ),
    );
    await settle(t);
    await go(t, button('Play'));
    expect(player.state.playing, isTrue);
    t.view.physicalSize = phoneSize * t.view.devicePixelRatio;
    await settle(t);
    await settle(t);
    expect(player.state.playing, isFalse);
  });

  testWidgets('Back from New message as the text goes: the tabs are still '
      'there', (t) async {
    usePhone(t);
    final answer = Completer<Object?>();
    await t.pumpWidget(
      await appUnderTest(
        platform: 'ios',
        api: FakeApi({'POST /messages/send': (_) => answer.future}),
      ),
    );
    await settle(t);
    await go(t, tab('Messages'));
    await go(t, button('New message'));
    await settle(t);
    await t.enterText(find.byType(TextField).first, '0491 570 006');
    await t.enterText(find.byType(TextField).last, 'On my way');
    await settle(t);
    await go(t, find.text('Send'));
    await t.tap(button('Back'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    answer.complete((
      202,
      {
        'id': 'm',
        'threadId': 'd0000000-0000-4000-8000-000000000001',
        'direction': 'out',
        'at': '2026-10-27T04:00:00Z',
        'kind': 'text',
        'text': 'On my way',
        'status': 'queued',
      },
    ));
    await settle(t);
    await settle(t);
    expect(find.byType(VpTabBar).hitTestable(), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Back on a conversation with nothing under it opens Messages', (
    t,
  ) async {
    usePhone(t);
    await t.pumpWidget(await appUnderTest());
    await settle(t);
    ProviderScope.containerOf(t.element(find.byType(VpTabBar)))
        .read(routerProvider)
        .go('/thread/d0000000-0000-4000-8000-000000000001');
    await settle(t);
    await go(t, button('Back'));
    expect(t.takeException(), isNull);
    expect(find.byType(VpTabBar).hitTestable(), findsOneWidget);
  });
}
