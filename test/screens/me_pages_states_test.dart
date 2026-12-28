// Me's settings pages on their own, against fakes only: Signed-in devices
// (which ring, signing another out), Recordings (play, pause, the empty
// and failed lists, leaving stops playback) and "When I don't answer"
// (loading, the choices, what Save sends).
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/features/me/me_data.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart'
    show callEngineProvider;
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/me/me_pages.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';

import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/phone.dart';

const _base = 'https://api.test.example/app/v1';
final _now = DateTime(2026, 12, 23, 10, 30);

class _Token extends AccessTokenNotifier {
  @override
  String? build() => 'test-access';
}

/// One settings page in a ProviderScope with a fake API and a fixed clock.
Widget _page(
  Widget page, {
  required FakeApi api,
  FakeMediaPlayer? player,
  List<Override> overrides = const [],
}) => ProviderScope(
  retry: (_, _) => null,
  overrides: [
    apiConfigProvider.overrideWithValue(
      const ApiConfig(baseUrl: _base, platform: 'android', appVersion: '1.0.0'),
    ),
    accessTokenProvider.overrideWith(_Token.new),
    dioProvider.overrideWith(
      (ref) => Dio(BaseOptions(baseUrl: _base))..httpClientAdapter = api,
    ),
    clockProvider.overrideWithValue(() => _now),
    mediaPlayerProvider.overrideWithValue(player ?? FakeMediaPlayer()),
    ...overrides,
  ],
  child: MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(body: page),
  ),
);

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

final _thisPhone = DeviceSummary(
  id: 'd-phone',
  kind: DeviceSummaryKind.android,
  label: 'Pixel 8',
  isThisDevice: true,
  rings: true,
  canSignOut: false,
);
final _laptop = DeviceSummary(
  id: 'd-laptop',
  kind: DeviceSummaryKind.windows,
  label: 'Work laptop',
  isThisDevice: false,
  rings: false,
  canSignOut: true,
  lastSeenAt: _now.subtract(const Duration(days: 1)),
);
final _deskPhone = DeviceSummary(
  id: 'd-desk',
  kind: DeviceSummaryKind.deskPhone,
  label: 'Desk phone 202',
  isThisDevice: false,
  rings: true,
  canSignOut: false,
);

