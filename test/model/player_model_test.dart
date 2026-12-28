// The one player, tapped on three pages: answers that are slow or fail, a page left
// by Back (an iPhone's says so once it has slid away) or for another tab, a call
// that takes the page and brings it back, deletes and sign-outs, at any moment.
// What sounds is what the last tap asked for, it is shown as ready, its page is
// there, and a voicemail counts as heard when it begins to play and only then. A
// failure prints its seed and what was done.
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:call_engine/call_engine.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/features/recents/call_safe_audio.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/features/recents/voicemail_actions.dart';
import 'package:voiceplatform_app/net/api.dart' hide Platform;
import 'package:voiceplatform_app/net/live_events.dart';

import '../support/app_harness.dart' show quietLiveEvents;
import '../support/fake_api.dart';

/// As in calls_model_test.dart, and a run takes a few milliseconds.
final _runs = int.tryParse(Platform.environment['VP_MODEL_RUNS'] ?? '') ?? 300;
final _from = int.tryParse(Platform.environment['VP_MODEL_FROM'] ?? '') ?? 1;

class _Broken implements Exception {
  _Broken(this.rule);
  final String rule;
}

class _Token extends AccessTokenNotifier {
  @override
  String? build() => 't';
}

/// Only whether a call is up.
class _Engine implements CallEngine {
  final _calls = StreamController<CallSnapshot>.broadcast(sync: true);
  CallSnapshot? _up;

  int _n = 0;

  void ring() {
    _n++;
    _calls.add(_up = _call(CallState.incoming));
  }

  void ends() {
    _up = null;
    _calls.add(_call(CallState.ended));
  }

  CallSnapshot _call(CallState s) => CallSnapshot(
    id: 'c$_n',
    direction: CallDirection.incoming,
    state: s,
    remoteNumber: '+61491570006',
    startedAt: DateTime.utc(2026),
  );

  @override
  Stream<CallSnapshot> get calls => _calls.stream;
  @override
  List<CallSnapshot> get activeCalls => [?_up];
  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// As just_audio: `playing` is a switch of its own that a new source leaves as it
/// is, and everything but that switch takes a moment.
class _Player implements MediaPlayer {
  _Player(this.random);
  final Random random;
  String? source;
  bool playing = false;

  /// Told what is in it each time it begins.
  void Function(String?) begins = (_) {};
  Duration position = Duration.zero;
  int busy = 0;
  int _opens = 0;

  Future<void> _moment() async {
    busy++;
    await Future<void>.delayed(Duration(milliseconds: random.nextInt(200)));
    busy--;
  }

  @override
  Future<void> open(Uri url, Map<String, String> headers) async {
    final mine = ++_opens;
    source = url.pathSegments.last;
    position = Duration.zero;
    await _moment();
    if (mine != _opens) throw StateError('interrupted by another');
  }

  @override
  Future<void> play() async {
    playing = true;
    begins(source);
  }

  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> setSpeaker(bool on) => _moment();
  @override
  Future<void> stop() async {
    playing = false;
    position = Duration.zero;
    await _moment();
  }

