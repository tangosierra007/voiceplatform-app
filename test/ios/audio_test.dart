// iPhone: playing a voicemail or recording a greeting never touches the audio
// session while CallKit has it.
import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/features/recents/call_safe_audio.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';

import '../support/call_fakes.dart';

class _Recorder implements GreetingRecorder {
  final log = <String>[];
  File? file;
  bool fail = false;
  Completer<void>? opening;

  @override
  Future<void> start() async {
    if (fail) throw StateError('no');
    await opening?.future;
    log.add('start');
  }

  @override
  Future<File?> stop() async {
    log.add('stop');
    return file;
  }

  @override
  Future<void> cancel() async => log.add('cancel');

  @override
  Future<void> dispose() async => log.add('dispose');
}

void main() {
  late FakeCallEngine engine;
  final session = <String>[];
  Future<void> take() async => session.add('take');
  Future<void> release() async => session.add('release');
  final url = Uri.parse('https://api.example.test/app/v1/media/t');

  setUp(() async {
    session.clear();
    engine = FakeCallEngine(registerAfter: Duration.zero);
    await engine.start();
  });
  tearDown(() => engine.dispose());

  String ring() => engine.simulateIncoming(remoteNumber: '0355501200');

  group('player', () {
    test('a call pauses it; it does not start again by itself', () async {
      final inner = FakeMediaPlayer();
      final p = CallSafeMediaPlayer(inner, engine, release: release);
      await p.open(url, const {});
      await p.setSpeaker(false);
      await p.play();
      expect(p.state.playing, isTrue);
      final id = ring();
      await pumpEventQueue();
      expect(p.state.playing, isFalse);
      engine.remoteHangup(id);
      await pumpEventQueue();
      expect(p.state.playing, isFalse);
      // Played again, the route is set afresh.
      inner.speaker.clear();
      await p.play();
      expect(inner.speaker, [false]);
      expect(p.state.playing, isTrue);
    });

    for (final (what, end) in [
      ('paused', (CallSafeMediaPlayer p) => p.pause()),
      ('stopped', (CallSafeMediaPlayer p) => p.stop()),
      ('another opened', (CallSafeMediaPlayer p) => p.open(url, const {})),
    ]) {
      test('$what while it waits for its route after a call: it does not '
          'play', () async {
        final inner = FakeMediaPlayer();
        final p = CallSafeMediaPlayer(inner, engine, release: release);
        await p.open(url, const {});
        await p.setSpeaker(true);
        final id = ring();
        await pumpEventQueue();
        engine.remoteHangup(id);
        await pumpEventQueue();
        final route = inner.switching = Completer<void>();
        final plays = p.play();
        await pumpEventQueue();
        await end(p);
        route.complete();
        await plays;
        expect(p.state.playing, isFalse);
      });
    }

    test('nothing touches the session during a call', () async {
      final inner = FakeMediaPlayer();
      final p = CallSafeMediaPlayer(inner, engine, release: release);
      await p.open(url, const {});
      await p.setSpeaker(true);
      await p.play();
      final id = ring();
      await pumpEventQueue();
      inner.speaker.clear();
      await expectLater(p.open(url, const {}), throwsA(isA<CallInProgress>()));
      await p.setSpeaker(false);
      await p.play();
      await p.stop();
      expect(inner.speaker, isEmpty);
      expect(inner.opened, hasLength(1));
      expect(p.state.playing, isFalse);
      expect(session, isEmpty);
      // Afterwards the choice made meanwhile holds, and stop gives it back.
      engine.remoteHangup(id);
      await pumpEventQueue();
      await p.play();
      expect(inner.speaker, [false]);
      await p.stop();
      expect(session, ['release']);
      await p.stop();
      expect(session, ['release'], reason: 'once');
    });

    // Answered on iOS's screen before the platform has sent the call: the
    // player would take the audio session from it.
    test('not before a call that a push has announced', () async {
      final coming = StreamController<void>.broadcast(sync: true);
      addTearDown(coming.close);
      var now = DateTime(2026, 12, 23, 9);
      final inner = FakeMediaPlayer();
      final p = CallSafeMediaPlayer(
        inner,
        engine,
        release: release,
        coming: coming.stream,
        now: () => now,
      );
      await p.open(url, const {});
      await p.play();
      coming.add(null);
      await pumpEventQueue();
      expect(p.state.playing, isFalse);
      inner.speaker.clear();
      await p.setSpeaker(true);
      await p.play();
      await p.stop();
      expect(p.state.playing, isFalse);
      expect(inner.speaker, isEmpty);
      expect(session, isEmpty);
      await expectLater(p.open(url, const {}), throwsA(isA<CallInProgress>()));
      // Answered, it may still come.
      now = now.add(const Duration(seconds: 12));
      await p.play();
      expect(p.state.playing, isFalse);
      // It never came.
      now = now.add(const Duration(seconds: 1));
      await p.play();
      expect(p.state.playing, isTrue);
      await p.dispose();
    });
  });

  group('greeting recorder', () {
    test('takes the session, records, gives it back', () async {
      final inner = _Recorder();
      final r = CallSafeGreetingRecorder(
        inner,
        engine,
        take: take,
        release: release,
      );
      await r.start();
      await r.stop();
      expect(session, ['take', 'release']);
      expect(inner.log, ['start', 'stop']);
    });

    test('refused during a call; a start that fails gives it back', () async {
      final inner = _Recorder()..fail = true;
      final r = CallSafeGreetingRecorder(
        inner,
        engine,
        take: take,
        release: release,
      );
      await expectLater(r.start(), throwsStateError);
      expect(session, ['take', 'release']);
      session.clear();
      ring();
      await expectLater(r.start(), throwsA(isA<CallInProgress>()));
      expect(session, isEmpty);
    });

    test('ended while it was starting: closed again, and said so', () async {
      for (final byCall in [true, false]) {
        session.clear();
        final inner = _Recorder()..opening = Completer<void>();
        final r = CallSafeGreetingRecorder(
          inner,
          engine,
          take: take,
          release: release,
        );
        final refused = expectLater(r.start(), throwsA(isA<CallInProgress>()));
        await pumpEventQueue();
        String? id;
        if (byCall) {
          id = ring();
        } else {
          await r.cancel();
        }
        await pumpEventQueue();
        inner.opening!.complete();
        await refused;
        expect(inner.log.last, 'cancel');
        if (id == null) {
          expect(session.last, 'release');
        } else {
          expect(session, ['take'], reason: "the session is CallKit's now");
          engine.remoteHangup(id);
          await pumpEventQueue();
        }
        await r.dispose();
      }
    });

    test('a call stops it and keeps what was recorded', () async {
      final dir = Directory.systemTemp.createTempSync('greeting');
      addTearDown(() => dir.deleteSync(recursive: true));
      final inner = _Recorder()
        ..file = (File('${dir.path}/g.m4a')..writeAsStringSync('x'));
      final r = CallSafeGreetingRecorder(
        inner,
        engine,
        take: take,
        release: release,
      );
      await r.start();
      ring();
      await pumpEventQueue();
      expect(inner.log, ['start', 'stop']);
      expect(await r.stop(), inner.file);
      expect(inner.log, ['start', 'stop'], reason: 'once');
      expect(session, ['take'], reason: "the session is CallKit's now");
    });

    group('a call on the screen before the engine has it', () {
      late StreamController<void> coming;
      late DateTime now;
      setUp(() {
        coming = StreamController<void>.broadcast(sync: true);
        now = DateTime(2026, 12, 23, 9);
      });
      tearDown(() => coming.close());

      CallSafeGreetingRecorder recorder(_Recorder inner) =>
          CallSafeGreetingRecorder(
            inner,
            engine,
            take: take,
            release: release,
            coming: coming.stream,
            now: () => now,
          );

      test('stops it at once, and only once', () async {
        final inner = _Recorder();
        final r = recorder(inner);
        await r.start();
        coming.add(null);
        expect(inner.log, ['start', 'stop']);
        ring();
        await pumpEventQueue();
        await r.stop();
        expect(inner.log, ['start', 'stop']);
        expect(session, ['take'], reason: "the session is CallKit's now");
        await r.dispose();
      });

      test('while it was starting: closed again', () async {
        final inner = _Recorder()..opening = Completer<void>();
        final r = recorder(inner);
        final refused = expectLater(r.start(), throwsA(isA<CallInProgress>()));
        await pumpEventQueue();
        coming.add(null);
        inner.opening!.complete();
        await refused;
        expect(inner.log, ['start', 'cancel']);
        expect(session, ['take']);
        await r.dispose();
      });

      test('no recording until the call has been, or never came', () async {
        final r = recorder(_Recorder());
        coming.add(null);
        await expectLater(r.start(), throwsA(isA<CallInProgress>()));
        engine.remoteHangup(ring());
        await pumpEventQueue();
        await r.start();
        await r.cancel();
        coming.add(null);
        now = now.add(const Duration(seconds: 12));
        await expectLater(r.start(), throwsA(isA<CallInProgress>()));
        now = now.add(const Duration(seconds: 1));
        await r.start();
        await r.dispose();
      });
    });

    test('cancelled after a call cut it: the file goes', () async {
      final dir = Directory.systemTemp.createTempSync('greeting');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/g.m4a')..writeAsStringSync('x');
      final r = CallSafeGreetingRecorder(
        _Recorder()..file = file,
        engine,
        take: take,
        release: release,
      );
      await r.start();
      ring();
      await pumpEventQueue();
      await r.cancel();
      expect(file.existsSync(), isFalse);
    });
  });

  test('the loudspeaker plays; only play-and-record reaches the earpiece', () {
    final loud = iosPlaybackSession(speaker: true);
    final ear = iosPlaybackSession(speaker: false);
    expect(loud.avAudioSessionCategory, AVAudioSessionCategory.playback);
    expect(ear.avAudioSessionCategory, AVAudioSessionCategory.playAndRecord);
    expect(
      ear.avAudioSessionCategoryOptions!.contains(
        AVAudioSessionCategoryOptions.defaultToSpeaker,
      ),
      isFalse,
    );
  });
}
