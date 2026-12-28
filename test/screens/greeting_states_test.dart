// Voicemail greetings (the "Greeting" link from Voicemail): every state of
// the list and of the recording sheet, against fakes only. No microphone,
// no file on disk and no network.
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/recents/greeting_screen.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';

import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/phone.dart';

const _base = 'https://api.test.example/app/v1';

/// A recording that exists only in memory: deleting it is counted.
class _MemoryFile extends Fake implements File {
  int deletes = 0;

  @override
  String get path => 'greeting-test.m4a';

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    deletes++;
    return this;
  }
}

class _Recorder implements GreetingRecorder {
  int starts = 0;
  int stops = 0;
  int cancels = 0;
  Object? startError;
  File? next;

  @override
  Future<void> start() async {
    starts++;
    if (startError != null) throw startError!;
  }

  @override
  Future<File?> stop() async {
    stops++;
    return next;
  }

  @override
  Future<void> cancel() async => cancels++;

  @override
  Future<void> dispose() async {}
}

class _Harness {
  _Harness({List<Greeting>? greetings, this.greetingsFail = false})
    : greetings = greetings ?? _standard;

  static const _standard = [
    Greeting(kind: GreetingKind.unavailable, isCustom: false),
    Greeting(kind: GreetingKind.busy, isCustom: false),
    Greeting(kind: GreetingKind.name, isCustom: false),
  ];

  List<Greeting> greetings;
  bool greetingsFail;
  int loads = 0;
  final api = FakeApi();
  final player = FakeMediaPlayer();
  final mic = FakeMic();
  final recorder = _Recorder();
  final uploads = <(GreetingKind, File)>[];
  Object? uploadError;
  late ProviderContainer container;

  /// The page on the screen: 0. Behind another tab: 1. Closed: 2.
  final there = ValueNotifier(0);

  Widget build() => ProviderScope(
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
      greetingsProvider.overrideWith((ref) async {
        loads++;
        if (greetingsFail) throw StateError('offline');
        return greetings;
      }),
      mediaPlayerProvider.overrideWithValue(player),
      micPermissionProvider.overrideWithValue(mic),
      greetingRecorderProvider.overrideWith((ref) => recorder),
      greetingUploadProvider.overrideWithValue((kind, f) async {
        uploads.add((kind, f));
        if (uploadError != null) throw uploadError!;
        return Greeting(kind: kind, isCustom: true, durationSeconds: 3);
      }),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      home: Consumer(
        builder: (context, ref, _) {
          container = ProviderScope.containerOf(context);
          return Scaffold(
            body: ValueListenableBuilder(
              valueListenable: there,
              builder: (_, n, page) => n == 2
                  ? const SizedBox()
                  : TickerMode(enabled: n == 0, child: page!),
              child: const GreetingScreen(),
            ),
          );
        },
      ),
    ),
  );
}

