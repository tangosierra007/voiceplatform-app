// The data layer's smaller paths, each against an API in memory (FakeApi):
// push kinds that need no list on screen, marking Recents seen, the Me
// lists signed in and out, the timed Do not disturb refetch, the SSE parser's
// id field, lists read entry by entry, and the crash transport dropping what
// it can't scrub. Nothing leaves the test.
import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/account_cache.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/diagnostics/diagnostics.dart';
import 'package:voiceplatform_app/engine/phone_extras.dart';
import 'package:voiceplatform_app/engine/push_handler.dart';
import 'package:voiceplatform_app/features/me/me_data.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/net/read_each.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

const _user = '60000000-0000-4000-8000-000000000001';

class _Token extends AccessTokenNotifier {
  _Token(this.first);
  final String? first;
  @override
  String? build() => first;
}

/// `GET /config` counted, not asked.
class _CountedConfig extends AppConfigNotifier {
  int checks = 0;
  @override
  AppConfig? build() => null;
  @override
  Future<void> check() async => checks++;
}

/// Pushes that arrived while the app was not running.
class _PendingExtras extends FakeExtras {
  _PendingExtras(this.pending);
  final List<VpPushMessage> pending;
  @override
  Future<List<VpPushMessage>> takePendingPushes() async => pending;
}

