// The real player (JustAudioMediaPlayer on just_audio), with only what lies under it
// faked: the phone's decoder and its audio session.
import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Tells who has the sound, as the phone does.
class FakeAudioSession implements AudioSession {
  final _events = StreamController<AudioInterruptionEvent>.broadcast();
  final _noisy = StreamController<void>.broadcast();

  void taken([AudioInterruptionType type = AudioInterruptionType.pause]) =>
      _events.add(AudioInterruptionEvent(true, type));
  void back([AudioInterruptionType type = AudioInterruptionType.pause]) =>
      _events.add(AudioInterruptionEvent(false, type));
  void headphonesOut() => _noisy.add(null);

  @override
  Stream<AudioInterruptionEvent> get interruptionEventStream => _events.stream;
  @override
  Stream<void> get becomingNoisyEventStream => _noisy.stream;
  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// The phone's decoder under just_audio, by its channels. It decodes nothing, and
/// says at once that it is ready.
class FakeDecoder {
  FakeDecoder() {
    for (final (name, answer) in [
      ('com.ryanheise.audio_session', null),
      ('com.ryanheise.av_audio_session', null),
      ('com.ryanheise.android_audio_manager', true),
    ]) {
      _on(name, (_) => answer);
    }
    _on('com.ryanheise.just_audio.methods', (call) {
      final id = (call.arguments as Map?)?['id'] as String?;
      if (call.method == 'init') _open(id!);
      if (call.method != 'init') sounds = false;
      return call.method == 'init' ? null : const <String, Object?>{};
    });
  }

  static TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  static void _on(String name, Object? Function(MethodCall call) f) =>
      _messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (call) async => f(call),
      );

  /// Something can be heard.
  bool sounds = false;

  void _open(String id) {
    MockStreamHandlerEventSink? events;
    var at = 0;
    void ready() => events?.success({
      'processingState': 3,
      'updateTime': DateTime.now().millisecondsSinceEpoch,
      'updatePosition': at,
      'bufferedPosition': at,
      'duration': 75000000,
      'currentIndex': 0,
    });
    for (final kind in ['events', 'data']) {
      _messenger.setMockStreamHandler(
        EventChannel('com.ryanheise.just_audio.$kind.$id'),
        MockStreamHandler.inline(
          onListen: (_, sink) {
            if (kind == 'events') events = sink;
          },
        ),
      );
    }
    _on('com.ryanheise.just_audio.methods.$id', (call) {
      final args = call.arguments as Map? ?? const {};
      switch (call.method) {
        case 'load':
          at = args['initialPosition'] as int? ?? 0;
          ready();
          return {'duration': 75000000};
        case 'seek':
          at = args['position'] as int? ?? 0;
          ready();
        case 'play':
          sounds = true;
        case 'pause' || 'dispose':
          sounds = false;
      }
      return const <String, Object?>{};
    });
  }
}