class _Token extends AccessTokenNotifier {
  @override
  String? build() => 'test-access';
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

/// The row's own button: each greeting has a Record button, so pick by row.
/// (A row is the Column that holds its title and its Wrap of buttons.)
Finder _inRow(String title, String button) => find.descendant(
  of: find.ancestor(
    of: find.text(title),
    matching: find.byWidgetPredicate(
      (w) => w is Column && w.children.any((c) => c is Wrap),
    ),
  ),
  matching: find.text(button),
);

void main() {
  group('greeting text', () {
    test('titles name each kind', () {
      expect(greetingTitle(GreetingKind.unavailable), "When I can't answer");
      expect(greetingTitle(GreetingKind.busy), "When I'm on a call");
      expect(greetingTitle(GreetingKind.name), 'My name');
    });

    test(
      'subtitles: own recording with its length, standard, not recorded',
      () {
        expect(
          greetingSubtitle(
            const Greeting(
              kind: GreetingKind.busy,
              isCustom: true,
              durationSeconds: 75,
            ),
          ),
          'Your recording · 1:15',
        );
        expect(
          greetingSubtitle(
            const Greeting(kind: GreetingKind.busy, isCustom: true),
          ),
          'Your recording',
        );
        expect(
          greetingSubtitle(
            const Greeting(kind: GreetingKind.unavailable, isCustom: false),
          ),
          'The standard greeting',
        );
        expect(
          greetingSubtitle(
            const Greeting(kind: GreetingKind.name, isCustom: false),
          ),
          'Not recorded',
        );
      },
    );
  });

  group('GreetingScreen', () {
    testWidgets('a failed load says so instead of the rows', (tester) async {
      usePhone(tester);
      final h = _Harness(greetingsFail: true);
      await tester.pumpWidget(h.build());
      await _settle(tester);
      expect(
        find.text("Greetings didn't load. Try again in a moment."),
        findsOneWidget,
      );
      expect(find.text('Record'), findsNothing);
    });

    testWidgets('a missing kind shows as standard; own recordings get Play, '
        'and only the call greetings can go back to standard', (tester) async {
      usePhone(tester);
      final h = _Harness(
        greetings: const [
          Greeting(
            kind: GreetingKind.unavailable,
            isCustom: true,
            durationSeconds: 12,
          ),
          Greeting(kind: GreetingKind.name, isCustom: true),
        ],
      );
      await tester.pumpWidget(h.build());
      await _settle(tester);
      expect(find.text('Your recording · 0:12'), findsOneWidget);
      expect(find.text('The standard greeting'), findsOneWidget); // busy
      expect(find.text('Record again'), findsNWidgets(2));
      expect(find.text('Record'), findsOneWidget);
      expect(find.text('Play'), findsNWidgets(2));
      // "My name" has no standard to go back to.
      expect(find.text('Use the standard one'), findsOneWidget);
      expect(
        _inRow("When I can't answer", 'Use the standard one'),
        findsOneWidget,
      );
    });

    testWidgets('Play streams a fresh URL through the loudspeaker', (
      tester,
    ) async {
      usePhone(tester);
      final h = _Harness(
        greetings: const [
          Greeting(kind: GreetingKind.busy, isCustom: true, durationSeconds: 5),
        ],
      );
      h.api.routes['POST /voicemail/greetings/busy/media-url'] = (_) => {
        'url': '/media/greeting-busy',
        'expiresAt': '2026-12-23T10:05:00Z',
      };
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(find.text('Play'));
      await _settle(tester);
      expect(h.player.opened, hasLength(1));
      expect(
        h.player.opened.single.$1.toString(),
        'https://api.test.example/media/greeting-busy',
      );
      expect(h.player.speaker, [true]);
      expect(h.player.state.playing, isTrue);
      expect(h.container.read(mediaOwnerProvider), 'greeting:busy');
      expect(find.text("It didn't play. Try again."), findsNothing);
    });

    for (final how in ['Back', 'another tab']) {
      for (final during in ['plays', 'opens', "'s speaker is set"]) {
        testWidgets('$how while one $during: silence', (tester) async {
          usePhone(tester);
          final h = _Harness(
            greetings: const [
              Greeting(kind: GreetingKind.busy, isCustom: true),
            ],
          );
          h.api.routes['POST /voicemail/greetings/busy/media-url'] = (_) => {
            'url': '/media/greeting-busy',
            'expiresAt': '2026-12-23T10:05:00Z',
          };
          await tester.pumpWidget(h.build());
          await _settle(tester);
          final hold = Completer<void>();
          if (during == 'opens') h.player.opening = hold;
          if (during == "'s speaker is set") h.player.switching = hold;
          await tester.tap(find.text('Play'));
          await _settle(tester);
          expect(h.player.opened, hasLength(1));
          expect(h.player.state.playing, during == 'plays');
          h.there.value = how == 'Back' ? 2 : 1;
          await _settle(tester);
          hold.complete();
          await _settle(tester);
          expect(h.player.state.playing, isFalse);
          expect(h.container.read(mediaOwnerProvider), isNull);
        });
      }
    }

    for (final button in ['Record again', 'Use the standard one']) {
      testWidgets('$button: the old one is silent, and never plays again', (
        tester,
      ) async {
        usePhone(tester);
        final h = _Harness(
          greetings: const [Greeting(kind: GreetingKind.busy, isCustom: true)],
        );
        h.api.routes['POST /voicemail/greetings/busy/media-url'] = (_) => {
          'url': '/media/greeting-busy',
          'expiresAt': '2026-12-23T10:05:00Z',
        };
        h.api.routes['DELETE /voicemail/greetings/busy'] = (_) => null;
        await tester.pumpWidget(h.build());
        await _settle(tester);
        await tester.tap(find.text('Play'));
        await _settle(tester);
        expect(h.player.state.playing, isTrue);
        await tester.tap(find.text(button));
        await _settle(tester);
        expect(h.player.state.playing, isFalse);
        expect(h.container.read(mediaOwnerProvider), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      });
    }

    testWidgets("a refused Play says it didn't play", (tester) async {
      usePhone(tester);
      final h = _Harness(
        greetings: const [
          Greeting(kind: GreetingKind.unavailable, isCustom: true),
        ],
      );
      // No route: the fake API answers 404.
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(find.text('Play'));
      await _settle(tester);
      expect(find.text("It didn't play. Try again."), findsOneWidget);
      expect(h.player.opened, isEmpty);
    });

    testWidgets('Use the standard one deletes it and reads the list again', (
      tester,
    ) async {
      usePhone(tester);
      final h = _Harness(
        greetings: const [
          Greeting(kind: GreetingKind.unavailable, isCustom: true),
        ],
      );
      h.api.routes['DELETE /voicemail/greetings/unavailable'] = (_) => null;
      await tester.pumpWidget(h.build());
      await _settle(tester);
      expect(h.loads, 1);
      await tester.tap(find.text('Use the standard one'));
      await _settle(tester);
      expect(
        h.api.requests.map((r) => r.toString()),
        contains('DELETE /voicemail/greetings/unavailable'),
      );
      expect(h.loads, 2);
      expect(find.text("That didn't save. Try again."), findsNothing);
    });

    testWidgets("a refused reset says it didn't save and keeps the list", (
      tester,
    ) async {
      usePhone(tester);
      final h = _Harness(
        greetings: const [
          Greeting(kind: GreetingKind.unavailable, isCustom: true),
        ],
      );
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(find.text('Use the standard one'));
      await _settle(tester);
      expect(find.text("That didn't save. Try again."), findsOneWidget);
      expect(h.loads, 1);
    });

    testWidgets('Record with the microphone refused asks for it and opens '
        'no sheet', (tester) async {
      usePhone(tester);
      final h = _Harness();
      h.mic
        ..granted = false
        ..grantOnRequest = false;
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(_inRow('My name', 'Record'));
      await _settle(tester);
      expect(h.mic.requests, 1);
      expect(
        find.text(
          'Recording needs the microphone. Allow it in Settings, then try '
          'again.',
        ),
        findsOneWidget,
      );
      expect(find.byType(RecordGreetingSheet), findsNothing);
      expect(h.recorder.starts, 0);
    });

    testWidgets('Record, Stop, Save: uploads that kind and reads the list '
        'again', (tester) async {
      usePhone(tester);
      final h = _Harness();
      final file = _MemoryFile();
      h.recorder.next = file;
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(_inRow("When I'm on a call", 'Record'));
      await _settle(tester);
      expect(find.byType(RecordGreetingSheet), findsOneWidget);
      expect(h.recorder.starts, 1);
      expect(find.text('Stop'), findsOneWidget);
      expect(find.text('Save'), findsNothing);

      await tester.tap(find.text('Stop'));
      await _settle(tester);
      expect(h.recorder.stops, 1);
      expect(find.text('Stop'), findsNothing);
      expect(find.text('Save'), findsOneWidget);

      await tester.tap(find.text('Save'));
      await _settle(tester);
      expect(h.uploads.single.$1, GreetingKind.busy);
      expect(h.uploads.single.$2, same(file));
      expect(find.byType(RecordGreetingSheet), findsNothing);
      expect(h.loads, 2);
      // The upload owns the file now: the sheet doesn't delete it.
      expect(file.deletes, 0);
    });
  });

  group('RecordGreetingSheet', () {
    testWidgets("an upload that fails says so; the recording stays for "
        'another Save', (tester) async {
      usePhone(tester);
      final h = _Harness();
      final file = _MemoryFile();
      h.recorder.next = file;
      h.uploadError = DioException(requestOptions: RequestOptions());
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(_inRow("When I can't answer", 'Record'));
      await _settle(tester);
      await tester.tap(find.text('Stop'));
      await _settle(tester);
      await tester.tap(find.text('Save'));
      await _settle(tester);
      expect(find.text("It didn't upload. Try again."), findsOneWidget);
      expect(find.byType(RecordGreetingSheet), findsOneWidget);
      expect(file.deletes, 0);

      h.uploadError = null;
      await tester.tap(find.text('Save'));
      await _settle(tester);
      expect(h.uploads, hasLength(2));
      expect(find.byType(RecordGreetingSheet), findsNothing);
    });

    testWidgets('Record again throws the take away and records afresh', (
      tester,
    ) async {
      usePhone(tester);
      final h = _Harness();
      final first = _MemoryFile();
      h.recorder.next = first;
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(_inRow("When I can't answer", 'Record'));
      await _settle(tester);
      await tester.tap(find.text('Stop'));
      await _settle(tester);
      await tester.tap(find.text('Record again').last);
      await _settle(tester);
      expect(first.deletes, 1);
      expect(h.recorder.starts, 2);
      expect(find.text('Stop'), findsOneWidget);

      // Cancel while recording stops the recorder and closes the sheet.
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(h.recorder.cancels, 1);
      expect(find.byType(RecordGreetingSheet), findsNothing);
      expect(h.uploads, isEmpty);
      expect(h.loads, 1);
    });

    testWidgets('Cancel after Stop deletes the take, no recorder cancel', (
      tester,
    ) async {
      usePhone(tester);
      final h = _Harness();
      final file = _MemoryFile();
      h.recorder.next = file;
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(_inRow('My name', 'Record'));
      await _settle(tester);
      await tester.tap(find.text('Stop'));
      await _settle(tester);
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(h.recorder.cancels, 0);
      expect(file.deletes, 1);
      expect(find.byType(RecordGreetingSheet), findsNothing);
    });

    testWidgets('nothing recorded: Save stays off', (tester) async {
      usePhone(tester);
      final h = _Harness(); // the recorder hands back no file
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(_inRow('My name', 'Record'));
      await _settle(tester);
      await tester.tap(find.text('Stop'));
      await _settle(tester);
      await tester.tap(find.text('Save'), warnIfMissed: false);
      await _settle(tester);
      expect(h.uploads, isEmpty);
      expect(find.byType(RecordGreetingSheet), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
    });

    testWidgets("a recorder that won't start says so", (tester) async {
      usePhone(tester);
      final h = _Harness();
      h.recorder.startError = StateError('busy');
      await tester.pumpWidget(h.build());
      await _settle(tester);
      await tester.tap(_inRow('My name', 'Record'));
      await _settle(tester);
      expect(find.text("Recording didn't start."), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(find.byType(RecordGreetingSheet), findsNothing);
    });
  });
}
