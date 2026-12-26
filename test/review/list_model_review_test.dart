// Review of the lists model's fixes: what is said of a text, what a poor network
// costs, what stops a voicemail and what counts as seen.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' hide Headers;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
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
Finder rail(String name) =>
    find.descendant(of: find.byType(VpNavRail), matching: find.text(name));
Finder button(Pattern label) => find.byWidgetPredicate(
  (w) =>
      w is Semantics &&
      w.properties.button == true &&
      w.properties.label != null &&
      label.allMatches(w.properties.label!).isNotEmpty,
);

Future<void> settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> go(WidgetTester t, Finder f) async {
  await t.tap(f);
  await settle(t);
}

class SlowPlayer extends FakeMediaPlayer {
  Completer<void>? loading;
  @override
  Future<void> open(Uri url, Map<String, String> headers) async {
    // As just_audio: another one being opened ends this one with an error.
    loading?.completeError(StateError('Loading interrupted'));
    loading = null;
    if (opened.isEmpty) {
      final l = loading = Completer<void>();
      opened.add((url, headers));
      return l.future;
    }
    return super.open(url, headers);
  }
}

/// A platform that does [act] with each connection's first request.
Future<Object> sendTo(
  Future<void> Function(Socket s) act, {
  bool tls = false,
  bool shut = false,
  Duration receive = const Duration(milliseconds: 400),
}) async {
  final server = await ServerSocket.bind('127.0.0.1', 0);
  final port = server.port;
  server.listen((s) {
    var first = true;
    s.listen((_) {
      if (first) {
        first = false;
        unawaited(act(s));
      }
    }, onError: (_) {});
  });
  if (shut) await server.close();
  final dio = Dio(
    BaseOptions(
      baseUrl: '${tls ? 'https' : 'http'}://127.0.0.1:$port',
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: receive,
    ),
  );
  try {
    await AppApi(dio).messages.postMessagesSend(
      body: const SendInput(
        lineId: 'd0000000-0000-4000-8000-000000000001',
        to: '0491570006',
        text: 'x',
      ),
    );
    return 'sent';
  } catch (e) {
    return e;
  } finally {
    dio.close(force: true);
    if (!shut) await server.close();
  }
}

Future<void> Function(Socket) answer(int status, String body) => (s) async {
  s.write(
    'HTTP/1.1 $status X\r\ncontent-type: application/json\r\ncontent-length: ${utf8.encode(body).length}\r\nconnection: close\r\n\r\n$body',
  );
  await s.flush();
  await s.close();
};