void main() {
  group('Signed-in devices', () {
    Override devices(List<DeviceSummary> Function() list, List<int> loads) =>
        devicesProvider.overrideWith((ref) async {
          loads.add(1);
          return list();
        });

    testWidgets('each device as it is: this phone, last used, and no '
        'switch for a desk phone', (tester) async {
      usePhone(tester);
      final loads = <int>[];
      await tester.pumpWidget(
        _page(
          const DevicesScreen(),
          api: FakeApi(),
          overrides: [
            devices(() => [_thisPhone, _laptop, _deskPhone], loads),
          ],
        ),
      );
      await _settle(tester);
      expect(find.text('Signed-in devices'), findsOneWidget);
      expect(find.text('Pixel 8 (this phone)'), findsOneWidget);
      expect(find.text('Rings for your calls'), findsOneWidget);
      expect(find.text('Work laptop'), findsOneWidget);
      expect(find.text('Last used Yesterday'), findsOneWidget);
      expect(find.text('Desk phone 202'), findsOneWidget);
      // The phone and the laptop switch; the desk phone is set in the portal.
      expect(find.byType(Switch), findsNWidgets(2));
      // Only the laptop can be signed out from here.
      expect(find.text('Sign out'), findsOneWidget);
    });

    testWidgets("this phone, not ringing, says it doesn't ring", (
      tester,
    ) async {
      usePhone(tester);
      final quiet = DeviceSummary(
        id: 'd-phone',
        kind: DeviceSummaryKind.android,
        label: 'Pixel 8',
        isThisDevice: true,
        rings: false,
        canSignOut: false,
      );
      await tester.pumpWidget(
        _page(
          const DevicesScreen(),
          api: FakeApi(),
          overrides: [
            devices(() => [quiet], []),
          ],
        ),
      );
      await _settle(tester);
      expect(find.text("Doesn't ring for your calls"), findsOneWidget);
    });

    testWidgets('the Rings switch sends the change and reads the list again', (
      tester,
    ) async {
      usePhone(tester);
      final loads = <int>[];
      final api = FakeApi({
        'PATCH /me/devices/d-laptop': (r) => {
          'id': 'd-laptop',
          'kind': 'windows',
          'label': 'Work laptop',
          'isThisDevice': false,
          'rings': true,
          'canSignOut': true,
        },
      });
      await tester.pumpWidget(
        _page(
          const DevicesScreen(),
          api: api,
          overrides: [
            devices(() => [_thisPhone, _laptop], loads),
          ],
        ),
      );
      await _settle(tester);
      expect(loads, hasLength(1));
      await tester.tap(find.byType(Switch).last);
      await _settle(tester);
      final patch = api.requests.singleWhere((r) => r.method == 'PATCH');
      expect(patch.path, '/me/devices/d-laptop');
      expect(patch.body, contains('"rings":true'));
      expect(loads, hasLength(2));
      expect(find.text("That didn't save. Try again."), findsNothing);
    });

    testWidgets("a refused switch says it didn't save", (tester) async {
      usePhone(tester);
      final loads = <int>[];
      final api = FakeApi({
        'PATCH /me/devices/d-phone': (r) => (500, {'error': 'internal'}),
      });
      await tester.pumpWidget(
        _page(
          const DevicesScreen(),
          api: api,
          overrides: [
            devices(() => [_thisPhone], loads),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.byType(Switch));
      await _settle(tester);
      expect(find.text("That didn't save. Try again."), findsOneWidget);
      expect(loads, hasLength(1));
    });

    testWidgets('Sign out asks first; Cancel sends nothing', (tester) async {
      usePhone(tester);
      final api = FakeApi();
      await tester.pumpWidget(
        _page(
          const DevicesScreen(),
          api: api,
          overrides: [
            devices(() => [_laptop], []),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('Sign out'));
      await _settle(tester);
      expect(find.text('Sign out Work laptop?'), findsOneWidget);
      expect(
        find.text('Calls stop ringing there straight away.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(find.text('Sign out Work laptop?'), findsNothing);
      expect(api.requests, isEmpty);
    });

    testWidgets('Sign out, confirmed: signs that device out and reads the '
        'list again', (tester) async {
      usePhone(tester);
      final loads = <int>[];
      var signedOut = false;
      final api = FakeApi({
        'POST /me/devices/d-laptop/sign-out': (r) {
          signedOut = true;
          return null;
        },
      });
      await tester.pumpWidget(
        _page(
          const DevicesScreen(),
          api: api,
          overrides: [
            devices(
              () => signedOut ? [_thisPhone] : [_thisPhone, _laptop],
              loads,
            ),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('Sign out'));
      await _settle(tester);
      // The dialog's own button (the row's link is behind it).
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Sign out'),
        ),
      );
      await _settle(tester);
      expect(api.requests.single.path, '/me/devices/d-laptop/sign-out');
      expect(loads, hasLength(2));
      expect(find.text('Work laptop'), findsNothing);
    });

    testWidgets("a refused sign-out says it didn't work", (tester) async {
      usePhone(tester);
      await tester.pumpWidget(
        _page(
          const DevicesScreen(),
          api: FakeApi(), // 404 for everything
          overrides: [
            devices(() => [_laptop], []),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('Sign out'));
      await _settle(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Sign out'),
        ),
      );
      await _settle(tester);
      expect(find.text("That didn't work. Try again."), findsOneWidget);
    });

    testWidgets('no devices, and a list that failed', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(
        _page(
          const DevicesScreen(),
          api: FakeApi(),
          overrides: [devices(() => [], [])],
        ),
      );
      await _settle(tester);
      expect(find.text('No devices.'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _page(
          const DevicesScreen(),
          api: FakeApi(),
          overrides: [
            devicesProvider.overrideWith((ref) async => throw StateError('x')),
          ],
        ),
      );
      await _settle(tester);
      expect(
        find.text("Devices didn't load. Try again in a moment."),
        findsOneWidget,
      );
    });
  });

  group('Recordings', () {
    final recording = Recording(
      id: 'rec-1',
      at: _now.subtract(const Duration(days: 1)),
      direction: RecordingDirection.incoming,
      number: '206',
      name: 'Mia Rossi',
      durationSeconds: 252,
    );
    final outgoing = Recording(
      id: 'rec-2',
      at: _now.subtract(const Duration(minutes: 30)),
      direction: RecordingDirection.outgoing,
      number: '207',
      durationSeconds: 9,
    );

    testWidgets('rows: who, which way, when and how long', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(
        _page(
          const RecordingsScreen(),
          api: FakeApi(),
          overrides: [
            recordingsProvider.overrideWith(
              (ref) async => [recording, outgoing],
            ),
          ],
        ),
      );
      await _settle(tester);
      expect(find.text('Mia Rossi'), findsOneWidget);
      expect(find.text('Incoming · Yesterday · 4:12'), findsOneWidget);
      // No name: the number (an extension) stands in.
      expect(find.text('207'), findsOneWidget);
      expect(find.text('Outgoing · 10:00 am · 0:09'), findsOneWidget);
      expect(find.bySemanticsLabel('Play Mia Rossi'), findsOneWidget);
      expect(find.bySemanticsLabel('Play 207'), findsOneWidget);
    });

    testWidgets('Play streams it on the loudspeaker; Pause pauses; leaving '
        'stops it', (tester) async {
      usePhone(tester);
      final player = FakeMediaPlayer();
      final api = FakeApi({
        'POST /recordings/rec-1/media-url': (r) => {
          'url': '/media/rec-1',
          'expiresAt': '2026-12-23T10:35:00Z',
        },
      });
      await tester.pumpWidget(
        _page(
          const RecordingsScreen(),
          api: api,
          player: player,
          overrides: [
            recordingsProvider.overrideWith((ref) async => [recording]),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
      await _settle(tester);
      expect(
        player.opened.single.$1.toString(),
        'https://api.test.example/media/rec-1',
      );
      expect(player.speaker, [true]);
      expect(player.state.playing, isTrue);
      expect(find.bySemanticsLabel('Pause'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Pause'));
      await _settle(tester);
      expect(player.state.playing, isFalse);
      expect(find.bySemanticsLabel('Play Mia Rossi'), findsOneWidget);
      // The same recording again: no second URL, it carries on.
      await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
      await _settle(tester);
      expect(player.opened, hasLength(1));
      expect(player.state.playing, isTrue);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(player.state.playing, isFalse);
      expect(player.state.duration, isNull, reason: 'stopped, not paused');
    });

    testWidgets('to another tab: it stops, also when it was about to play', (
      tester,
    ) async {
      usePhone(tester);
      final player = FakeMediaPlayer();
      Completer<void>? hold;
      final api = FakeApi({
        'POST /recordings/rec-1/media-url': (r) async {
          await hold?.future;
          return {'url': '/media/rec-1', 'expiresAt': '2026-12-23T10:35:00Z'};
        },
      });
      final shown = ValueNotifier(true);
      await tester.pumpWidget(
        _page(
          ValueListenableBuilder(
            valueListenable: shown,
            builder: (_, on, page) => TickerMode(enabled: on, child: page!),
            child: const RecordingsScreen(),
          ),
          api: api,
          player: player,
          overrides: [
            recordingsProvider.overrideWith((ref) async => [recording]),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
      await _settle(tester);
      expect(player.state.playing, isTrue);
      shown.value = false;
      await _settle(tester);
      expect(player.state.playing, isFalse);

      shown.value = true;
      await _settle(tester);
      hold = Completer();
      await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
      await _settle(tester);
      shown.value = false;
      await _settle(tester);
      hold.complete();
      await _settle(tester);
      expect(player.state.playing, isFalse);
    });

    testWidgets('two taps, and the first answer comes last: the second plays', (
      tester,
    ) async {
      usePhone(tester);
      final player = FakeMediaPlayer();
      final slow = Completer<void>();
      Map<String, Object?> url(String id) => {
        'url': '/media/$id',
        'expiresAt': '2026-12-23T10:35:00Z',
      };
      await tester.pumpWidget(
        _page(
          const RecordingsScreen(),
          api: FakeApi({
            'POST /recordings/rec-1/media-url': (r) async {
              await slow.future;
              return url('rec-1');
            },
            'POST /recordings/rec-2/media-url': (r) => url('rec-2'),
          }),
          player: player,
          overrides: [
            recordingsProvider.overrideWith(
              (ref) async => [recording, outgoing],
            ),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
      await tester.tap(find.bySemanticsLabel('Play 207'));
      await _settle(tester);
      slow.complete();
      await _settle(tester);
      expect(player.opened.last.$1.path, '/media/rec-2');
      expect(player.state.playing, isTrue);
    });

    testWidgets(
      'back to the one that played while another loads: that one plays',
      (tester) async {
        usePhone(tester);
        final player = FakeMediaPlayer();
        await tester.pumpWidget(
          _page(
            const RecordingsScreen(),
            api: FakeApi({
              for (final id in ['rec-1', 'rec-2'])
                'POST /recordings/$id/media-url': (r) => {
                  'url': '/media/$id',
                  'expiresAt': '2026-12-23T10:35:00Z',
                },
            }),
            player: player,
            overrides: [
              recordingsProvider.overrideWith(
                (ref) async => [recording, outgoing],
              ),
            ],
          ),
        );
        await _settle(tester);
        await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
        await _settle(tester);
        player.opening = Completer();
        await tester.tap(find.bySemanticsLabel('Play 207'));
        await _settle(tester);
        final hold = player.opening!;
        player.opening = null;
        await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
        await _settle(tester);
        hold.complete();
        await _settle(tester);
        expect(player.opened.last.$1.path, '/media/rec-1');
        expect(player.state.playing, isTrue);
      },
    );

    for (final how in ['Back', 'another tab']) {
      for (final during in ['opens', "'s speaker is set"]) {
        testWidgets('$how while a second one $during: silence', (tester) async {
          usePhone(tester);
          final player = FakeMediaPlayer();
          final there = ValueNotifier(0);
          await tester.pumpWidget(
            _page(
              ValueListenableBuilder(
                valueListenable: there,
                builder: (_, n, page) => n == 2
                    ? const SizedBox()
                    : TickerMode(enabled: n == 0, child: page!),
                child: const RecordingsScreen(),
              ),
              api: FakeApi({
                for (final id in ['rec-1', 'rec-2'])
                  'POST /recordings/$id/media-url': (r) => {
                    'url': '/media/$id',
                    'expiresAt': '2026-12-23T10:35:00Z',
                  },
              }),
              player: player,
              overrides: [
                recordingsProvider.overrideWith(
                  (ref) async => [recording, outgoing],
                ),
              ],
            ),
          );
          await _settle(tester);
          await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
          await _settle(tester);
          expect(player.state.playing, isTrue);
          final hold = Completer<void>();
          during == 'opens' ? player.opening = hold : player.switching = hold;
          await tester.tap(find.bySemanticsLabel('Play 207'));
          await _settle(tester);
          expect(player.opened.last.$1.path, '/media/rec-2');
          final speaker = player.speaker.length;
          there.value = how == 'Back' ? 2 : 1;
          await _settle(tester);
          expect(player.state.playing, isFalse);
          hold.complete();
          await _settle(tester);
          expect(player.state.playing, isFalse);
          // It may belong to a voicemail by now.
          expect(player.speaker, hasLength(speaker));
        });
      }
    }

    testWidgets('a call over a recording only pauses it', (tester) async {
      usePhone(tester);
      final player = FakeMediaPlayer();
      final engine = FakeCallEngine();
      final shown = ValueNotifier(true);
      await tester.pumpWidget(
        _page(
          ValueListenableBuilder(
            valueListenable: shown,
            builder: (_, on, page) => TickerMode(enabled: on, child: page!),
            child: const RecordingsScreen(),
          ),
          api: FakeApi({
            'POST /recordings/rec-1/media-url': (r) => {
              'url': '/media/rec-1',
              'expiresAt': '2026-12-23T10:35:00Z',
            },
          }),
          player: player,
          overrides: [
            callEngineProvider.overrideWithValue(engine),
            recordingsProvider.overrideWith((ref) async => [recording]),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
      await _settle(tester);
      await player.seek(const Duration(seconds: 40));
      await tester.runAsync(engine.start);
      // Its screen covers the page, and Android pauses the player.
      final id = engine.simulateIncoming(remoteNumber: '+61491570737');
      await player.pause();
      shown.value = false;
      await _settle(tester);
      expect(engine.activeCalls, hasLength(1));
      engine.remoteHangup(id);
      shown.value = true;
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
      await _settle(tester);
      expect(player.state.playing, isTrue);
      expect(player.opened, hasLength(1), reason: 'started from the top');
      expect(player.state.position, const Duration(seconds: 40));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
      await engine.dispose();
    });

    testWidgets("a recording that won't play says so", (tester) async {
      usePhone(tester);
      final player = FakeMediaPlayer();
      await tester.pumpWidget(
        _page(
          const RecordingsScreen(),
          api: FakeApi(), // the media URL is refused (404)
          player: player,
          overrides: [
            recordingsProvider.overrideWith((ref) async => [recording]),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Play Mia Rossi'));
      await _settle(tester);
      expect(
        find.text("This recording didn't play. Try again."),
        findsOneWidget,
      );
      expect(player.opened, isEmpty);
    });

    testWidgets('no recordings, and a list that failed', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(
        _page(
          const RecordingsScreen(),
          api: FakeApi(),
          overrides: [recordingsProvider.overrideWith((ref) async => [])],
        ),
      );
      await _settle(tester);
      expect(find.text('No recorded calls.'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _page(
          const RecordingsScreen(),
          api: FakeApi(),
          overrides: [
            recordingsProvider.overrideWith(
              (ref) async => throw StateError('x'),
            ),
          ],
        ),
      );
      await _settle(tester);
      expect(
        find.text("Recordings didn't load. Try again in a moment."),
        findsOneWidget,
      );
    });
  });

  group("When I don't answer", () {
    const settings = CallSettings(
      ringDevices: [],
      ringSeconds: 20,
      thenTo: CallSettingsThenTo.voicemail,
      followMeTo: '206',
      followMeSeconds: 20,
      followMeConfirm: true,
      forwardAlwaysTo: '207',
    );

    testWidgets('while the settings load, it says so', (tester) async {
      usePhone(tester);
      final never = Completer<CallSettings?>();
      await tester.pumpWidget(
        _page(
          const CallSettingsScreen(),
          api: FakeApi(),
          overrides: [callSettingsProvider.overrideWith((ref) => never.future)],
        ),
      );
      await _settle(tester);
      expect(find.text('Loading your call settings.'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
    });

    testWidgets('the saved numbers fill the fields; each choice changed goes '
        'out on Save', (tester) async {
      usePhone(tester);
      final saves = <Map<String, Object?>>[];
      await tester.pumpWidget(
        _page(
          const CallSettingsScreen(),
          api: FakeApi(),
          overrides: [
            callSettingsProvider.overrideWith((ref) async => settings),
            callSettingsSaveProvider.overrideWithValue(({
              required ringSeconds,
              required followMeTo,
              required followMeSeconds,
              required followMeConfirm,
              required forwardAlwaysTo,
            }) async {
              saves.add({
                'ringSeconds': ringSeconds,
                'followMeTo': followMeTo,
                'followMeSeconds': followMeSeconds,
                'followMeConfirm': followMeConfirm,
                'forwardAlwaysTo': forwardAlwaysTo,
              });
              return settings;
            }),
          ],
        ),
      );
      await _settle(tester);
      final fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      expect(fields.first.controller!.text, '206');
      expect(fields.last.controller!.text, '207');
      expect(find.bySemanticsLabel('Mobile rings for'), findsOneWidget);

      // Ring 30 s (the first row), mobile 30 s (the second), no press 1.
      await tester.tap(find.text('30 s').first);
      await tester.pump();
      await tester.tap(find.text('30 s').last);
      await tester.pump();
      await tester.ensureVisible(find.byType(Switch));
      await tester.tap(find.byType(Switch));
      await tester.pump();
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await _settle(tester);
      expect(saves.single, {
        'ringSeconds': 30,
        'followMeTo': '206',
        'followMeSeconds': 30,
        'followMeConfirm': false,
        'forwardAlwaysTo': '207',
      });
    });

    testWidgets('an empty mobile hides its ring time and press-1 choice', (
      tester,
    ) async {
      usePhone(tester);
      await tester.pumpWidget(
        _page(
          const CallSettingsScreen(),
          api: FakeApi(),
          overrides: [
            callSettingsProvider.overrideWith(
              (ref) async => const CallSettings(
                ringDevices: [],
                ringSeconds: 15,
                thenTo: CallSettingsThenTo.voicemail,
              ),
            ),
          ],
        ),
      );
      await _settle(tester);
      expect(find.bySemanticsLabel('Mobile rings for'), findsNothing);
      expect(find.byType(Switch), findsNothing);
      await tester.enterText(find.byType(TextField).first, '206');
      await tester.pump();
      expect(find.bySemanticsLabel('Mobile rings for'), findsOneWidget);
      expect(find.byType(Switch), findsOneWidget);
    });
  });
}
