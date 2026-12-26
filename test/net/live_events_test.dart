import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart' show DioException, RequestOptions;
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

class _Longest implements Random {
  @override
  double nextDouble() => 1;
  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// A scripted server: each connect() hands out a new controller the test drives.
class FakeServer {
  final streams = <StreamController<ServerEvent>>[];
  final polls = <String?>[];
  int refreshes = 0;
  bool renews = true;
  bool presenceChanged = true;

  StreamController<ServerEvent> get last => streams.last;
  int get connects => streams.length;
  int get open => streams.where((s) => s.hasListener).length;

  /// The longest wait each time, unless [random].
  LiveEvents build([Random? random]) => LiveEvents(
    random: random ?? _Longest(),
    connect: () {
      final c = StreamController<ServerEvent>();
      streams.add(c);
      return c.stream;
    },
    poll: (etag) async {
      polls.add(etag);
      return presenceChanged
          ? (
              items: [
                {'extension': '206', 'presence': 'available'},
              ],
              etag: '"e${polls.length}"',
            )
          : (items: null, etag: etag);
    },
    refreshToken: () async {
      refreshes++;
      return renews;
    },
  );
}

const _snapshot = ServerEvent('presence.snapshot', {'items': []});

void main() {
  test('foreground opens the stream, background closes it', () {
    fakeAsync((async) {
      final s = FakeServer();
      final live = s.build();
      final got = <String>[];
      live.events.listen((e) => got.add(e.type));
      live.resume();
      expect(s.connects, 1);
      expect(s.open, 1);
      s.last.add(_snapshot);
      s.last.add(
        const ServerEvent('presence', {
          'extension': '206',
          'presence': 'on_call',
        }),
      );
      async.flushMicrotasks();
      expect(got, ['presence.snapshot', 'presence']);

      live.pause();
      async.flushMicrotasks();
      expect(s.open, 0);
      expect(live.isStreamOpen, isFalse);
      async.elapse(const Duration(minutes: 10));
      expect(s.connects, 1, reason: 'nothing reconnects in the background');

      live.resume();
      expect(s.connects, 2);
      live.dispose();
    });
  });

  test('reauth refreshes the token and reopens at once, not as a failure', () {
    fakeAsync((async) {
      final s = FakeServer();
      final live = s.build()..resume();
      s.last.add(_snapshot);
      s.last.add(const ServerEvent('reauth', {}));
      async.flushMicrotasks();
      expect(s.refreshes, 1);
      expect(s.connects, 2);
      expect(s.streams.first.hasListener, isFalse);
      expect(live.consecutiveFailures, 0);
      live.dispose();
    });
  });

  test('reauth with no new token (offline, a wrong clock) waits before it '
      'reopens, also when the old one only brings the next reauth', () {
    fakeAsync((async) {
      final s = FakeServer()..renews = false;
      final live = s.build()..resume();
      for (var i = 1; i <= 5; i++) {
        s.last.add(const ServerEvent('reauth', {}));
        async.elapse(const Duration(milliseconds: 2999));
        expect(s.connects, i);
        async.elapse(const Duration(milliseconds: 1));
        expect(s.connects, i + 1);
      }
      s.last.add(const ServerEvent('reauth', {}));
      async.flushMicrotasks();
      live.pause();
      async.elapse(const Duration(minutes: 5));
      expect(s.connects, 6, reason: 'nothing reopens in the background');
      live.dispose();
    });
  });

  test('reconnects after 3 s at most, then 6 s, and falls back after three failures', () {
    fakeAsync((async) {
      final s = FakeServer();
      final live = s.build()..resume();
      s.last.addError(Exception('refused'));
      async.flushMicrotasks();
      expect(live.consecutiveFailures, 1);
      async.elapse(const Duration(milliseconds: 2999));
      expect(s.connects, 1);
      async.elapse(const Duration(milliseconds: 1));
      expect(s.connects, 2);

      s.last.close(); // closed by the server counts as a failure too
      async.flushMicrotasks();
      async.elapse(const Duration(milliseconds: 5999));
      expect(s.connects, 2);
      async.elapse(const Duration(milliseconds: 1));
      expect(s.connects, 3);

      s.last.addError(Exception('refused'));
      async.flushMicrotasks();
      expect(live.inFallback, isTrue);
      live.dispose();
    });
  });

  test('the platform restarts: 300 phones come back spread out, each within '
      'a few seconds', () {
    fakeAsync((async) {
      final servers = [for (var i = 0; i < 300; i++) FakeServer()];
      final phones = [
        for (final (i, s) in servers.indexed) s.build(Random(i))..resume(),
      ];
      int back() => servers.where((s) => s.connects == 2).length;
      for (final s in servers) {
        s.last.add(_snapshot);
        s.last.close();
      }
      async.elapse(const Duration(milliseconds: 999));
      expect(back(), 0);
      var most = 0;
      for (var i = 0; i < 20; i++) {
        final before = back();
        async.elapse(const Duration(milliseconds: 100));
        most = max(most, back() - before);
      }
      async.elapse(const Duration(milliseconds: 1));
      expect(back(), 300);
      expect(most, lessThan(45), reason: 'of 300, in any tenth of a second');
      for (final p in phones) {
        p.dispose();
      }
    });
  });

  test('a stream that delivers resets the failure count', () {
    fakeAsync((async) {
      final s = FakeServer();
      final live = s.build()..resume();
      s.last.addError(Exception('x'));
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 3));
      s.last.addError(Exception('x'));
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 6));
      s.last.add(_snapshot);
      async.flushMicrotasks();
      expect(live.consecutiveFailures, 0);
      s.last.addError(Exception('x'));
      async.flushMicrotasks();
      expect(live.inFallback, isFalse);
      expect(live.consecutiveFailures, 1);
      live.dispose();
    });
  });

  test('coming back starts counting failures afresh', () {
    fakeAsync((async) {
      final s = FakeServer();
      final live = s.build()..resume();
      for (var i = 0; i < 3; i++) {
        s.last.addError(Exception('down'));
        async.flushMicrotasks();
        if (i < 2) async.elapse(LiveEvents.longestWait(i + 1));
      }
      expect(live.inFallback, isTrue);
      live
        ..pause()
        ..resume();
      expect(live.consecutiveFailures, 0);
      expect(s.connects, 4);

      // The network is often a moment behind the app.
      s.last.addError(Exception('not up yet'));
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 3));
      expect(s.connects, 5);
      live.dispose();
    });
  });

  group('a stream gone silent', () {
    DioException silent() => DioException.receiveTimeout(
      timeout: eventsSilence,
      requestOptions: RequestOptions(),
    );

    test('reopens at once, not as a failure', () {
      fakeAsync((async) {
        final s = FakeServer();
        final live = s.build()..resume();
        final errors = <Object>[];
        live.events.listen((_) {}, onError: errors.add);
        s.last.add(_snapshot);
        async.flushMicrotasks();
        s.last.addError(silent());
        async.flushMicrotasks();
        expect(s.connects, 2);
        expect(s.open, 1);
        expect(live.consecutiveFailures, 0);
        expect(errors, isEmpty);
        live.dispose();
      });
    });

    test('that never said anything counts as a failure', () {
      fakeAsync((async) {
        final s = FakeServer();
        final live = s.build()..resume();
        s.last.addError(silent());
        async.flushMicrotasks();
        expect(s.connects, 1);
        expect(live.consecutiveFailures, 1);
        async.elapse(const Duration(seconds: 3));
        expect(s.connects, 2);
        live.dispose();
      });
    });
  });

  group('fallback', () {
    LiveEvents failThrice(FakeServer s, FakeAsync async) {
      final live = s.build()..resume();
      for (var i = 0; i < 3; i++) {
        s.last.addError(Exception('down'));
        async.flushMicrotasks();
        if (i < 2) async.elapse(LiveEvents.longestWait(i + 1));
      }
      expect(live.inFallback, isTrue);
      return live;
    }

    test('polls /presence every 30 s with the ETag only while Contacts or Transfer is open', () {
      fakeAsync((async) {
        final s = FakeServer();
        final got = <ServerEvent>[];
        final live = failThrice(s, async);
        live.events.listen(got.add);
        async.elapse(const Duration(seconds: 60));
        expect(s.polls, isEmpty, reason: 'not on Contacts or Transfer');

        live.presenceVisible = true;
        async.flushMicrotasks();
        expect(s.polls, [null]);
        expect(got.single.type, 'presence.snapshot');
        expect(got.single.data['items'], isNotEmpty);

        s.presenceChanged = false;
        async.elapse(const Duration(seconds: 30));
        expect(s.polls, [null, '"e1"']);
        expect(got, hasLength(1), reason: '304 sends nothing');
        async.elapse(const Duration(seconds: 30));
        expect(s.polls, hasLength(3));

        live.presenceVisible = false;
        async.elapse(const Duration(seconds: 90));
        expect(s.polls, hasLength(3));
        live.dispose();
      });
    });

    test('goes on trying the stream, at most 2 minutes apart; the first event ends '
        'the fallback', () {
      fakeAsync((async) {
        final s = FakeServer();
        final live = failThrice(s, async);
        live.presenceVisible = true;
        async.flushMicrotasks();
        expect(s.connects, 3);
        for (final (n, wait) in [12, 24, 48, 96, 120, 120].indexed) {
          async.elapse(Duration(seconds: wait - 1));
          expect(s.connects, 3 + n);
          async.elapse(const Duration(seconds: 1));
          expect(s.connects, 4 + n);
          if (n == 5) break;
          s.last.addError(Exception('still down'));
          async.flushMicrotasks();
        }
        expect(live.isPolling, isTrue);

        s.last.add(_snapshot);
        async.flushMicrotasks();
        expect(live.inFallback, isFalse);
        expect(live.isPolling, isFalse);
        final polls = s.polls.length;
        async.elapse(const Duration(minutes: 5));
        expect(s.polls.length, polls);
        expect(s.connects, 9);
        live.dispose();
      });
    });

    test('background stops polling and retries', () {
      fakeAsync((async) {
        final s = FakeServer();
        final live = failThrice(s, async);
        live.presenceVisible = true;
        async.flushMicrotasks();
        live.pause();
        final polls = s.polls.length;
        async.elapse(const Duration(minutes: 10));
        expect(s.polls.length, polls);
        expect(s.connects, 3);
        live.dispose();
      });
    });
  });

  group('app lifecycle', () {
    setUpAll(loadAppFonts);

    testWidgets('paused closes the stream, resumed reopens it', (tester) async {
      usePhone(tester);
      final s = FakeServer();
      final live = s.build();
      await tester.pumpWidget(await appUnderTest(live: live));
      await tester.pumpAndSettle();
      expect(live.isRunning, isTrue);
      expect(s.connects, 1);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(live.isRunning, isFalse);
      expect(s.open, 0);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(live.isRunning, isTrue);
      expect(s.connects, 2);
      live.pause();
    });

    testWidgets('Contacts turns presence polling on, other tabs off', (
      tester,
    ) async {
      usePhone(tester);
      final live = quietLiveEvents();
      await tester.pumpWidget(await appUnderTest(live: live));
      await tester.pumpAndSettle();
      expect(live.presenceVisible, isFalse);
      await tester.tap(
        find.descendant(
          of: find.byType(VpTabBar),
          matching: find.text('Contacts'),
        ),
      );
      await tester.pumpAndSettle();
      expect(live.presenceVisible, isTrue);
      await tester.tap(
        find.descendant(of: find.byType(VpTabBar), matching: find.text('Me')),
      );
      await tester.pumpAndSettle();
      expect(live.presenceVisible, isFalse);
      live.pause();
    });
  });
}
