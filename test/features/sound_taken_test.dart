// The sound lost to something else, with the real player: a call, another app, a short
// notification, headphones pulled out. What played waits for a tap, at its place, and
// is shown as paused.
import 'dart:io';

import 'package:audio_session/audio_session.dart' show AudioInterruptionType;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';

import '../support/just_audio_fakes.dart';

void main() {
  // just_audio's own rule would play on by itself afterwards, and none of its tests
  // or ours can tell it of a lost sound away from a phone.
  test('just_audio leaves the interruptions to us', () {
    final code = File('lib/features/recents/media_player.dart')
        .readAsStringSync();
    expect('AudioPlayer('.allMatches(code), hasLength(1));
    expect(code, contains('handleInterruptions: false,'));
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  Future<void> soon() => Future<void>.delayed(const Duration(milliseconds: 30));

  for (final phone in [TargetPlatform.android, TargetPlatform.iOS]) {
    group(phone.name, () {
      late FakeAudioSession session;
      late FakeDecoder decoder;
      late JustAudioMediaPlayer p;

      setUp(() async {
        debugDefaultTargetPlatformOverride = phone;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        decoder = FakeDecoder();
        session = FakeAudioSession();
        p = JustAudioMediaPlayer(session: Future.value(session));
        await p.open(Uri.parse('https://api.example.test/media/t'), const {});
        await p.setSpeaker(true);
        p.play().ignore();
        await soon();
        await p.seek(const Duration(seconds: 40));
        await soon();
        expect(p.state.playing, isTrue);
        expect(decoder.sounds, isTrue);
      });

      for (final (what, lost) in [
        (
          'a call or another app takes it for a while',
          AudioInterruptionType.pause,
        ),
        ('another app takes it for good', AudioInterruptionType.unknown),
      ]) {
        test('$what: paused at its place, until a tap', () async {
          session.taken(lost);
          await soon();
          expect(p.state.playing, isFalse);
          expect(decoder.sounds, isFalse);
          session.back();
          await soon();
          expect(p.state.playing, isFalse);
          expect(decoder.sounds, isFalse);
          expect(p.state.position.inSeconds, 40);
          p.play().ignore();
          await soon();
          expect(p.state.playing, isTrue);
          expect(decoder.sounds, isTrue);
          expect(p.state.position.inSeconds, 40);
        });
      }

      test('a short sound over it: it plays on', () async {
        session.taken(AudioInterruptionType.duck);
        await soon();
        expect(p.state.playing, isTrue);
        session.back(AudioInterruptionType.duck);
        await soon();
        expect(decoder.sounds, isTrue);
      });

      test('headphones pulled out: paused', () async {
        session.headphonesOut();
        await soon();
        expect(p.state.playing, isFalse);
        expect(decoder.sounds, isFalse);
      });
    });
  }
}