/// The app's providers against [api], signed in with [token] (none: null).
Future<ProviderContainer> _open(
  FakeApi api, {
  String? token = 't1',
  ScriptedAuth? auth,
  DateTime Function()? clock,
  List<Override> extra = const [],
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final c = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      authProvider.overrideWith(
        () => auth ?? ScriptedAuth(const SignedIn(_user)),
      ),
      accessTokenProvider.overrideWith(() => _Token(token)),
      dioProvider.overrideWithValue(
        Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
          ..httpClientAdapter = api,
      ),
      if (clock != null) clockProvider.overrideWithValue(clock),
      ...extra,
    ],
  );
  addTearDown(c.dispose);
  return c;
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('data pushes that fetch no list', () {
    test(
      'signed out: the session is checked; config: GET /config is asked',
      () async {
        final extras = FakeExtras();
        final auth = ScriptedAuth(const SignedIn(_user));
        final config = _CountedConfig();
        final c = await _open(
          FakeApi(),
          auth: auth,
          extra: [
            phoneExtrasProvider.overrideWithValue(extras),
            appConfigProvider.overrideWith(() => config),
          ],
        );
        c.read(pushHandlerProvider);
        extras.push(VpPushType.signedOut);
        extras.push(VpPushType.config);
        await _settle();
        expect(auth.calls, ['onSignedOutPush']);
        expect(config.checks, 1);
      },
    );

    test(
      'pushes kept while the app was closed are acted on at start',
      () async {
        final auth = ScriptedAuth(const SignedIn(_user));
        final config = _CountedConfig();
        final c = await _open(
          FakeApi(),
          auth: auth,
          extra: [
            phoneExtrasProvider.overrideWithValue(
              _PendingExtras(const [
                VpPushMessage(VpPushType.config, 'p1'),
                VpPushMessage(VpPushType.signedOut, 'p2'),
                VpPushMessage(VpPushType.config, 'p3'),
              ]),
            ),
            appConfigProvider.overrideWith(() => config),
          ],
        );
        c.read(pushHandlerProvider);
        await _settle();
        await _settle();
        expect(config.checks, 2);
        expect(auth.calls, ['onSignedOutPush']);
      },
    );
  });

  group('Recents seen', () {
    test(
      'posts the time, forgets the live badges and asks for Me again',
      () async {
        var meAsks = 0;
        final api = FakeApi({
          'POST /history/seen': (_) => null,
          'GET /me': (_) {
            meAsks++;
            return fx.me(status: 'available');
          },
        });
        final at = DateTime.utc(2026, 12, 23, 10, 30);
        final c = await _open(api, clock: () => at);
        c.listen(meProvider, (_, _) {});
        await c.read(meProvider.future);
        expect(meAsks, 1);

        await c.read(markHistorySeenProvider)();
        await c.read(meProvider.future);

        final seen = api.requests.singleWhere((r) => r.path == '/history/seen');
        expect(seen.method, 'POST');
        expect(jsonDecode(seen.body), {'upTo': '2026-12-23T10:30:00.000Z'});
        expect(c.read(liveBadgesProvider), isNull);
        expect(meAsks, 2);
      },
    );

    test(
      'a refusal is left for next time: nothing thrown, Me not asked',
      () async {
        final api = FakeApi({
          'POST /history/seen': (_) =>
              (500, {'error': 'internal', 'message': 'No'}),
        });
        final c = await _open(api);
        await c.read(markHistorySeenProvider)();
        expect(api.requests.map((r) => '$r'), ['POST /history/seen']);
      },
    );
  });

  group('Me lists', () {
    FakeApi meApi() => FakeApi({
      'GET /me/call-settings': (_) => fx.callSettings,
      'GET /me/devices': (_) => fx.devices,
      'GET /recordings': (_) => {'items': fx.recordings},
      'GET /voicemail/greetings': (_) => fx.greetings,
    });

    test('signed in: each list is fetched', () async {
      final api = meApi();
      final c = await _open(api);
      final settings = await c.read(callSettingsProvider.future);
      expect(settings!.ringSeconds, 15);
      expect(
        await c.read(devicesProvider.future),
        hasLength(fx.devices.length),
      );
      expect(
        await c.read(recordingsProvider.future),
        hasLength(fx.recordings.length),
      );
      expect(
        await c.read(greetingsProvider.future),
        hasLength(fx.greetings.length),
      );
      expect(api.requests.map((r) => r.path), [
        '/me/call-settings',
        '/me/devices',
        '/recordings',
        '/voicemail/greetings',
      ]);
    });

    test('signed out: nothing is asked and each list is empty', () async {
      final api = meApi();
      final c = await _open(api, token: null);
      expect(await c.read(callSettingsProvider.future), isNull);
      expect(await c.read(devicesProvider.future), isEmpty);
      expect(await c.read(recordingsProvider.future), isEmpty);
      expect(await c.read(greetingsProvider.future), isEmpty);
      expect(api.requests, isEmpty);
    });

    test('a refused number names its code, never the message', () {
      const r = CallSettingsRefused('number_barred', 'That number is barred');
      expect('$r', 'CallSettingsRefused(number_barred)');
    });

    test('summary: forwarding wins; a mobile without seconds has none', () {
      expect(
        callSettingsSummary(
          CallSettings.fromJson({
            ...fx.callSettings,
            'forwardAlwaysTo': '+61355501234',
          }),
        ),
        'All calls go to 03 5550 1234',
      );
      expect(
        callSettingsSummary(
          CallSettings.fromJson({...fx.callSettings, 'forwardAlwaysTo': ''}),
        ),
        'Desk phone and app 15 s, then voicemail',
      );
      expect(
        callSettingsSummary(
          CallSettings.fromJson({
            ...fx.callSettings,
            'followMeTo': '+61491570006',
          }),
        ),
        'Desk phone and app 15 s, then 0491 570 006, then voicemail',
      );
    });
  });

  group('Me', () {
    test('MeUnavailable says only its name', () {
      expect('${const MeUnavailable()}', 'MeUnavailable');
    });

    test('a timed Do not disturb asks for Me again once it has ended', () {
      fakeAsync((async) {
        final now = DateTime.utc(2026, 12, 23, 10);
        var asks = 0;
        final api = FakeApi({
          'GET /me': (_) {
            asks++;
            return {
              ...fx.me(status: 'dnd'),
              'status': {
                'status': 'dnd',
                'dndUntil': now
                    .add(const Duration(minutes: 1))
                    .toIso8601String(),
              },
            };
          },
        });
        late ProviderContainer c;
        _open(api, clock: () => now).then((x) => c = x);
        async.elapse(Duration.zero);
        c.listen(meProvider, (_, _) {});
        async.elapse(Duration.zero);
        expect(asks, 1);
        async.elapse(const Duration(minutes: 1));
        expect(asks, 1, reason: 'the platform gets a moment to end it');
        async.elapse(dndEndSettle);
        async.elapse(Duration.zero);
        expect(asks, 2);
      });
    });
  });

  group('the event stream', () {
    test('an event keeps its id; it prints only its type', () async {
      final events = await Stream.fromIterable([
        'id: 41',
        'event: badges',
        'data: {"recents": 1}',
        '',
      ]).transform(const SseParser()).toList();
      expect(events.single.id, '41');
      expect(events.single.type, 'badges');
      expect('${events.single}', 'ServerEvent(badges)');
    });

    test(
      'the provider builds its stream on the session Dio, closed until resumed',
      () async {
        final api = FakeApi();
        final c = await _open(api);
        expect(c.read(liveEventsProvider), isA<LiveEvents>());
        await _settle();
        expect(api.requests, isEmpty);
      },
    );
  });

  group('lists read entry by entry, told what was left out', () {
    test('one unreadable entry is left out and noted', () {
      final list = _NotedList([
        {'n': 1},
        {'n': 'x'},
        {'n': 3},
      ]);
      expect(readEach(list, (j) => j['n']! as int), [1, 3]);
      expect(list.leftOuts, 1);
      expect(list.kept, isTrue);
    });

    test('none readable: noted as not kept, and the read fails', () {
      final list = _NotedList([
        {'n': 'x'},
      ]);
      expect(
        () => readEach(list, (j) => j['n']! as int),
        throwsA(isA<TypeError>()),
      );
      expect(list.leftOuts, 1);
      expect(list.kept, isFalse);
    });

    test('none readable in a list that may go: left out, and kept as gone', () {
      final list = _NotedList([
        {'n': 'x'},
      ]);
      expect(readEachIfSent(list, (j) => j['n']! as int), isNull);
      expect(list.kept, isTrue);
    });
  });

  group('small guards', () {
    test('shared preferences must be given by main()', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(() => c.read(sharedPreferencesProvider), throwsA(isA<Object>()));
    });

    test('the account cache starts holding nothing', () {
      expect(AccountCache().length, 0);
    });
  });

  group('the crash transport', () {
    late _Inner inner;
    late ScrubbingTransport transport;
    setUp(() {
      inner = _Inner();
      transport = ScrubbingTransport(inner, DiagnosticsScrubber());
    });

    SentryEnvelope envelope(List<SentryEnvelopeItem> items) => SentryEnvelope(
      SentryEnvelope.fromEvent(
        SentryEvent(),
        SdkVersion(name: 'test', version: '1'),
      ).header,
      items,
      containsUnhandledException: true,
    );

    test(
      'an event it cannot read and log items are dropped; the rest goes',
      () async {
        final good = SentryEnvelopeItem.fromEvent(
          SentryEvent(message: SentryMessage('hello')),
        );
        final unreadable = SentryEnvelopeItem(
          good.header,
          () => utf8.encode('not json'),
        );
        final logs = SentryEnvelopeItem.fromLogs(const []);
        expect(
          await transport.send(envelope([unreadable, good, logs])),
          isNotNull,
        );
        final sent = inner.sent.single;
        expect(sent.items, hasLength(1));
        expect(sent.items.single.header.type, 'event');
        expect(sent.containsUnhandledException, isTrue);
        final json = jsonDecode(
          utf8.decode(await sent.items.single.dataFactory()),
        );
        expect((json as Map)['message'], isNotNull);
      },
    );

    test('nothing left to send: nothing is sent', () async {
      final good = SentryEnvelopeItem.fromEvent(SentryEvent());
      final unreadable = SentryEnvelopeItem(
        good.header,
        () => throw StateError('gone'),
      );
      expect(await transport.send(envelope([unreadable])), isNull);
      expect(inner.sent, isEmpty);
    });
  });
}

class _NotedList extends ListBase<Object?> implements NotesLeftOut {
  _NotedList(this._items);
  final List<Object?> _items;
  int leftOuts = 0;
  bool? kept;

  @override
  int get length => _items.length;
  @override
  set length(int n) => _items.length = n;
  @override
  Object? operator [](int i) => _items[i];
  @override
  void operator []=(int i, Object? v) => _items[i] = v;

  @override
  void leftOut(Object error) => leftOuts++;
  @override
  void done({required bool kept}) => this.kept = kept;
}

class _Inner implements Transport {
  final sent = <SentryEnvelope>[];
  @override
  Future<SentryId?> send(SentryEnvelope envelope) async {
    sent.add(envelope);
    return SentryId.newId();
  }
}
