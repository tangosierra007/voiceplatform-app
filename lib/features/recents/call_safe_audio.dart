import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:call_engine/call_engine.dart';

import 'greetings.dart';
import 'media_player.dart';

/// iPhone: the app has one audio session, and during a call it is CallKit's.
/// Setting its category, or activating or closing it, from here would cut or
/// reroute the call. So nothing in this file touches the session while the
/// engine holds a call, and playing and recording stop when one starts. (On
/// Android each player has its own audio focus and attributes.)
bool _callUp(CallEngine engine) =>
    engine.activeCalls.any((c) => c.state != CallState.ended);

/// A call that a push has put on the screen and the engine doesn't have yet. The
/// user can answer it already, and then the session is CallKit's (IOS-67).
class _ComingCall {
  _ComingCall(this._now);
  final DateTime Function() _now;
  DateTime? _since;

  /// As long as the iPhone may wait for a call its push announced: 10 seconds, or
  /// 13 once the user has answered it (`CallCoordinator.answeredInviteTimeout`).
  /// Nobody tells us of that answer, so it's always the longer one.
  static const _comesWithin = Duration(seconds: 13);

  void shown() => _since = _now();
  void over() => _since = null;
  bool get isExpected {
    final since = _since;
    return since != null && _now().difference(since) < _comesWithin;
  }
}

/// The session for playback: the loudspeaker, or the earpiece as a phone
/// plays voicemail held to the ear. Only play-and-record reaches the
/// earpiece; it doesn't need the microphone permission to play.
AudioSessionConfiguration iosPlaybackSession({required bool speaker}) =>
    AudioSessionConfiguration(
      avAudioSessionCategory: speaker
          ? AVAudioSessionCategory.playback
          : AVAudioSessionCategory.playAndRecord,
      avAudioSessionCategoryOptions: speaker
          ? AVAudioSessionCategoryOptions.none
          : AVAudioSessionCategoryOptions.allowBluetooth |
                AVAudioSessionCategoryOptions.allowBluetoothA2dp,
      avAudioSessionMode: AVAudioSessionMode.spokenAudio,
    );

/// The session for recording a greeting.
final iosRecordingSession = AudioSessionConfiguration(
  avAudioSessionCategory: AVAudioSessionCategory.playAndRecord,
  avAudioSessionCategoryOptions:
      AVAudioSessionCategoryOptions.defaultToSpeaker |
      AVAudioSessionCategoryOptions.allowBluetooth,
  avAudioSessionMode: AVAudioSessionMode.spokenAudio,
);

/// Takes the session to record with.
Future<void> takeRecordingSession() async {
  final s = await AudioSession.instance;
  await s.configure(iosRecordingSession);
  if (!await s.setActive(true)) throw StateError('no audio session');
}

/// Gives the session back, so music another app was playing carries on.
Future<void> releaseAudioSession() async {
  try {
    final s = await AudioSession.instance;
    await s.setActive(
      false,
      avAudioSessionSetActiveOptions:
          AVAudioSessionSetActiveOptions.notifyOthersOnDeactivation,
    );
  } catch (_) {
    // Still in use, or never taken.
  }
}

/// The iPhone's player: [inner], kept out of the way of calls.
class CallSafeMediaPlayer implements MediaPlayer {
  CallSafeMediaPlayer(
    this.inner,
    this._engine, {
    this.release = releaseAudioSession,
    Stream<void> coming = const Stream.empty(),
    DateTime Function() now = DateTime.now,
  }) : _comingCall = _ComingCall(now) {
    _calls = _engine.calls.listen((c) {
      if (c.state == CallState.ended) {
        _comingCall.over();
      } else {
        _makeWay();
      }
    });
    _coming = coming.listen((_) {
      _comingCall.shown();
      _makeWay();
    });
  }

  void _makeWay() {
    _routed = false;
    if (inner.state.playing) unawaited(inner.pause());
  }

  /// A call has the session, or may at any moment.
  bool get _callHasIt => _callUp(_engine) || _comingCall.isExpected;
  final _ComingCall _comingCall;
  late final StreamSubscription<void> _coming;

  final MediaPlayer inner;
  final CallEngine _engine;
  final Future<void> Function() release;
  late final StreamSubscription<CallSnapshot> _calls;
  bool? _speaker;
  bool _played = false;

  /// The route is as [_speaker] says: no call has come since.
  bool _routed = false;

  /// Goes up with all that ends a [play] still waiting for its route.
  int _turn = 0;

  @override
  Stream<PlaybackState> get states => inner.states;

  @override
  PlaybackState get state => inner.state;

  @override
  Future<void> open(Uri url, Map<String, String> headers) {
    if (_callHasIt) return Future.error(const CallInProgress());
    _turn++;
    return inner.open(url, headers);
  }

