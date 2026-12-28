// A call over what plays, in the whole app: the call's screen takes the page away
// and brings a new one, and what played is paused there, where it was. Signing out
// leaves nothing in the player.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/features/recents/call_safe_audio.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/app_harness.dart';
import '../support/just_audio_fakes.dart';
import '../support/phone.dart';

final _phones = TargetPlatformVariant(const {
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void main() {
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 30; i++) {
      // just_audio takes many turns of the real loop.
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump(const Duration(milliseconds: 20));
    }
  }

  Finder button(String label) => find.byWidgetPredicate(
    (w) => w is Semantics && (w.properties.label ?? '').startsWith(label),
  );

  Map<String, Object?> url(String path) => {
    'url': '/app/v1/media/$path',
    'expiresAt': '2026-12-23T10:35:00Z',
  };

  for (final (what, path) in [
    ('voicemail', '/recents'),
    ('recording', '/me/recordings'),
    ('greeting', '/recents/greeting'),
  ]) {
    testWidgets(
      'a call pauses a $what, and it keeps its place',
      variant: _phones,
      (t) async {
        usePhone(t);
        final e = FakeCallEngine(registerAfter: Duration.zero);
        await e.start();
        final player = FakeMediaPlayer();
        await t.pumpWidget(
          await appUnderTest(
            engine: e,
            player: player,
            accessToken: 't',
            api: FakeApi({
              'POST /voicemail/messages/${fx.voicemails.first['id']}/media-url':
                  (_) => url('v'),
              'POST /voicemail/messages/${fx.voicemails.first['id']}/read': (
                _,
              ) => null,
              'GET /recordings': (_) => {'items': fx.recordings},
              for (final r in fx.recordings)
                'POST /recordings/${r['id']}/media-url': (_) => url('r'),
              for (final g in fx.greetings)
                'POST /voicemail/greetings/${g['kind']}/media-url': (_) =>
                    url('g'),
            }),
          ),
        );
        await settle(t);
        final context = t.element(find.byType(Scaffold).first);
        final router = GoRouter.of(context);
        final c = ProviderScope.containerOf(context);
        if (what == 'voicemail') {
          c.read(recentsFilterProvider.notifier).set(RecentsFilter.voicemail);
        }
        router.go(path);
        await settle(t);
        Finder play() => what == 'greeting'
            ? find.text('Play')
            : button('Play').hitTestable();
        await t.tap(play().first);
        await settle(t);
        expect(player.state.playing, isTrue);
        await player.seek(const Duration(seconds: 40));

        late String id;
        await t.runAsync(
          () async => id = e.simulateIncoming(remoteNumber: '+61491570006'),
        );
        await settle(t);
        expect(find.byType(IncomingScreen), findsOneWidget);
        expect(player.state.playing, isFalse);
        await t.runAsync(() async => e.remoteHangup(id));
        await settle(t);
        expect(find.byType(IncomingScreen), findsNothing);
        expect(player.state.playing, isFalse, reason: 'only a tap plays it');
        expect(player.state.position, const Duration(seconds: 40));
        expect(c.read(mediaOwnerProvider), startsWith('$what:'));
        await t.tap(play().first);
        await settle(t);
        expect(player.state.playing, isTrue);
        expect(player.opened, hasLength(1), reason: 'not from the top');
        expect(player.state.position, const Duration(seconds: 40));

        // Signed out with it paused there.
        await player.pause();
        for (final wipe in c.read(localDataWipersProvider)) {
          await t.runAsync(
            () => wipe().timeout(const Duration(seconds: 1), onTimeout: () {}),
          );
        }
        expect(c.read(mediaOwnerProvider), isNull);
        expect(player.state.position, Duration.zero);
        await t.pumpWidget(const SizedBox());
        await e.dispose();
        await t.pump(const Duration(seconds: 5));
      },
    );
  }

  // The sound can be gone before the call's screen covers the page, and with the
  // phone's screen off the page is never covered. With the real player.
  for (final how in ['before the page is covered', 'after', 'the screen off']) {
    testWidgets(
      'a call takes the sound $how: silence afterwards, until a tap',
      variant: _phones,
      (t) async {
        usePhone(t);
        final e = FakeCallEngine(registerAfter: Duration.zero);
        await e.start();
        final decoder = FakeDecoder();
        final session = FakeAudioSession();
        final real = JustAudioMediaPlayer(session: Future.value(session));
        final ios = defaultTargetPlatform == TargetPlatform.iOS;
        final MediaPlayer player = ios
            ? CallSafeMediaPlayer(real, e, release: () async {})
            : real;
        final v = fx.voicemails.first['id'];
        await t.pumpWidget(
          await appUnderTest(
            engine: e,
            player: player,
            accessToken: 't',
            api: FakeApi({
              'POST /voicemail/messages/$v/media-url': (_) => url('v'),
              'POST /voicemail/messages/$v/read': (_) => null,
            }),
          ),
        );
        await settle(t);
        final context = t.element(find.byType(Scaffold).first);
        ProviderScope.containerOf(context)
            .read(recentsFilterProvider.notifier)
            .set(RecentsFilter.voicemail);
        GoRouter.of(context).go('/recents');
        await settle(t);
        final play = button('Play').hitTestable();
        await t.tap(play.first);
        await settle(t);
        expect(decoder.sounds, isTrue);
        final off = how == 'the screen off';
        void phone(List<AppLifecycleState> states) =>
            states.forEach(t.binding.handleAppLifecycleStateChanged);
        if (off) {
          phone([
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
          ]);
        }
        if (how.startsWith('before')) session.taken();
        late String id;
        await t.runAsync(
          () async => id = e.simulateIncoming(remoteNumber: '+61491570006'),
        );
        await settle(t);
        session.taken();
        await settle(t);
        await t.runAsync(() async => e.remoteHangup(id));
        await settle(t);
        session.back();
        await settle(t);
        expect(decoder.sounds, isFalse);
        expect(player.state.playing, isFalse);
        if (off) {
          phone([
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]);
          await settle(t);
        }
        // Shown as paused, and a tap plays on.
        await t.tap(play.first);
        await settle(t);
        expect(decoder.sounds, isTrue);
        await t.pumpWidget(const SizedBox());
        unawaited(player.dispose());
        await e.dispose();
        await t.pump(const Duration(seconds: 5));
      },
    );
  }
}
