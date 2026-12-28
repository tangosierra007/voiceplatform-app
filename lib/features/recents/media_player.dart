import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

import '../../engine/engine_provider.dart';
import '../../net/api.dart';
import 'call_safe_audio.dart';
import 'greetings.dart' show callsComingProvider;

/// Where playback is and whether it plays.
@immutable
class PlaybackState {
  const PlaybackState({
    this.playing = false,
    this.loading = false,
    this.position = Duration.zero,
    this.duration,
    this.failed = false,
  });
  final bool playing;
  final bool loading;
  final Duration position;
  final Duration? duration;
  final bool failed;

  PlaybackState copyWith({
    bool? playing,
    bool? loading,
    Duration? position,
    Duration? duration,
    bool? failed,
  }) => PlaybackState(
    playing: playing ?? this.playing,
    loading: loading ?? this.loading,
    position: position ?? this.position,
    duration: duration ?? this.duration,
    failed: failed ?? this.failed,
  );
}

/// Plays a voicemail or recording by streaming its signed URL (APP8). Nothing
/// is written to the device: no caching source, no download, and the URL is
/// asked for afresh each time (it lasts 5 minutes).
abstract interface class MediaPlayer {
  Stream<PlaybackState> get states;
  PlaybackState get state;

  /// Streams [url] with [headers]. Replaces whatever was loaded.
  Future<void> open(Uri url, Map<String, String> headers);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);

  /// Loudspeaker (true) or earpiece.
  Future<void> setSpeaker(bool on);
  Future<void> stop();
  Future<void> dispose();
}

/// The source the player streams from: a plain progressive URI source. Never
/// `LockCachingAudioSource`, which would keep the audio in a cache file
/// (APP8; `test/player_no_cache_test.dart` holds this).
AudioSource streamingSource(Uri url, Map<String, String> headers) =>
    ProgressiveAudioSource(url, headers: headers);

/// The URL to stream and the headers it needs. The contract's signed URL is
/// `/app/v1/media/<token>` on the API's origin and needs the bearer as well;
/// an absolute URL on another host gets no credentials.
(Uri, Map<String, String>) mediaRequest(
  String signedUrl,
  ApiConfig config,
  String? accessToken,
) {
  final base = Uri.parse(config.baseUrl);
  final url = base.resolve(signedUrl);
  final sameOrigin =
      url.scheme == base.scheme &&
      url.host == base.host &&
      url.port == base.port;
  return (
    url,
    {
      'X-VP-App': config.appHeader,
      if (sameOrigin && accessToken != null && accessToken.isNotEmpty)
        'Authorization': 'Bearer $accessToken',
    },
  );
}

class JustAudioMediaPlayer implements MediaPlayer {
  /// [session]: tests have their own.
  JustAudioMediaPlayer({Future<AudioSession>? session})
    // Headers go straight to ExoPlayer and AVPlayer rather than through
    // just_audio's local proxy: one less copy of the stream on the device.
    : _player = AudioPlayer(
        useProxyForRequestHeaders: false,
        // See [_pauseOnInterruption].
        handleInterruptions: false,
      ) {
    unawaited(_pauseOnInterruption(session ?? AudioSession.instance));
    _subs.addAll([
      _player.playerStateStream.listen((s) {
        final done = s.processingState == ProcessingState.completed;
        _set(
          _state.copyWith(
            playing: s.playing && !done,
            loading:
                s.processingState == ProcessingState.loading ||
                s.processingState == ProcessingState.buffering,
          ),
        );
        if (done) {
          unawaited(_player.pause());
          unawaited(_player.seek(Duration.zero));
        }
      }),
      _player.positionStream.listen((p) => _set(_state.copyWith(position: p))),
      _player.durationStream.listen((d) => _set(_state.copyWith(duration: d))),
    ]);
  }

  static bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;

  /// The sound lost to a call, Siri or another app, or headphones pulled out: it
  /// pauses, and only the person starts it again. just_audio would start by itself
  /// when the interruption ends. On Android that is as a call ends; on an iPhone
  /// it can be the moment one is answered, and takes the audio session from
  /// CallKit. A short sound over it (Android's "duck") doesn't stop it.
  Future<void> _pauseOnInterruption(Future<AudioSession> session) async {
    try {
      final s = await session;
      _subs
        ..add(
          s.interruptionEventStream.listen((e) {
            if (!e.begin || e.type == AudioInterruptionType.duck) return;
            unawaited(_player.pause());
          }),
        )
        ..add(
          s.becomingNoisyEventStream.listen((_) => unawaited(_player.pause())),
        );
    } catch (_) {}
  }

  final AudioPlayer _player;
  final _subs = <StreamSubscription<Object?>>[];
  final _out = StreamController<PlaybackState>.broadcast();
  PlaybackState _state = const PlaybackState();

  void _set(PlaybackState s) {
    _state = s;
    if (!_out.isClosed) _out.add(s);
  }

  @override
  Stream<PlaybackState> get states => _out.stream;

  @override
  PlaybackState get state => _state;

  @override
  Future<void> open(Uri url, Map<String, String> headers) async {
    _set(const PlaybackState(loading: true));
    try {
      await _player.setAudioSource(streamingSource(url, headers));
    } catch (_) {
      _set(const PlaybackState(failed: true));
      rethrow;
    }
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration to) => _player.seek(to);

  bool _earpiece = false;

