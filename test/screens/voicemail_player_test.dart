// The voicemail list's player card logic (VoicemailPlayerNotifier) on its
// own, against a fake API and a fake player: play, pause, carry on,
// loudspeaker, seek, another screen taking the player, and deleting the
// message that is loaded.
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/features/recents/voicemail_actions.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';

import '../support/app_harness.dart' show quietLiveEvents;
import '../support/call_fakes.dart';
import '../support/fake_api.dart';

const _base = 'https://api.test.example/app/v1';

class _Token extends AccessTokenNotifier {
  @override
  String? build() => 'test-access';
}

VoicemailMessage _message(String id, {bool heard = false}) => VoicemailMessage(
  id: id,
  boxId: 'box-mine',
  boxName: 'Mine',
  at: DateTime.utc(2026, 12, 23, 9),
  number: '206',
  name: 'Mia Rossi',
  durationSeconds: 31,
  heard: heard,
);

({ProviderContainer c, FakeApi api, FakeMediaPlayer player}) _setUp() {
  final api = FakeApi({
    'POST /voicemail/messages/m1/media-url': (r) => {
      'url': '/media/vm-m1',
      'expiresAt': '2026-12-23T09:05:00Z',
    },
    'POST /voicemail/messages/m2/media-url': (r) => {
      'url': '/media/vm-m2',
      'expiresAt': '2026-12-23T09:05:00Z',
    },
    'POST /voicemail/messages/m1/read': (r) => null,
    'POST /voicemail/messages/m1/delete': (r) => null,
  });
  final player = FakeMediaPlayer();
  final c = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      apiConfigProvider.overrideWithValue(
        const ApiConfig(
          baseUrl: _base,
          platform: 'android',
          appVersion: '1.0.0',
        ),
      ),
      accessTokenProvider.overrideWith(_Token.new),
      dioProvider.overrideWith(
        (ref) => Dio(BaseOptions(baseUrl: _base))..httpClientAdapter = api,
      ),
      mediaPlayerProvider.overrideWithValue(player),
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
    ],
  );
  addTearDown(c.dispose);
  c.listen(voicemailPlayerProvider, (_, _) {});
  return (c: c, api: api, player: player);
}

List<String> _sent(FakeApi api) => [for (final r in api.requests) '$r'];

void main() {
  test(
    'the first play fetches a URL, loads it, plays and marks it heard',
    () async {
      final s = _setUp();
      final vm = s.c.read(voicemailPlayerProvider.notifier);
      await vm.toggle(_message('m1'));
      await pumpEventQueue();
      expect(
        s.player.opened.single.$1.toString(),
        'https://api.test.example/media/vm-m1',
      );
      expect(s.player.state.playing, isTrue);
      expect(s.player.speaker, [false], reason: 'the earpiece by default');
      expect(s.c.read(voicemailPlayerProvider).loadedId, 'm1');
      expect(s.c.read(mediaOwnerProvider), 'voicemail:m1');
      expect(_sent(s.api), [
        'POST /voicemail/messages/m1/media-url',
        'POST /voicemail/messages/m1/read',
      ]);
      expect(s.api.requests.last.body, contains('"heard":true'));
    },
  );

  test('a heard message is not marked again', () async {
    final s = _setUp();
    await s.c
        .read(voicemailPlayerProvider.notifier)
        .toggle(_message('m1', heard: true));
    await pumpEventQueue();
    expect(_sent(s.api), ['POST /voicemail/messages/m1/media-url']);
  });

  test('the loaded message: pause, then carry on, with no new URL', () async {
    final s = _setUp();
    final vm = s.c.read(voicemailPlayerProvider.notifier);
    final m = _message('m1', heard: true);
    await vm.toggle(m);
    await pumpEventQueue();
    await vm.toggle(m);
    expect(s.player.state.playing, isFalse);
    await vm.toggle(m);
    expect(s.player.state.playing, isTrue);
    expect(s.player.opened, hasLength(1));
  });

  test('another message loads its own URL', () async {
    final s = _setUp();
    final vm = s.c.read(voicemailPlayerProvider.notifier);
    await vm.toggle(_message('m1', heard: true));
    await vm.toggle(_message('m2', heard: true));
    await pumpEventQueue();
    expect(s.player.opened, hasLength(2));
    expect(s.c.read(voicemailPlayerProvider).loadedId, 'm2');
    expect(s.c.read(mediaOwnerProvider), 'voicemail:m2');
  });

  test('loudspeaker and seek go to the player; the speaker choice stays for '
      'the next message', () async {
    final s = _setUp();
    final vm = s.c.read(voicemailPlayerProvider.notifier);
    await vm.setSpeaker(true);
    expect(s.c.read(voicemailPlayerProvider).speaker, isTrue);
    await vm.toggle(_message('m1', heard: true));
    await vm.seek(const Duration(seconds: 12));
    expect(s.player.state.position, const Duration(seconds: 12));
    expect(s.player.speaker, [true, true]);
  });

  test(
    'another screen taking the player unloads the card, speaker kept',
    () async {
      final s = _setUp();
      final vm = s.c.read(voicemailPlayerProvider.notifier);
      await vm.setSpeaker(true);
      await vm.toggle(_message('m1', heard: true));
      s.c.read(mediaOwnerProvider.notifier).set('recording:rec-1');
      final state = s.c.read(voicemailPlayerProvider);
      expect(state.loadedId, isNull);
      expect(state.speaker, isTrue);
    },
  );

  test('deleting the loaded message stops it and unloads the card', () async {
    final s = _setUp();
    final vm = s.c.read(voicemailPlayerProvider.notifier);
    await vm.toggle(_message('m1', heard: true));
    await pumpEventQueue();
    expect(s.player.state.playing, isTrue);
    await vm.delete(_message('m1', heard: true));
    expect(s.player.state.playing, isFalse);
    expect(s.player.state.duration, isNull, reason: 'stopped');
    expect(s.c.read(voicemailPlayerProvider).loadedId, isNull);
    expect(_sent(s.api).last, 'POST /voicemail/messages/m1/delete');
    expect(s.c.read(voicemailPendingProvider), isEmpty);
  });

  test('a refused delete throws, and leaves no count change behind', () async {
    final s = _setUp();
    final vm = s.c.read(voicemailPlayerProvider.notifier);
    await expectLater(vm.delete(_message('m2')), throwsA(isA<DioException>()));
    expect(s.c.read(voicemailPendingProvider), isEmpty);
  });

  test(
    'Stop with nothing loaded does nothing; with one loaded, stops it',
    () async {
      final s = _setUp();
      final vm = s.c.read(voicemailPlayerProvider.notifier);
      await vm.stop();
      expect(s.player.opened, isEmpty);
      await vm.toggle(_message('m1', heard: true));
      await vm.stop();
      expect(s.player.state.playing, isFalse);
      expect(s.c.read(voicemailPlayerProvider).loadedId, isNull);
    },
  );
}