  /// Does nothing while a call is up. The route is set again after one: a call
  /// leaves the session its own way.
  @override
  Future<void> play() async {
    if (_callHasIt) return;
    final speaker = _speaker;
    final mine = ++_turn;
    if (speaker != null && !_routed) await setSpeaker(speaker);
    if (_callHasIt || _turn != mine) return;
    _played = true;
    await inner.play();
  }

  @override
  Future<void> pause() {
    _turn++;
    return inner.pause();
  }

  @override
  Future<void> seek(Duration to) => inner.seek(to);

  /// During a call only remembered, for the next [play].
  @override
  Future<void> setSpeaker(bool on) async {
    _speaker = on;
    if (_callHasIt) return;
    _routed = true;
    await inner.setSpeaker(on);
  }

  Future<void> _giveBack() async {
    if (!_played || _callHasIt) return;
    _played = false;
    await release();
  }

  @override
  Future<void> stop() async {
    _turn++;
    await inner.stop();
    await _giveBack();
  }

  @override
  Future<void> dispose() async {
    await _calls.cancel();
    await _coming.cancel();
    await inner.dispose();
    await _giveBack();
  }
}

/// The iPhone's greeting recorder: [inner], stopped by a call. What was
/// recorded up to then is kept, and [stop] returns it.
///
/// It must stop before the call is answered. While it records, `record_darwin`
/// starts its audio engine again by itself whenever the session changes, as a
/// call makes it do. Once stopped it can't (IOS-67). A call answered before the
/// platform has sent it reaches [CallEngine.calls] too late for that, so
/// [coming] tells of it when it first shows.
class CallSafeGreetingRecorder implements GreetingRecorder {
  CallSafeGreetingRecorder(
    this.inner,
    this._engine, {
    this.take = takeRecordingSession,
    this.release = releaseAudioSession,
    Stream<void> coming = const Stream.empty(),
    DateTime Function() now = DateTime.now,
  }) : _comingCall = _ComingCall(now) {
    _calls = _engine.calls.listen((c) {
      if (c.state == CallState.ended) {
        _comingCall.over();
      } else {
        _makeWay();
      }
    });
    _coming = coming.listen((_) {
      _comingCall.shown();
      _makeWay();
    });
  }

  void _makeWay() {
    if (!_recording) return;
    _recording = false;
    // Not open yet: [start] closes it again as soon as it is.
    if (_starting) return;
    _cut = inner.stop().catchError((Object _) => null);
  }

  final _ComingCall _comingCall;
  late final StreamSubscription<void> _coming;

  /// A call has the session, or may at any moment.
  bool get _callHasIt => _callUp(_engine) || _comingCall.isExpected;

  final GreetingRecorder inner;
  final CallEngine _engine;

  /// [start] is waiting for the microphone to open.
  bool _starting = false;
  final Future<void> Function() take;
  final Future<void> Function() release;
  late final StreamSubscription<CallSnapshot> _calls;
  bool _recording = false;
  bool _disposed = false;

  /// The recording a call cut short, until [stop] or [cancel] asks for it.
  Future<File?>? _cut;

  /// Throws [CallInProgress], with the microphone closed, when a call is up or
  /// one came (or the recording was cancelled) while it was opening.
  @override
  Future<void> start() async {
    if (_callHasIt) throw const CallInProgress();
    _cut = null;
    await take();
    if (_callHasIt) throw const CallInProgress();
    if (_disposed) {
      await _giveBack();
      throw StateError('closed');
    }
    _recording = true;
    _starting = true;
    try {
      await inner.start();
    } catch (_) {
      _recording = false;
      await _giveBack();
      rethrow;
    } finally {
      _starting = false;
    }
    if (_recording) return;
    try {
      await inner.cancel();
    } catch (_) {
      // Closed already.
    }
    await _giveBack();
    throw const CallInProgress();
  }

  Future<void> _giveBack() async {
    if (!_callHasIt) await release();
  }

  @override
  Future<File?> stop() async {
    final cut = _cut;
    _cut = null;
    _recording = false;
    final file = await (cut ?? inner.stop());
    await _giveBack();
    return file;
  }

  @override
  Future<void> cancel() async {
    final cut = _cut;
    _cut = null;
    _recording = false;
    if (cut == null) {
      await inner.cancel();
    } else {
      try {
        await (await cut)?.delete();
      } catch (_) {}
    }
    await _giveBack();
  }

  /// The cut recording goes too: once closed, no one can ask for it.
  @override
  Future<void> dispose() async {
    _disposed = true;
    await _calls.cancel();
    await _coming.cancel();
    final recording = _recording;
    _recording = false;
    final cut = _cut;
    _cut = null;
    if (cut != null) {
      try {
        await (await cut)?.delete();
      } catch (_) {}
    }
    await inner.dispose();
    if (recording) await _giveBack();
  }
}
