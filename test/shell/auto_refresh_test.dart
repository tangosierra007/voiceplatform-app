// Gap 10, the rules: which causes fetch what again, once each, several close
// together as one, nothing in the background, and one more look for the
// record of a call the platform hadn't written yet.
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/engine/phone_extras.dart';
import 'package:voiceplatform_app/engine/push_handler.dart';
import 'package:voiceplatform_app/features/auto_refresh.dart';
import 'package:voiceplatform_app/features/me/me_data.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

const _number = '+61355501004';

Map<String, Object?> _record(String id, String number) => {
  'id': id,
  'at': '2026-10-27T01:00:00.000Z',
  'direction': 'incoming',
  'outcome': 'answered',
  'number': number,
  'durationSeconds': 60,
};

/// The app's providers against an API in memory, with every list on show.
class _Rig {
  _Rig._(this.t);
  final WidgetTester t;

  final stream = StreamController<ServerEvent>.broadcast();
  final extras = FakeExtras();
  final auth = ScriptedAuth(
    const SignedIn('60000000-0000-4000-8000-000000000001'),
  );
  late final LiveEvents live = LiveEvents(
    connect: () => stream.stream,
    poll: (_) async => (items: null, etag: null),
  );
  late final FakeCallEngine engine;
  late final FakeApi api;
  late final ProviderContainer c;
  final subs = <ProviderSubscription<Object?>>[];

  var calls = <Map<String, Object?>>[_record('h1', '+61355501001')];
  var recents = 2;
  var messages = 1;
  var status = 'available';

  /// Set, `/me` waits for it.
  Completer<void>? holdMe;
  bool failMe = false;

  static Future<_Rig> start(WidgetTester t, {bool onScreen = true}) async {
    final r = _Rig._(t);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    r.engine = FakeCallEngine(
      outgoing: OutgoingScript.manual,
      registerAfter: Duration.zero,
    );
    await r.engine.start();
    r.api = FakeApi({
      'GET /history': (_) => {
        'items': [...r.calls],
        'counts': {'missed': 0, 'voicemail': 2},
      },
      'GET /voicemail/boxes': (_) => fx.voicemailBoxes,
      'GET /voicemail/messages': (_) => {'items': fx.voicemails},
      'GET /messages/threads': (_) => {'items': fx.threads, 'unreadTotal': 1},
      'GET /me': (_) async {
        final hold = r.holdMe;
        if (hold != null) await hold.future;
        if (r.failMe) return (500, {'error': 'internal', 'message': 'No'});
        return {
          ...fx.me(status: r.status),
          'badges': {'recents': r.recents, 'messages': r.messages},
        };
      },
      'PUT /me/status': (q) {
        r.status = q.body.contains('dnd') ? 'dnd' : 'available';
        return {'status': r.status};
      },
    });
    r.c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        authProvider.overrideWith(() => r.auth),
        accessTokenProvider.overrideWith(() => _Token('t1')),
        callEngineProvider.overrideWithValue(r.engine),
        liveEventsProvider.overrideWithValue(r.live),
        phoneExtrasProvider.overrideWithValue(r.extras),
        dioProvider.overrideWithValue(
          Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
            ..httpClientAdapter = r.api,
        ),
      ],
    );
    _open = r.c;
    r.live.resume();
    r.c.listen(autoRefreshProvider, (_, _) {});
    r.c.read(pushHandlerProvider);
    if (onScreen) {
      r
        ..show(historyProvider(RecentsFilter.all))
        ..show(voicemailBoxesProvider)
        ..show(voicemailMessagesProvider(null))
        ..show(threadsProvider(null));
    }
    r.show(shellStatusProvider);
    await r.flush();
    r.api.requests.clear();
    return r;
  }

  ProviderSubscription<Object?> show(ProviderListenable<Object?> p) {
    final s = c.listen<Object?>(p, (_, _) {});
    subs.add(s);
    return s;
  }

  Future<void> flush() async {
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump(const Duration(milliseconds: 1));
    }
  }

  /// Lets [d] go by, then every request finish.
  Future<void> wait(Duration d) async {
    await flush();
    await t.pump(d);
    await flush();
  }

  Future<void> settle() => wait(AutoRefresh.settle);

  Map<String, int> get asked {
    final out = <String, int>{};
    for (final r in api.requests) {
      out[r.path] = (out[r.path] ?? 0) + 1;
    }
    return out;
  }

  void badges(int r, int m) =>
      stream.add(ServerEvent('badges', {'recents': r, 'messages': m}));

  void call({
    bool answered = false,
    bool recorded = false,
    String from = _number,
  }) {
    final id = engine.simulateIncoming(remoteNumber: from);
    if (answered) unawaited(engine.answer(id));
    if (recorded) calls = [_record('h2', _number), ...calls];
    engine.remoteHangup(id);
  }

  void away() {
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
  }

  void back() {
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
  }
}

