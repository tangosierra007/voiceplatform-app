import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/api_log.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:vp_linphone/vp_linphone.dart' show LogScrubber;

/// Answers every request with [answer].
class _Answers implements HttpClientAdapter {
  _Answers(this.answer);

  ResponseBody Function(RequestOptions) answer;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => answer(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(int status, Object? body) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

Map<String, Object?> _entry({Object? at = '2026-12-23T01:02:03Z'}) => {
  'id': 'call-7f3a',
  'at': at,
  'direction': 'in',
  'outcome': 'answered',
  'number': '+61491570156',
  'name': 'Pat Citizen',
};

Map<String, Object?> _page(List<Object?> items) => {
  'items': items,
  'counts': {'missed': 1, 'voicemail': 0},
};

void main() {
  final lines = <String>[];
  final signIns = <String>[];
  void add(String line, {required bool signingIn}) {
    lines.add(line);
    if (signingIn) signIns.add(line);
  }

  setUp(() {
    lines.clear();
    signIns.clear();
  });

  (AppApi, Dio) apiWith(
    ResponseBody Function(RequestOptions) answer, {
    void Function(String line, {required bool signingIn})? write,
  }) {
    final log = ApiLog(write ?? add);
    final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/app/v1'))
      ..httpClientAdapter = _Answers(answer)
      ..interceptors.add(log.interceptor);
    return (AppApi(dio, errorLogger: log), dio);
  }

  /// The one line written, with its time taken out.
  String line() {
    expect(lines, hasLength(1));
    expect(lines.single, matches(RegExp(r', \d+ ms$')));
    return lines.single.replaceFirst(RegExp(r', \d+ ms$'), '');
  }

  group('a request that fails', () {
    test('says its status and the platform\'s code, not its message', () async {
      final (api, _) = apiWith(
        (_) => _json(403, {
          'error': 'not_allowed',
          'message': 'Pat Citizen on 0491 570 156 may not',
        }),
      );
      await expectLater(
        api.history.getHistory(number: '+61491570156'),
        throwsA(isA<DioException>()),
      );
      expect(line(), 'api: GET /history failed, status 403 not_allowed');
    });

    test('an id, a token or a kind in the path is not written', () async {
      final (api, dio) = apiWith((_) => _json(404, {'error': 'not_found'}));
      for (final ask in [
        () => api.voicemail.postVoicemailMessagesIdRead(
          id: 'history',
          body: const VoicemailMessagesIdReadRequestBody(heard: true),
        ),
        () => dio.get<Object?>('/media/abcDEF?x=0491570156'),
        () => dio.get<Object?>('/messages/threads/+61491570156/messages'),
        () => dio.get<Object?>('/unheard/of'),
        () => dio.get<Object?>('https://files.example.test/pat/history'),
      ]) {
        await expectLater(ask(), throwsA(isA<DioException>()));
      }
      expect(
        [for (final l in lines) l.split(' failed').first],
        [
          'api: POST /voicemail/messages/{id}/read',
          'api: GET /media/{id}',
          'api: GET /messages/threads/{id}/messages',
          'api: GET another address',
          'api: GET another address',
        ],
      );
    });

    test('a code that does not look like one is left out', () async {
      for (final code in [
        'Pat Citizen',
        '0491570156',
        'a' * 41,
        'pat@example.test',
        7,
        null,
        {'a': 1},
      ]) {
        lines.clear();
        final (api, _) = apiWith((_) => _json(500, {'error': code}));
        await expectLater(api.me.getMe(), throwsA(isA<DioException>()));
        expect(line(), 'api: GET /me failed, status 500');
      }
    });

    test(
      'no answer says what kind of failure it was, never its text',
      () async {
        const where = 'pat.example.test';
        for (final (error, kind) in <(Object Function(RequestOptions), String)>[
          (
            (o) => DioException.connectionTimeout(
              timeout: const Duration(seconds: 10),
              requestOptions: o,
            ),
            'no connection in time',
          ),
          (
            (o) => DioException.receiveTimeout(
              timeout: const Duration(seconds: 20),
              requestOptions: o,
            ),
            'no answer in time',
          ),
          (
            (o) => DioException.sendTimeout(
              timeout: const Duration(seconds: 20),
              requestOptions: o,
            ),
            'not sent in time',
          ),
          (
            (o) =>
                DioException.connectionError(requestOptions: o, reason: where),
            'no connection',
          ),
          ((_) => const SocketException(where), 'no connection'),
          ((_) => const HandshakeException(where), 'no secure connection'),
          ((_) => const HttpException(where), 'connection broke'),
          ((_) => StateError(where), 'unknown failure'),
        ]) {
          lines.clear();
          final (api, _) = apiWith((o) => throw error(o));
          await expectLater(api.me.getMe(), throwsA(isA<DioException>()));
          expect(line(), 'api: GET /me failed, $kind');
        }
      },
    );

    test('one the app gave up itself is not a failure', () async {
      final cancel = CancelToken()..cancel();
      final (_, dio) = apiWith((_) => _json(200, {}));
      await expectLater(
        dio.get<Object?>('/events', cancelToken: cancel),
        throwsA(isA<DioException>()),
      );
      expect(lines, isEmpty);
    });
  });

  group('an answer that cannot be read', () {
    test('says the field and the types, never the value', () async {
      final (api, _) = apiWith(
        (_) => _json(200, _page([7, _entry()..['number'] = 491570156])),
      );
      await expectLater(api.history.getHistory(), throwsA(isA<TypeError>()));
      expect(
        line(),
        'api: GET /history not readable, field items[].number, '
        'got a number, wanted String',
      );
    });

    test('a field that is missing', () async {
      final (api, _) = apiWith(
        (_) => _json(200, {'items': <Object?>[], 'counts': null}),
      );
      await expectLater(api.history.getHistory(), throwsA(isA<TypeError>()));
      expect(
        line(),
        'api: GET /history not readable, field counts, got nothing, '
        'wanted Map<String, dynamic>',
      );
    });

    test('text of the wrong form is not quoted', () async {
      final (api, _) = apiWith(
        (_) => _json(200, _page([_entry(at: 'Pat Citizen')])),
      );
      await expectLater(
        api.history.getHistory(),
        throwsA(isA<FormatException>()),
      );
      expect(
        line(),
        'api: GET /history not readable, field items[].at, got text, '
        'wrong form',
      );
    });

    test('an answer that is not JSON', () async {
      final (api, _) = apiWith(
        (_) => ResponseBody.fromString(
          '<html>Pat Citizen</html>',
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html'],
          },
        ),
      );
      await expectLater(api.history.getHistory(), throwsA(anything));
      expect(line(), 'api: GET /history not readable, not JSON');

      lines.clear();
      final (broken, _) = apiWith(
        (_) => ResponseBody.fromString(
          '{"items": Pat',
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        ),
      );
      await expectLater(broken.history.getHistory(), throwsA(anything));
      expect(line(), 'api: GET /history not readable, not JSON');
    });

    test('an empty answer', () async {
      final (api, _) = apiWith((_) => _json(200, null));
      await expectLater(api.history.getHistory(), throwsA(anything));
      expect(line(), 'api: GET /history not readable, no answer in it');
    });

    test('a list where a map is expected, and the reverse', () async {
      final (list, _) = apiWith((_) => _json(200, ['Pat Citizen']));
      await expectLater(list.history.getHistory(), throwsA(anything));
      expect(
        line(),
        'api: GET /history not readable, got a list, wanted a map',
      );

      lines.clear();
      final (map, _) = apiWith((_) => _json(200, {'name': 'Pat Citizen'}));
      await expectLater(map.voicemail.getVoicemailBoxes(), throwsA(anything));
      expect(
        line(),
        'api: GET /voicemail/boxes not readable, got a map, wanted a list',
      );
    });

    test('names under a map of our own data are not fields', () {
      final log = ApiLog(add);
      final options = RequestOptions(method: 'GET', path: '/presence');
      final answer =
          log.follow({
                'people': {
                  'Pat': {'state': 7},
                },
              }, options)!
              as Map<String, dynamic>;
      Object? error;
      try {
        (answer['people'] as Map<String, dynamic>).map(
          (k, v) => MapEntry(k, (v as Map<String, dynamic>)['state'] as String),
        );
      } catch (e) {
        error = e;
      }
      log.logError(
        error!,
        StackTrace.empty,
        options,
        response: Response(requestOptions: options, data: answer),
      );
      expect(lines.single, contains('field people.{}.state, got a number'));
      expect(lines.single, isNot(contains('Pat')));
    });
  });

  test('a failed sign-in is marked as one, with nothing typed in it', () async {
    final (api, _) = apiWith(
      (_) => _json(400, {
        'error': 'code_invalid',
        'message': 'pat@example.test: 418209 is wrong',
      }),
    );
    await expectLater(
      api.signin.postAuthEmailRequestsRequestIdComplete(
        requestId: 'req-7f3a',
        body: const CompleteInput(
          requestSecret: 'secret-7f3a',
          devicePublicKey: 'key-7f3a',
          device: DeviceInfo(
            platform: Platform.ios,
            model: 'iPhone 15',
            appVersion: '1.0.0',
          ),
          code: '418209',
        ),
      ),
      throwsA(isA<DioException>()),
    );
    expect(
      line(),
      'api: POST /auth/email-requests/{id}/complete failed, '
      'status 400 code_invalid',
    );
    expect(signIns, lines);
  });

  test('a request of someone signed in, or signing out, is not one', () async {
    final (_, dio) = apiWith((_) => _json(500, {'error': 'internal'}));
    for (final path in apiPaths) {
      await expectLater(dio.post<Object?>(path), throwsA(anything));
    }
    expect(
      [for (final l in signIns) l.split(' ')[2]],
      unorderedEquals([
        '/auth/email-requests',
        '/auth/email-requests/{id}/complete',
        '/auth/email-requests/{id}/resend',
        '/auth/licence-requests',
        '/auth/qr/complete',
      ]),
    );
  });

  group('entries left out of a list', () {
    test('one line for each fault, however many have it', () async {
      final (api, _) = apiWith(
        (_) => _json(
          200,
          _page([
            _entry()..['number'] = 491570156,
            _entry(),
            _entry()..['number'] = 491570157,
            _entry(at: 'Pat Citizen'),
          ]),
        ),
      );
      expect((await api.history.getHistory()).items, hasLength(1));
      expect(
        [for (final l in lines) l.replaceFirst(RegExp(r', \d+ ms$'), '')],
        [
          'api: GET /history left out 2, field items[].number, got a number, '
              'wanted String',
          'api: GET /history left out 1, field items[].at, got text, wrong form',
        ],
      );
    });

    test('of a list inside a list: still one line', () async {
      Map<String, Object?> contact(Object? number) => {
        'id': 'pat',
        'name': 'Pat Citizen',
        'numbers': [
          {'label': 'work', 'number': '+61491570156'},
          {'label': 'home', 'number': number},
        ],
      };
      final (api, _) = apiWith(
        (_) => _json(200, [for (var i = 0; i < 50; i++) contact(491570156)]),
      );
      final contacts = await api.directory.getDirectorySharedContacts();
      expect(contacts, hasLength(50));
      expect(contacts.every((c) => c.numbers.length == 1), isTrue);
      expect(
        line(),
        'api: GET /directory/shared-contacts left out 50, '
        'field [].numbers[].number, got a number, wanted String',
      );
    });

    test('of presence: from an event, and from a poll', () async {
      final events = StreamController<ServerEvent>();
      final live = LiveEvents(
        connect: () => events.stream,
        poll: (_) async => (items: null, etag: null),
      );
      final container = ProviderContainer(
        overrides: [
          liveEventsProvider.overrideWithValue(live),
          apiLogProvider.overrideWithValue(ApiLog(add)),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(live.dispose);
      container.listen(presenceProvider, (_, _) {});
      // The directory first: its answer makes the presence anew.
      await container.read(colleaguesProvider.future);
      await pumpEventQueue();
      live.resume();
      Future<void> snapshot(List<Object?> items) async {
        events.add(ServerEvent('presence.snapshot', {'items': items}));
        await pumpEventQueue();
      }

      const good = {'extension': '204', 'presence': 'available'};
      const bad = {'extension': 204, 'presence': 'available'};
      await snapshot([bad, good]);
      expect(container.read(presenceProvider).keys, ['204']);
      expect(
        lines.single,
        'api: GET /events left out 1, field items[].extension, got a number, '
        'wanted String',
      );
      lines.clear();
      await snapshot([bad]);
      expect(container.read(presenceProvider).keys, ['204']);
      expect(
        lines.single,
        'api: GET /events not readable, field items[].extension, '
        'got a number, wanted String',
      );
      lines.clear();

      final log = ApiLog(add);
      final (_, dio) = apiWith((_) => _json(200, [bad]));
      await expectLater(
        pollPresence(dio, null, log: log),
        throwsA(isA<TypeError>()),
      );
      expect(
        line(),
        contains('GET /presence not readable, field [].extension'),
      );
    });
  });

  test('an answer that is read is read as it was, and says nothing', () async {
    final (api, _) = apiWith((_) => _json(200, _page([_entry(), _entry()])));
    final page = await api.history.getHistory();
    expect(page.items, hasLength(2));
    expect(page.items.first.name, 'Pat Citizen');
    expect(page.items.first.at, DateTime.utc(2026, 12, 23, 1, 2, 3));
    expect(page.counts.missed, 1);
    expect(lines, isEmpty);
  });

  test('a followed answer is the same map and list to everyone else', () {
    final plain = _page([_entry()]);
    final followed = ApiLog(add)
        .follow(plain, RequestOptions(path: '/history'));
    expect(followed, isA<Map<String, dynamic>>());
    expect(jsonDecode(jsonEncode(followed)), jsonDecode(jsonEncode(plain)));
    expect((followed! as Map).containsKey('nextBefore'), isFalse);
    expect((followed as Map)['items'], isA<List<dynamic>>());
  });

  test('a log that fails changes nothing for the request', () async {
    final (api, _) = apiWith(
      (_) => _json(503, {'error': 'maintenance'}),
      write: (_, {required signingIn}) => throw StateError('full'),
    );
    await expectLater(
      api.me.getMe(),
      throwsA(
        isA<DioException>().having((e) => e.response?.statusCode, 's', 503),
      ),
    );
  });

  test('the scrubber of the call log leaves the lines whole', () {
    for (final path in apiPaths) {
      for (final line in [
        'api: POST $path failed, status 503 token_expired, 20123 ms',
        'api: GET $path left out 12, field items[].number, got a number, '
            'wanted String, 412 ms',
        'api: GET $path not readable, field items[].accessToken, got nothing, '
            'wanted Map<String, dynamic>, 412 ms',
      ]) {
        expect(LogScrubber().scrub(line), line);
      }
    }
  });

  test('every path the client uses is one the log knows', () {
    final paths = <String>{};
    for (final f in Directory('lib/api/clients').listSync().whereType<File>()) {
      if (!f.path.endsWith('_client.dart')) continue;
      paths.addAll([
        for (final m in RegExp(
          r"@(?:GET|POST|PUT|PATCH|DELETE)\('([^']+)'\)",
        ).allMatches(f.readAsStringSync()))
          m[1]!.replaceAll(RegExp(r'\{[^}]*\}'), '{id}'),
      ]);
    }
    expect(paths.length, greaterThan(30));
    expect(apiPaths, unorderedEquals(paths));
  });

  test('the log knows which answers of the client are lists', () {
    final lists = <String>{};
    for (final f in Directory('lib/api/clients').listSync().whereType<File>()) {
      if (!f.path.endsWith('_client.dart')) continue;
      lists.addAll([
        for (final m in RegExp(
          r"@([A-Z]+)\('([^']+)'\)\s+Future<List<",
        ).allMatches(f.readAsStringSync()))
          '${m[1]} ${m[2]!.replaceAll(RegExp(r'\{[^}]*\}'), '{id}')}',
      ]);
    }
    expect(lists.length, greaterThan(5));
    expect(apiListAnswers, unorderedEquals(lists));
  });

  group('in the app', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('voiceplatform/push');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final told = <MethodCall>[];

    setUp(() {
      told.clear();
      messenger.setMockMethodCallHandler(channel, (c) async {
        told.add(c);
        return null;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    ProviderContainer app(
      String platform,
      ResponseBody Function(RequestOptions) answer,
    ) {
      final c = ProviderContainer(
        overrides: [
          apiConfigProvider.overrideWithValue(
            ApiConfig(
              baseUrl: 'https://api.example.test/app/v1',
              platform: platform,
              appVersion: '1.0.0',
            ),
          ),
          dioProvider.overrideWith(
            (ref) => buildSessionDio(ref)..httpClientAdapter = _Answers(answer),
          ),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('an iPhone writes to the engine\'s log, over its channel', () async {
      final c = app('ios', (_) => _json(503, {'error': 'maintenance'}));
      await expectLater(
        c.read(appApiProvider).history.getHistory(),
        throwsA(isA<DioException>()),
      );
      await pumpEventQueue();
      expect(told.single.method, 'logLine');
      expect((told.single.arguments as Map)['signingIn'], isFalse);
      expect(
        (told.single.arguments as Map)['line'],
        startsWith('api: GET /history failed, status 503 maintenance, '),
      );
    });

    test('and an answer it cannot read', () async {
      final c = app('ios', (_) => _json(200, _page([7])));
      await expectLater(
        c.read(appApiProvider).history.getHistory(),
        throwsA(isA<TypeError>()),
      );
      await pumpEventQueue();
      expect(
        (told.single.arguments as Map)['line'],
        startsWith(
          'api: GET /history not readable, field items[], got a number, ',
        ),
      );
    });

    test('a greeting the app sends itself is followed too', () async {
      final f = File('${Directory.systemTemp.createTempSync().path}/g.m4a')
        ..writeAsBytesSync([1]);
      addTearDown(() => f.parent.deleteSync(recursive: true));
      final c = app('ios', (_) => _json(200, {'kind': 5}));
      await expectLater(
        c.read(greetingUploadProvider)(GreetingKind.values.first, f),
        throwsA(isA<TypeError>()),
      );
      await pumpEventQueue();
      expect(
        (told.single.arguments as Map)['line'],
        startsWith('api: PUT /voicemail/greetings/{id} not readable, field '),
      );
    });

    test('Android writes nothing', () async {
      final c = app('android', (_) => _json(200, _page([7])));
      await expectLater(
        c.read(appApiProvider).history.getHistory(),
        throwsA(isA<TypeError>()),
      );
      await pumpEventQueue();
      expect(told, isEmpty);
    });

    test('no native side: the request fails as it did', () async {
      messenger.setMockMethodCallHandler(channel, null);
      final c = app('ios', (_) => _json(500, {'error': 'internal'}));
      await expectLater(
        c.read(appApiProvider).me.getMe(),
        throwsA(isA<DioException>()),
      );
      await pumpEventQueue();
    });
  });
}