  @override
  Future<void> seek(Duration to) async => position = to;
  @override
  PlaybackState get state => PlaybackState(playing: playing);
  @override
  Stream<PlaybackState> get states => const Stream.empty();
  @override
  Future<void> dispose() async {}
}

enum _Page { voicemail, greeting, recording, other }

class _Phone {
  _Phone(this.async, int seed, {required this.ios}) : random = Random(seed) {
    player = _Player(random)..begins = _begins;
    c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        apiConfigProvider.overrideWithValue(
          const ApiConfig(
            baseUrl: 'http://127.0.0.1:9/app/v1',
            platform: 'ios',
            appVersion: '1',
          ),
        ),
        accessTokenProvider.overrideWith(_Token.new),
        callEngineProvider.overrideWithValue(engine),
        mediaPlayerProvider.overrideWithValue(
          ios
              ? CallSafeMediaPlayer(player, engine, release: () async {})
              : player,
        ),
        liveEventsProvider.overrideWithValue(quietLiveEvents()),
        meProvider.overrideWith((ref) async => null),
        historyProvider.overrideWith(
          (ref, f) async => const HistoryPage(
            items: [],
            counts: Counts(missed: 0, voicemail: 0),
          ),
        ),
        voicemailBoxesProvider.overrideWith((ref) async => const []),
        voicemailMessagesProvider.overrideWith((ref, box) async => const []),
        callsWithProvider.overrideWith((ref, n) async => const []),
        dioProvider.overrideWithValue(
          Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
            ..httpClientAdapter = FakeApi({
              for (var i = 0; i < 3; i++) ...{
                'POST /voicemail/messages/$i/media-url': (_) async =>
                    switch (await _url('voicemail:$i')) {
                      final url? => {
                        'url': url,
                        'expiresAt': '2027-01-01T00:00:00Z',
                      },
                      null => (500, {'error': 'internal', 'message': 'Later'}),
                    },
                'POST /voicemail/messages/$i/read': (_) {
                  heard.add('voicemail:$i');
                  return null;
                },
                'POST /voicemail/messages/$i/delete': (_) => null,
              },
            }),
        ),
      ],
    );
    c.listen(mediaOwnerProvider, (_, _) {});
  }

  final FakeAsync async;
  final bool ios;
  final Random random;
  final engine = _Engine();
  late final _Player player;
  late final ProviderContainer c;
  final done = <String>[];
  final heard = <String>[];

  bool chance(int oneIn) => random.nextInt(oneIn) == 0;
  void say(String s) => done.add(s);
  void pass(int ms) => async.elapse(Duration(milliseconds: ms));

  /// Answers on their way.
  int _waits = 0;

  /// Null when the platform fails.
  Future<String?> _url(String owner) async {
    _waits++;
    await Future<void>.delayed(Duration(milliseconds: random.nextInt(500)));
    _waits--;
    return chance(6) ? null : '/app/v1/media/$owner';
  }

  // ------------------------------------------------------------ the pages

  _Page page = _Page.voicemail;
  bool get up => engine.activeCalls.isNotEmpty;
  MediaOwnerNotifier get owner => c.read(mediaOwnerProvider.notifier);
  VoicemailPlayerNotifier get voicemail =>
      c.read(voicemailPlayerProvider.notifier);
  String? get ready => c.read(mediaOwnerProvider);

  /// Left, and they haven't said so yet.
  final _going = <_Page>[];

  /// What should sound once all is quiet; and what is on its way for the last tap.
  String? wish;
  String? _loads;

  void _forget(bool Function(String owner) its) {
    if (_resumes case final r? when its(r)) _resumes = null;
    if (_loads case final l? when its(l)) {
      _loads = null;
      wish = _before;
    }
    if (wish case final w? when its(w)) wish = null;
  }

  /// Told to play on, which on an iPhone takes a moment after a call.
  String? _resumes;

  /// Until the next one has its address, the one before plays on.
  String? get _before {
    final due = player.playing && ready == player.source || ready == _resumes;
    final sounds = due ? ready : null;
    return sounds != null && _is(page, sounds) && !_going.contains(page)
        ? sounds
        : null;
  }

  static bool _is(_Page p, String owner) => owner.startsWith('${p.name}:');

  /// [slides]: an iPhone's page is there until it has slid away.
  void _leaves(_Page p, {bool slides = false}) {
    if (p == _Page.other) return;
    _forget((o) => _is(p, o));
    _going.add(p);
    Timer(Duration(milliseconds: slides && ios ? 400 : 16), () {
      _going.remove(p);
      unawaited(p == _Page.voicemail ? voicemail.leave() : owner.leave(p.name));
    });
  }

  int _taps = 0;

  void _tap() {
    final x = '${page.name}:${random.nextInt(3)}';
    final shown = ready == x;
    final sounds = player.playing;
    say('tap $x${shown ? ', ${sounds ? 'playing' : 'paused'}' : ''}');
    final joins = _loads == x;
    if (!joins) {
      final pauses = shown && sounds && page != _Page.greeting;
      if (shown) _resumes = sounds || ios && up ? null : x;
      _loads = !shown || sounds && !pauses ? x : null;
      // An iPhone plays nothing during a call: a new one says so.
      wish = pauses || ios && up && _loads == null ? null : x;
    }
    final Future<Object?> f;
    // As their pages do.
    if (page == _Page.voicemail) {
      f = voicemail.toggle(_message(x.split(':').last)).then((_) => null);
    } else {
      final again = page == _Page.greeting && sounds;
      f = (again ? owner.play : owner.toggle)(
        x,
        () async => await _url(x) ?? (throw StateError('refused')),
        speaker: () => true,
      );
    }
    if (joins) return;
    final mine = ++_taps;
    f.then(
      (_) {
        if (_taps == mine && ready == x) _loads = null;
      },
      onError: (Object e) {
        // A page that slides away can still say it.
        final last = _taps == mine && _loads == x;
        if (!last && _going.isEmpty) {
          throw _Broken('an earlier tap is said to have failed');
        }
        if (!last) return;
        _loads = null;
        wish = _before;
      },
    );
  }

  static VoicemailMessage _message(String id) => VoicemailMessage(
    id: id,
    boxId: 'b',
    boxName: 'Mine',
    at: DateTime.utc(2026),
    number: '206',
    durationSeconds: 31,
    heard: false,
  );

  void step() {
    final n = random.nextInt(100);
    if (n < 50) {
      if (page != _Page.other && !_going.contains(page)) _tap();
    } else if (n < 60 && page == _Page.greeting) {
      say('Back from Greeting');
      _leaves(page, slides: true);
      page = _Page.voicemail;
    } else if (n < 66 && page == _Page.voicemail) {
      say('open Greeting');
      _leaves(page, slides: true);
      page = _Page.greeting;
    } else if (n < 76) {
      final to = _Page.values[random.nextInt(4)];
      if (to == page) return;
      say('to ${to.name}');
      _leaves(page);
      page = to;
    } else if (n < 86) {
      if (up) {
        say('the call ends');
        return engine.ends();
      }
      say('a call');
      final kept = _loads == null && _going.isEmpty && player.busy == 0
          ? ready
          : null;
      final at = player.position;
      engine.ring();
      // Its screen takes the page, which is there again afterwards.
      _leaves(page);
      pass(700);
      check();
      if (kept == null || !_is(page, kept)) return;
      if (ready != kept || player.source != kept || player.position != at) {
        throw _Broken('a call took the place of $kept');
      }
    } else if (n < 90) {
      final id = '${random.nextInt(3)}';
      say('voicemail:$id is deleted');
      _forget((o) => o == 'voicemail:$id');
      unawaited(voicemail.delete(_message(id)));
    } else if (n < 92) {
      say('sign out');
      _forget((_) => true);
      unawaited(owner.stop());
    } else if (n < 94 && player.playing) {
      // It comes back later, and only a tap plays on (sound_taken_test.dart).
      say('another app takes the sound');
      unawaited(player.pause());
      _resumes = null;
      // What a tap has asked for since still comes.
      if (_loads == null) wish = null;
    } else if (player.playing) {
      player.position += const Duration(seconds: 5);
    }
  }

  final _began = <String>{};

  /// Seen inside the app's own code, which would catch it.
  String? _wrong;

  void _begins(String? x) {
    if (x == null) {
      _wrong ??= 'it plays, and there is nothing in it';
      return;
    }
    if (_is(_Page.voicemail, x)) _began.add(x);
    // A page that slides away can still begin; it stops with it.
    if (x == wish || _going.any((p) => _is(p, x))) return;
    // The one shown as ready plays on until the next has its address.
    if (x == ready && wish != null && _loads == wish) return;
    _wrong ??= '$x begins, and the wish is $wish';
  }

  /// At any moment.
  void check() {
    if (_wrong case final w?) throw _Broken(w);
    if (_waits > 0 || player.busy > 0 || _going.isNotEmpty) return;
    if (player.playing && ready != player.source) {
      throw _Broken('${player.source} plays, and $ready is shown');
    }
  }

  void quiet() {
    for (var i = 0; i < 200; i++) {
      pass(10);
      check();
    }
    final sounds = player.playing ? player.source : null;
    if (sounds != wish) throw _Broken('$sounds sounds, and the wish is $wish');
    if (wish != null && ready != wish) {
      throw _Broken('$wish plays, and $ready is shown');
    }
    if (!setEquals(_began, heard.toSet())) {
      throw _Broken('$_began began to play, and $heard are heard');
    }
  }
}