ProviderContainer? _open;

/// Closes the providers before the test's check for timers left running.
void _test(String name, Future<void> Function(WidgetTester t) body) =>
    testWidgets(name, (t) async {
      try {
        await body(t);
      } finally {
        _open?.dispose();
        _open = null;
      }
    });

class _Token extends AccessTokenNotifier {
  _Token(this.first);
  final String first;
  @override
  String? build() => first;
}

const _everything = {
  '/history': 1,
  '/voicemail/boxes': 1,
  '/voicemail/messages': 1,
  '/messages/threads': 1,
  '/me': 1,
};

void main() {
  _test('a call ends: each once', (t) async {
    final r = await _Rig.start(t);
    r.call(recorded: true);
    await r.settle();
    expect(r.asked, _everything);
    await r.wait(const Duration(minutes: 1));
    expect(r.asked, _everything);
  });

  _test('back in front: each once', (t) async {
    final r = await _Rig.start(t);
    r.away();
    await r.wait(const Duration(minutes: 1));
    expect(r.asked, isEmpty);
    r.back();
    await r.settle();
    expect(r.asked, _everything);
    await r.wait(const Duration(minutes: 1));
    expect(r.asked, _everything);
  });

  _test('a system prompt over the app is not coming back', (t) async {
    final r = await _Rig.start(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await r.settle();
    expect(r.asked, isEmpty);
  });

  _test('a badges event: only the lists whose count moved', (t) async {
    final r = await _Rig.start(t);
    r.badges(2, 1);
    await r.settle();
    expect(r.asked, isEmpty, reason: 'the same counts');
    r.badges(3, 1);
    await r.settle();
    expect(r.asked, {
      '/history': 1,
      '/voicemail/boxes': 1,
      '/voicemail/messages': 1,
    });
    r.api.requests.clear();
    r.badges(3, 2);
    await r.settle();
    expect(r.asked, {'/messages/threads': 1});
  });

  _test('several causes together are one', (t) async {
    final r = await _Rig.start(t);
    r.away();
    r.back();
    r.call(recorded: true);
    r.badges(3, 2);
    r.extras.push(VpPushType.voicemail);
    await r.flush();
    await t.pump(const Duration(milliseconds: 900));
    r.call(recorded: true);
    r.badges(4, 2);
    r.extras.push(VpPushType.message);
    await r.settle();
    expect(r.asked, _everything);
  });

  _test('a push and its badge are one', (t) async {
    final r = await _Rig.start(t);
    r.extras.push(VpPushType.message);
    r.badges(2, 2);
    await r.settle();
    expect(r.asked, {'/messages/threads': 1, '/me': 1});
  });

  _test('nothing in the background, whatever happens there', (t) async {
    final r = await _Rig.start(t);
    r.call();
    await r.flush();
    r.away();
    r.call();
    r.badges(5, 5);
    r.extras.push(VpPushType.voicemail);
    await r.wait(const Duration(minutes: 5));
    expect(r.asked, isEmpty);
  });

  _test('what is not on screen waits until it is', (t) async {
    final r = await _Rig.start(t);
    // As under another tab: Riverpod pauses the screen's listeners.
    for (final s in r.subs.take(4)) {
      s.pause();
    }
    r.call(recorded: true);
    await r.settle();
    expect(r.asked, {'/me': 1});
    r.subs.first.resume();
    await r.flush();
    expect(r.asked, {'/me': 1, '/history': 1});
    await r.wait(const Duration(minutes: 1));
    expect(r.asked, {'/me': 1, '/history': 1});
  });

  _test('never opened: never fetched', (t) async {
    final r = await _Rig.start(t, onScreen: false);
    r.call();
    await r.wait(AutoRefresh.settle + AutoRefresh.lookAgain);
    expect(r.asked.keys, ['/me']);
  });

  group("the call's record", () {
    _test('not written yet: one more look, and no third', (t) async {
      final r = await _Rig.start(t);
      r.call(answered: true);
      await r.settle();
      expect(r.asked['/history'], 1);
      r.calls = [_record('h2', _number), ...r.calls];
      await r.wait(AutoRefresh.lookAgain);
      expect(r.asked['/history'], 2);
      expect(r.asked['/me'], 1, reason: 'an answered call moves no badge');
      expect(r.asked['/messages/threads'], 1);
      final page = r.c.read(historyProvider(RecentsFilter.all)).value!;
      expect(page.items.first.id, 'h2');
      await r.wait(const Duration(minutes: 1));
      expect(r.asked['/history'], 2);
    });

    _test('missed: the badge is looked at again too', (t) async {
      final r = await _Rig.start(t);
      r.call();
      await r.settle();
      r.recents = 3;
      await r.wait(AutoRefresh.lookAgain);
      expect(r.asked['/me'], 2);
      expect(r.c.read(shellStatusProvider).recentsBadge, 3);
    });

    _test("someone else's new call is not taken for it", (t) async {
      final r = await _Rig.start(t);
      r.calls = [_record('h9', '+61355501009'), ...r.calls];
      r.call(answered: true);
      await r.settle();
      await r.wait(AutoRefresh.lookAgain);
      expect(r.asked['/history'], 2);
    });

    _test('two calls from one number, one record: one more look', (t) async {
      final r = await _Rig.start(t);
      r
        ..call(answered: true, recorded: true)
        ..call();
      await r.settle();
      expect(r.asked['/history'], 1);
      r.recents = 3;
      r.calls = [_record('h3', _number), ...r.calls];
      await r.wait(AutoRefresh.lookAgain);
      expect(r.asked['/history'], 2);
      expect(r.asked['/me'], 2, reason: 'one of them was missed');
      final page = r.c.read(historyProvider(RecentsFilter.all)).value!;
      expect(page.items.map((h) => h.id), ['h3', 'h2', 'h1']);
    });

    _test('two calls from one number, both there: no more', (t) async {
      final r = await _Rig.start(t);
      r
        ..call(recorded: true)
        ..call();
      r.calls = [_record('h3', _number), ...r.calls];
      await r.settle();
      await r.wait(const Duration(minutes: 1));
      expect(r.asked, _everything);
    });

    _test("the second call's record doesn't stand for the first's", (t) async {
      final r = await _Rig.start(t);
      r.call(answered: true, from: '+61355501009');
      await r.wait(const Duration(seconds: 1));
      r.call(answered: true, recorded: true);
      await r.settle();
      await r.wait(AutoRefresh.lookAgain);
      expect(r.asked['/history'], 2);
    });

    _test('ended in the background: looked for once back', (t) async {
      final r = await _Rig.start(t);
      r.away();
      r.call(answered: true);
      await r.wait(const Duration(seconds: 1));
      expect(r.asked, isEmpty);
      r.back();
      await r.settle();
      expect(r.asked, _everything);
      await r.wait(AutoRefresh.lookAgain);
      expect(r.asked['/history'], 2);
    });
  });

  _test('back with a new access token: not fetched twice', (t) async {
    final r = await _Rig.start(t);
    r.badges(5, 1);
    await r.settle();
    r.api.requests.clear();
    r.away();
    r.back();
    await r.flush();
    r.recents = 4;
    r.c.read(accessTokenProvider.notifier).set('t2');
    await r.settle();
    expect(r.asked, _everything);
    expect(r.c.read(shellStatusProvider).recentsBadge, 4);
  });

  _test('signed out meanwhile: nothing', (t) async {
    final r = await _Rig.start(t);
    r.call();
    await r.flush();
    r.c.read(accessTokenProvider.notifier).set(null);
    r.auth.setState(const NotSignedIn());
    await r.wait(const Duration(minutes: 1));
    expect(r.asked, isEmpty);
  });

  _test('lists and badges stay while the answer is on its way', (t) async {
    final r = await _Rig.start(t);
    r.badges(5, 1);
    await r.settle();
    final seen = <int>[];
    r.c.listen(shellStatusProvider, (_, s) => seen.add(s.recentsBadge));
    final hold = r.holdMe = Completer<void>();
    r.recents = 6;
    r.call(recorded: true);
    await r.settle();
    expect(r.c.read(historyProvider(RecentsFilter.all)).value, isNotNull);
    expect(r.c.read(shellStatusProvider).recentsBadge, 5);
    hold.complete();
    await r.flush();
    expect(r.c.read(shellStatusProvider).recentsBadge, 6);
    expect(seen.toSet(), {6}, reason: "never the last /me's 2");
  });

  _test('a badge event newer than the answer wins', (t) async {
    final r = await _Rig.start(t);
    r.badges(5, 1);
    await r.settle();
    final hold = r.holdMe = Completer<void>();
    r.call(recorded: true);
    await r.settle();
    r.badges(7, 1);
    await r.flush();
    hold.complete();
    await r.flush();
    expect(r.c.read(shellStatusProvider).recentsBadge, 7);
  });

  _test('a refresh that fails keeps what was there', (t) async {
    final r = await _Rig.start(t);
    r.api.routes.remove('GET /history');
    r.failMe = true;
    r.away();
    r.back();
    await r.settle();
    expect(r.asked['/history'], 1);
    expect(
      r.c.read(historyProvider(RecentsFilter.all)).value!.items,
      hasLength(1),
    );
    expect(r.c.read(shellStatusProvider).recentsBadge, 2);
  });

  group('the status chosen here', () {
    _test('stays while /me is asked again, or fails', (t) async {
      final r = await _Rig.start(t);
      r
        ..show(myStatusProvider)
        ..show(dndUntilProvider);
      final until = DateTime.utc(2030);
      await t.runAsync(
        () => r.c.read(myStatusProvider.notifier).set(StatusInputStatus.dnd),
      );
      r.c.read(dndUntilProvider.notifier).set(until);
      final seen = <StatusStatus?>[];
      final ends = <DateTime?>[];
      r.c.listen(myStatusProvider, (_, s) => seen.add(s));
      r.c.listen(dndUntilProvider, (_, s) => ends.add(s));
      r.failMe = true;
      r.away();
      r.back();
      await r.settle();
      expect(seen, isEmpty);
      expect(ends, isEmpty);
      // The next answer is the platform's: ended from elsewhere.
      r.failMe = false;
      r.status = 'available';
      r.c.invalidate(meProvider);
      await r.flush();
      expect(seen, [StatusStatus.available]);
      expect(ends, [null]);
    });

    _test('is not undone by an answer asked for before it', (t) async {
      final r = await _Rig.start(t);
      r.show(myStatusProvider);
      final hold = r.holdMe = Completer<void>();
      r.api.routes['GET /me'] = (_) async {
        await hold.future;
        return fx.me(status: 'available');
      };
      r.c.invalidate(meProvider);
      await r.flush();
      await t.runAsync(
        () => r.c.read(myStatusProvider.notifier).set(StatusInputStatus.dnd),
      );
      hold.complete();
      await r.flush();
      expect(r.c.read(myStatusProvider), StatusStatus.dnd);
    });

    // Found by the independent review.
    for (final late in [false, true]) {
      _test(
        'goes at a sign-out, ${late ? 'with the change' : 'with /me'} still '
        'on its way',
        (t) async {
          final r = await _Rig.start(t);
          r.show(myStatusProvider);
          final hold = Completer<void>();
          if (late) {
            r.api.routes['PUT /me/status'] = (_) async {
              await hold.future;
              return {'status': 'dnd'};
            };
            unawaited(
              r.c.read(myStatusProvider.notifier).set(StatusInputStatus.dnd),
            );
            await r.flush();
          } else {
            r.api.routes['GET /me'] = (_) async {
              await hold.future;
              return fx.me(status: 'available');
            };
            r.c.invalidate(meProvider);
            await r.flush();
            await t.runAsync(
              () => r.c
                  .read(myStatusProvider.notifier)
                  .set(StatusInputStatus.dnd),
            );
          }
          expect(r.c.read(myStatusProvider), StatusStatus.dnd);
          r.c.read(accessTokenProvider.notifier).set(null);
          r.c.read(signInCountProvider).value++;
          r.auth.setState(const NotSignedIn());
          await r.flush();
          hold.complete();
          await r.flush();
          expect(r.c.read(myStatusProvider), isNull, reason: 'the last person');
        },
      );
    }
  });
}