  /// Earpiece: voice-call attributes in communication mode with the
  /// loudspeaker off, as a phone plays voicemail held to the ear. Speaker:
  /// ordinary media playback. Only while nothing else holds the call audio.
  @override
  Future<void> setSpeaker(bool on) async {
    if (_ios) {
      // Only ever called with no call up ([CallSafeMediaPlayer]).
      final s = await AudioSession.instance;
      return s.configure(iosPlaybackSession(speaker: on));
    }
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final am = AndroidAudioManager();
    await _player.setAndroidAudioAttributes(
      AndroidAudioAttributes(
        contentType: AndroidAudioContentType.speech,
        usage: on
            ? AndroidAudioUsage.media
            : AndroidAudioUsage.voiceCommunication,
      ),
    );
    await am.setMode(
      on
          ? AndroidAudioHardwareMode.normal
          : AndroidAudioHardwareMode.inCommunication,
    );
    await am.setSpeakerphoneOn(on);
    _earpiece = !on;
  }

  Future<void> _restoreAudio() async {
    if (!_earpiece) return;
    _earpiece = false;
    try {
      await AndroidAudioManager().setMode(AndroidAudioHardwareMode.normal);
    } catch (_) {}
  }

  @override
  Future<void> stop() async {
    await _player.stop();
    await _restoreAudio();
    _set(const PlaybackState());
  }

  @override
  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    await _player.dispose();
    await _restoreAudio();
    await _out.close();
  }
}

/// One player for Recents (voicemail) and Me (recordings), made on first use.
final mediaPlayerProvider = Provider<MediaPlayer>((ref) {
  final MediaPlayer p = defaultTargetPlatform == TargetPlatform.iOS
      ? CallSafeMediaPlayer(
          JustAudioMediaPlayer(),
          ref.watch(callEngineProvider),
          coming: ref.watch(callsComingProvider),
        )
      : JustAudioMediaPlayer();
  ref.onDispose(p.dispose);
  return p;
});

/// What the shared player has ready: `voicemail:<id>`, `recording:<id>`,
/// `greeting:<kind>`, or null. Each screen shows its own as loaded only while it
/// is, and nothing else says so.
final mediaOwnerProvider = NotifierProvider<MediaOwnerNotifier, String?>(
  MediaOwnerNotifier.new,
);

/// The one way to the player for Voicemail, Recordings and Greeting. The last tap
/// counts: what an earlier one was loading never plays. A page that is left takes
/// only its own with it.
class MediaOwnerNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Goes up with each tap, and as a page is left while it loads.
  int _request = 0;

  /// What the last one is still loading.
  String? _loading;

  MediaPlayer get _player => ref.read(mediaPlayerProvider);
  Set<String> get _calls => {
    for (final c in ref.read(callEngineProvider).activeCalls) c.id,
  };

  /// Pause, or play on, what [owner] has ready; else [play].
  Future<bool> toggle(
    String owner,
    Future<String> Function() signedUrl, {
    required bool Function() speaker,
  }) async {
    if (state != owner || _player.state.failed) {
      return play(owner, signedUrl, speaker: speaker);
    }
    _request++;
    _loading = null;
    await (_player.state.playing ? _player.pause() : _player.play());
    return false;
  }

  /// Loads the audio and plays it from the top. True when this is what started
  /// it: not for a second tap while it loads, nor when nobody waits for it any
  /// more, and then a failure is nobody's.
  Future<bool> play(
    String owner,
    Future<String> Function() signedUrl, {
    required bool Function() speaker,
  }) async {
    if (_loading == owner) return false;
    final mine = ++_request;
    _loading = owner;
    // It never begins over a call that came while it loaded.
    final calls = _calls;
    bool over() => _request != mine || !calls.containsAll(_calls);
    try {
      final (url, headers) = mediaRequest(
        await signedUrl(),
        ref.read(apiConfigProvider),
        ref.read(accessTokenProvider),
      );
      if (over()) return false;
      // The one before isn't there any more, though the player plays on while it
      // opens this one.
      state = null;
      await _player.open(url, headers);
      if (over()) return false;
      await _player.setSpeaker(speaker());
      if (over()) return false;
      state = owner;
      unawaited(_player.play());
      return true;
    } catch (_) {
      if (over()) return false;
      rethrow;
    } finally {
      if (_request == mine) {
        _loading = null;
        // Not begun, and the one before is gone: nothing may sound.
        if (state == null) unawaited(_player.stop().catchError((Object _) {}));
      }
    }
  }

  /// The page of [whose] (`recording`, or one `voicemail:<id>`) was left: what it
  /// was loading won't play, and what it plays stops. A call takes the page away
  /// too, and brings it back: that only pauses it, where it is.
  Future<void> leave(String whose) => _end(whose, pause: _calls.isNotEmpty);

  /// [whose] is gone, call or not; all of it by default.
  Future<void> stop([String? whose]) => _end(whose, pause: false);

  Future<void> _end(String? whose, {required bool pause}) async {
    bool its(String? owner) =>
        owner != null &&
        (whose == null || owner == whose || owner.startsWith('$whose:'));
    final loading = its(_loading);
    // Between two, the player has what is being opened.
    final has = its(state) || loading && state == null;
    if (loading) {
      _request++;
      _loading = null;
    }
    if (!has) return;
    if (pause) return _player.pause();
    final now = _request;
    await _player.stop();
    // Only now: a page is left while the tree builds.
    if (ref.mounted && _request == now && its(state)) state = null;
  }
}

final playbackProvider = StreamProvider<PlaybackState>((ref) {
  final p = ref.watch(mediaPlayerProvider);
  return p.states;
});
