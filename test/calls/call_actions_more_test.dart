// startCallWith's less common endings, the call book's transfer reset and
// "Call from my desk phone instead", against a scripted engine and an API in
// memory. Numbers are extensions; nothing is dialled and nothing leaves the
// test.
import 'dart:convert';

import 'package:call_engine/call_engine.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/call_fakes.dart';
import '../support/fake_api.dart';

/// The fake engine with its active calls, hold, resume and call scripted.
class _Engine extends FakeCallEngine {
  _Engine() : super(registerAfter: Duration.zero);

  /// Thrown by the next [call] when set.
  Object? callError;
  bool resumeFails = false;
  List<CallSnapshot> active = const [];
  final log = <String>[];

  @override
  List<CallSnapshot> get activeCalls => active;

  @override
  Future<void> hold(String callId) async => log.add('hold $callId');

  @override
  Future<void> resume(String callId) async {
    log.add('resume $callId');
    if (resumeFails) throw NoSuchCall(callId);
  }

  @override
  Future<String> call(String number, {String? callerId}) async {
    log.add('call $number');
    final e = callError;
    if (e != null) throw e;
    return 'c-new';
  }
}

const _connected = CallSnapshot(
  id: 'c-1',
  direction: CallDirection.outgoing,
  state: CallState.connected,
  remoteNumber: '203',
);

Future<(ProviderContainer, BuildContext)> _pump(
  WidgetTester t,
  _Engine engine, {
  FakeMic? mic,
}) async {
  final c = ProviderContainer(
    overrides: [
      callEngineProvider.overrideWithValue(engine),
      micPermissionProvider.overrideWithValue(mic ?? FakeMic()),
    ],
  );
  addTearDown(c.dispose);
  late BuildContext ctx;
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (x) {
              ctx = x;
              return const SizedBox();
            },
          ),
        ),
      ),
    ),
  );
  return (c, ctx);
}

void main() {
  group('startCallWith', () {
    testWidgets('the engine says the microphone is refused: AppMicrophone', (
      t,
    ) async {
      final engine = _Engine()..callError = const MicrophoneDenied();
      final (c, ctx) = await _pump(t, engine);
      final id = startCallWith(ctx, c.read, '202');
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      Navigator.of(ctx).pop();
      await t.pumpAndSettle();
      expect(await id, isNull);
      expect(engine.log, ['call 202']);
    });

    testWidgets(
      'a call put on hold for it comes back; one ended meanwhile is let go',
      (t) async {
        final engine = _Engine()
          ..active = const [_connected]
          ..resumeFails = true
          ..callError = const MicrophoneDenied();
        final (c, ctx) = await _pump(t, engine);
        final id = startCallWith(ctx, c.read, '202');
        await t.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);
        Navigator.of(ctx).pop();
        await t.pumpAndSettle();
        expect(await id, isNull);
        expect(engine.log, ['hold c-1', 'call 202', 'resume c-1']);
      },
    );

    testWidgets(
      'anything else that goes wrong: the held call comes back, the error goes on',
      (t) async {
        final engine = _Engine()
          ..active = const [_connected]
          ..callError = StateError('engine gone');
        final (c, ctx) = await _pump(t, engine);
        await expectLater(
          startCallWith(ctx, c.read, '202'),
          throwsA(isA<StateError>()),
        );
        expect(engine.log, ['hold c-1', 'call 202', 'resume c-1']);
      },
    );

    testWidgets('it starts: the caller ID used is kept for the call screen', (
      t,
    ) async {
      final engine = _Engine();
      final (c, ctx) = await _pump(t, engine);
      final id = await startCallWith(ctx, c.read, '202');
      expect(id, 'c-new');
      expect(c.read(callBookProvider).callerIds.containsKey('c-new'), isTrue);
    });
  });

  test(
    'the call book: Talk to them first ends, and the transfer is cleared',
    () {
      final c = ProviderContainer(
        overrides: [callEngineProvider.overrideWithValue(FakeCallEngine())],
      );
      addTearDown(c.dispose);
      final book = c.read(callBookProvider.notifier);
      book.startTransfer('c-1', 'c-2');
      expect(c.read(callBookProvider).transfer, ('c-1', 'c-2'));
      book.endTransfer();
      expect(c.read(callBookProvider).transfer, isNull);
    },
  );

  group('Call from my desk phone instead', () {
    late FakeApi api;
    late ProviderContainer c;
    setUp(() {
      api = FakeApi({
        'POST /calls/via-desk-phone': (_) => {'deskPhone': 'Desk phone 202'},
      });
      c = ProviderContainer(
        overrides: [
          dioProvider.overrideWithValue(
            Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
              ..httpClientAdapter = api,
          ),
        ],
      );
    });
    tearDown(() => c.dispose());

    test(
      'returns the desk phone that rings; the default caller ID is left out',
      () async {
        final ids = [for (final j in fx.callerIds) CallerId.fromJson(j)];
        final call = c.read(deskPhoneCallProvider);
        expect(await call('203', null), 'Desk phone 202');
        expect(
          await call('203', ids.firstWhere((i) => i.isDefault)),
          'Desk phone 202',
        );
        expect(
          await call('203', ids.firstWhere((i) => i.value == 'withheld')),
          'Desk phone 202',
        );
        final bodies = [
          for (final r in api.requests)
            jsonDecode(r.body) as Map<String, Object?>,
        ];
        expect(bodies.map((b) => b['number']), ['203', '203', '203']);
        expect(bodies[0]['callerId'], isNull);
        expect(bodies[1]['callerId'], isNull);
        expect(bodies[2]['callerId'], 'withheld');
      },
    );
  });
}