void main() {
  setUpAll(loadAppFonts);

  group('what is said of a text', () {
    const err = '{"error":"x","message":"x"}';
    for (final (what, may, act, tls, shut)
        in <(String, bool, Future<void> Function(Socket), bool, bool)>[
          ('no connection', false, (s) async {}, false, true),
          (
            'a wifi page with its own certificate',
            false,
            answer(200, '{}'),
            true,
            false,
          ),
          (
            'cut off after the request',
            true,
            (s) async => s.destroy(),
            false,
            false,
          ),
          ('no answer', true, (s) async {}, false, false),
          (
            '202 that this app cannot read',
            true,
            answer(202, '{"id":1}'),
            false,
            false,
          ),
          ('202 that is no JSON', true, answer(202, '<html>'), false, false),
          ('400', false, answer(400, err), false, false),
          ('403', false, answer(403, err), false, false),
          ('408', false, answer(408, err), false, false),
          ('422', false, answer(422, err), false, false),
          ('429', false, answer(429, err), false, false),
          ('500', true, answer(500, err), false, false),
          ('502', true, answer(502, '<html>'), false, false),
          ('503', false, answer(503, err), false, false),
          ('504', true, answer(504, '<html>'), false, false),
        ]) {
      test(what, () async {
        HttpOverrides.global = null;
        final e = await sendTo(act, tls: tls, shut: shut);
        expect(
          sendFailedText(e).contains('may have gone'),
          may,
          reason: '$e ${e is DioException ? e.error.runtimeType : ''}',
        );
      });
    }
  });

  testWidgets('a call missed with Recents behind it is not marked seen', (
    t,
  ) async {
    usePhone(t);
    var seen = 0;
    final e = FakeCallEngine(registerAfter: Duration.zero);
    await e.start();
    await t.pumpWidget(
      await appUnderTest(engine: e, onHistorySeen: () async => seen++),
    );
    await settle(t);
    await go(t, tab('Recents'));
    expect(seen, 1);
    late String id;
    await t.runAsync(
      () async => id = e.simulateIncoming(remoteNumber: '+61491570737'),
    );
    await settle(t);
    await settle(t);
    await t.runAsync(() async => e.remoteHangup(id));
    await settle(t);
    await settle(t);
    expect(tab('Recents').hitTestable(), findsOneWidget);
    expect(seen, 1);
    await t.pumpWidget(const SizedBox());
    await e.dispose();
  });

  for (final (how, away) in [
    ('gone before its screen could show', false),
    ('missed while the app was behind another', true),
  ]) {
    testWidgets('a call $how: the next opening of Recents marks it seen', (
      t,
    ) async {
      usePhone(t);
      var seen = 0;
      final e = FakeCallEngine(registerAfter: Duration.zero);
      await e.start();
      await t.pumpWidget(
        await appUnderTest(engine: e, onHistorySeen: () async => seen++),
      );
      await settle(t);
      await go(t, tab('Recents'));
      expect(seen, 1);
      void state(AppLifecycleState s) =>
          t.binding.handleAppLifecycleStateChanged(s);
      if (away) {
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.hidden);
        state(AppLifecycleState.paused);
      }
      // With no frame in between.
      await t.runAsync(() async {
        final id = e.simulateIncoming(remoteNumber: '+61491570737');
        await Future<void>.delayed(Duration.zero);
        e.remoteHangup(id);
        await Future<void>.delayed(Duration.zero);
      });
      if (away) {
        state(AppLifecycleState.hidden);
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.resumed);
      }
      await settle(t);
      // The refresh after the call brings it.
      await t.pump(const Duration(seconds: 3));
      await settle(t);
      expect(tab('Recents').hitTestable(), findsOneWidget);
      expect(seen, 1);
      await go(t, tab('Keypad'));
      await go(t, tab('Recents'));
      expect(seen, 2);
      await t.pumpWidget(const SizedBox());
      await e.dispose();
    });
  }

  Future<(FakeMediaPlayer, VoicemailServer)> voicemails(
    WidgetTester t, {
    FakeMediaPlayer? with_,
    bool wide = false,
    Map<String, Object? Function(SeenRequest)> more = const {},
    FakeCallEngine? engine,
    bool lock = false,
  }) async {
    usePhone(t);
    if (wide) {
      t.view.physicalSize = const Size(884, 1030) * t.view.devicePixelRatio;
    }
    final player = with_ ?? FakeMediaPlayer();
    final voicemail = VoicemailServer();
    await t.pumpWidget(
      await appUnderTest(
        player: player,
        voicemail: voicemail,
        engine: engine,
        api: FakeApi({...voicemail.routes, ...more}),
      ),
    );
    await settle(t);
    await go(t, wide ? rail('Recents') : tab('Recents'));
    await settle(t);
    return (player, voicemail);
  }

  testWidgets(
    "unfolded: a tap on the call already beside the list doesn't stop its voicemail",
    (t) async {
      final (player, _) = await voicemails(t, wide: true);
      await go(t, button('Play'));
      expect(player.state.playing, isTrue);
      await go(t, find.textContaining('Westgate Supplies').first);
      await settle(t);
      expect(button('Pause'), findsOneWidget);
      expect(player.state.playing, isTrue);
    },
  );

  testWidgets(
    'another voicemail played while one loads: nothing is said to have failed',
    (t) async {
      final (player, _) = await voicemails(t, with_: SlowPlayer());
      await go(t, find.textContaining('Voicemail').first);
      await go(t, button('Play'));
      await go(t, find.textContaining('Chris Doyle').first);
      await go(t, button('Play'));
      await settle(t);
      expect(player.state.playing, isTrue);
      expect(find.textContaining("didn't play"), findsNothing);
    },
  );

  testWidgets(
    'a voicemail that fails to load after Recents was left: nothing is said',
    (t) async {
      final url = Completer<Object?>();
      final v = VoicemailServer();
      final (_, _) = await voicemails(
        t,
        more: {
          for (final k in v.routes.keys)
            if (k.endsWith('/media-url')) k: (_) => url.future,
        },
      );
      await go(t, find.textContaining('Voicemail').first);
      await go(t, button('Play'));
      await go(t, tab('Contacts'));
      url.complete((500, {'error': 'x', 'message': 'x'}));
      await settle(t);
      expect(find.textContaining("didn't play"), findsNothing);
    },
  );

  testWidgets('the phone locked or the app in the background: it plays on', (
    t,
  ) async {
    final (player, _) = await voicemails(t);
    await go(t, find.textContaining('Voicemail').first);
    await go(t, button('Play'));
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
      await t.pump(const Duration(milliseconds: 100));
      expect(player.state.playing, isTrue, reason: '$s');
    }
    await settle(t);
    expect(player.state.playing, isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a call comes while a new text goes: it is not offered again', (
    t,
  ) async {
    usePhone(t);
    final e = FakeCallEngine(registerAfter: Duration.zero);
    await e.start();
    final reply = Completer<Object?>();
    await t.pumpWidget(
      await appUnderTest(
        engine: e,
        api: FakeApi({'POST /messages/send': (_) => reply.future}),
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
    late String id;
    await t.runAsync(
      () async => id = e.simulateIncoming(remoteNumber: '+61491570737'),
    );
    await settle(t);
    reply.complete((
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
    await t.runAsync(() async => e.remoteHangup(id));
    await settle(t);
    await settle(t);
    expect(
      find.text('On my way').hitTestable(),
      findsNothing,
      reason:
          '${t.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}',
    );
    await t.pumpWidget(const SizedBox());
    await e.dispose();
  });

  group('the words', () {
    for (final size in const [Size(360, 640), Size(412, 366), Size(640, 360)]) {
      for (final text in [1.0, 2.0]) {
        testWidgets('$size at $text', (t) async {
          final h = t.ensureSemantics();
          usePhone(t);
          t.view.physicalSize = size * t.view.devicePixelRatio;
          t.platformDispatcher.textScaleFactorTestValue = text;
          addTearDown(t.platformDispatcher.clearAllTestValues);
          await t.pumpWidget(
            await appUnderTest(
              threadMessages: (_) => throw StateError('no'),
              smsLines: () => throw StateError('no'),
              api: FakeApi({
                'POST /messages/send': (_) =>
                    Future<Object?>.error(const SocketException('gone')),
              }),
            ),
          );
          await settle(t);
          ProviderScope.containerOf(t.element(find.byType(Navigator).first))
              .read(routerProvider)
              .go('/thread/d0000000-0000-4000-8000-000000000001');
          await settle(t);
          expect(t.takeException(), isNull);
          await t.ensureVisible(find.text('Try again'));
          await t.pump();
          final again = t.getSemantics(find.text('Try again'));
          expect(again.rect.height, greaterThanOrEqualTo(48));
          await t.enterText(find.byType(TextField), 'On my way');
          await settle(t);
          await t.ensureVisible(button('Send'));
          await go(t, button('Send'));
          expect(t.takeException(), isNull);
          final said = find.textContaining('may have gone');
          expect(said, findsOneWidget);
          final p = t.renderObject<RenderParagraph>(
            find.descendant(of: said, matching: find.byType(RichText)),
          );
          expect(p.didExceedMaxLines, isFalse);
          expect(
            t
                .getSemantics(said)
                .getSemanticsData()
                .flagsCollection
                .isLiveRegion,
            isTrue,
            reason: 'live region',
          );
          ProviderScope.containerOf(t.element(find.byType(Navigator).first))
              .read(routerProvider)
              .go('/new-message');
          await settle(t);
          expect(t.takeException(), isNull);
          h.dispose();
        });
      }
    }
  });

  testWidgets('an office is not back in the same second', (t) async {
    usePhone(t);
    var asked = 0;
    final streams = <StreamController<ServerEvent>>[];
    await t.pumpWidget(
      await appUnderTest(
        refreshSpread: const Duration(seconds: 7),
        live: LiveEvents(
          connect: () => (streams..add(StreamController())).last.stream,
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
    streams.last.add(snapshot);
    await t.pump(const Duration(seconds: 3));
    final before = asked;
    Future<void> lost() async {
      unawaited(streams.last.close());
      for (var i = 0; i < 3; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      streams.last.add(snapshot);
      await t.pump();
    }

    Future<void> seconds(int n) async {
      for (var i = 0; i < n; i++) {
        await t.pump(const Duration(seconds: 1));
      }
    }

    await lost();
    await seconds(6);
    expect(asked, before);
    await seconds(4);
    expect(asked, before + 1);
    // Lost once more: fetched once the minute is over, not at once and not never.
    await lost();
    await seconds(20);
    expect(asked, before + 1);
    await seconds(60);
    expect(asked, before + 2);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a text whose answer was lost shows by itself once the '
      'conversation can be fetched', (t) async {
    usePhone(t);
    var gone = false;
    await t.pumpWidget(
      await appUnderTest(
        api: FakeApi({
          'POST /messages/send': (_) {
            gone = true;
            return Future<Object?>.error(const SocketException('gone'));
          },
        }),
        threadMessages: (id) => [
          ...fixtureThreadMessages(id),
          if (gone)
            Message.fromJson({
              'id': 'e0000000-0000-4000-8000-00000000000f',
              'threadId': id,
              'direction': 'out',
              'at': '2026-10-27T04:00:00Z',
              'kind': 'text',
              'text': 'It went',
              'status': 'queued',
            }),
        ],
      ),
    );
    await settle(t);
    await go(t, tab('Messages'));
    await go(t, find.text('Olivia Chen'));
    await t.enterText(find.byType(TextField), 'It went');
    await settle(t);
    await go(t, button('Send'));
    expect(find.textContaining('may have gone'), findsOneWidget);
    // The box still has it, and now the conversation does.
    expect(find.text('It went'), findsNWidgets(2));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a stream that opens and closes again and again costs few lists',
    (t) async {
      usePhone(t);
      var asked = 0;
      var me = 0;
      var opened = 0;
      final live = LiveEvents(
        connect: () {
          opened++;
          final s = StreamController<ServerEvent>();
          Timer(const Duration(milliseconds: 300), () {
            if (s.isClosed) return;
            s.add(
              const ServerEvent('presence.snapshot', {'items': <Object?>[]}),
            );
          });
          Timer(const Duration(milliseconds: 900), s.close);
          return s.stream;
        },
        poll: (_) async => (items: null, etag: null),
      );
      await t.pumpWidget(
        await appUnderTest(
          status: null,
          live: live,
          me: () async {
            me++;
            return VoicemailServer().me();
          },
          threads: (line) {
            asked++;
            return fixtureThreads(lineId: line);
          },
        ),
      );
      await settle(t);
      await go(t, tab('Messages'));
      asked = me = opened = 0;
      for (var i = 0; i < 300; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(opened, greaterThan(60));
      expect(asked, inInclusiveRange(3, 6));
      expect(me, inInclusiveRange(3, 6));
      live.pause();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 2));
    },
  );
}