void main() {
  for (final ios in [false, true]) {
    test('the player, on ${ios ? 'an iPhone' : 'Android'}', () {
      final broken = <String, List<String>>{};
      for (var seed = _from; seed < _from + _runs; seed++) {
        fakeAsync((async) {
          final p = _Phone(async, seed, ios: ios);
          Object? wrong;
          runZonedGuarded(() {
            for (var i = 0; i < 60 && wrong == null; i++) {
              p.step();
              for (var ms = p.random.nextInt(250); ms > 0; ms -= 10) {
                p.pass(10);
                p.check();
              }
              if (p.chance(4)) p.quiet();
            }
            p.quiet();
          }, (e, _) => wrong ??= e);
          if (wrong case final e?) {
            final rule = e is _Broken ? e.rule : '$e';
            broken
                .putIfAbsent(rule.replaceAll(RegExp(r'\w+:\d'), '#'), () => [])
                .add('seed $seed: $rule\n      ${p.done.join('\n      ')}');
          }
          p.c.dispose();
          async.elapse(const Duration(minutes: 5));
        });
      }
      if (broken.isEmpty) return;
      final b = StringBuffer();
      broken.forEach((rule, all) {
        all.sort((x, y) => x.length.compareTo(y.length));
        b.writeln('${all.length} x $rule\n    ${all.first}');
      });
      fail('$b'.length > 9000 ? '$b'.substring(0, 9000) : '$b');
    });
  }
}
