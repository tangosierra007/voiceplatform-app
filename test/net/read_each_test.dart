// FU473: one entry the app can't read is left out of its list, and the rest of
// the page stays. Every list of the generated client, against the mock server's
// answers with bad entries put in.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, HttpOverrides;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';

import '../../tool/mock_server/server.dart';

/// Neither is an entry of any list: one isn't a map, one has no fields.
const _bad = <Object?>[7, <String, Object?>{}];

bool _isEntries(Object? v) => v is List && v.isNotEmpty && v.first is Map;

/// [answer] with [change] made to each list of entries that belongs to the
/// page itself.
Object? _lists(Object? answer, List<Object?> Function(List<Object?>) change) {
  if (_isEntries(answer)) return change((answer! as List).cast<Object?>());
  if (answer is! Map) return answer;
  return <String, dynamic>{
    for (final e in answer.entries)
      '${e.key}': _isEntries(e.value)
          ? change((e.value as List).cast<Object?>())
          : e.value,
  };
}

void main() {
  late MockServer server;
  late AppApi api;
  late Dio dio;
  Object? Function(Object? answer) meddle = (a) => a;

  setUpAll(() async {
    // A real local socket, as in mock_server_test.dart.
    HttpOverrides.global = null;
    server = await MockServer.start(port: 0);
  });

  tearDownAll(() => server.close());

  setUp(() {
    meddle = (a) => a;
    dio = buildDio(
      ApiConfig(
        baseUrl: server.baseUri.toString(),
        platform: 'android',
        appVersion: '1.0.0',
      ),
      accessToken: () => 'mock-access-token',
    );
    dio.interceptors.add(
      InterceptorsWrapper(
        onResponse: (r, h) {
          r.data = meddle(r.data);
          h.next(r);
        },
      ),
    );
    api = AppApi(dio);
  });

  final lists = <String, Future<Object?> Function()>{
    'caller IDs': () => api.calls.getMeCallerIds(),
    'devices': () => api.device.getMeDevices(),
    'colleagues and desks': () => api.directory.getDirectoryColleagues(),
    'teams': () => api.directory.getDirectoryTeams(),
    'shared contacts': () => api.directory.getDirectorySharedContacts(),
    'presence': () => api.directory.getPresence(),
    'history': () => api.history.getHistory(),
    'office hours': () => api.me.getMeOfficeHours(),
    'SMS lines': () => api.messages.getMessagesLines(),
    'message threads': () => api.messages.getMessagesThreads(),
    'messages': () async {
      final threads = await api.messages.getMessagesThreads();
      return api.messages.getMessagesThreadsIdMessages(
        id: threads.items.first.id,
      );
    },
    'recordings': () => api.recordings.getRecordings(),
    'voicemail boxes': () => api.voicemail.getVoicemailBoxes(),
    'voicemail messages': () => api.voicemail.getVoicemailMessages(),
    'greetings': () => api.voicemail.getVoicemailGreetings(),
  };

  group(
    'bad entries first, in the middle and last leave the rest as it was:',
    () {
      for (final MapEntry(key: name, value: ask) in lists.entries) {
        test(name, () async {
          final clean = jsonEncode(await ask());
          var changed = 0;
          meddle = (a) => _lists(a, (l) {
            changed++;
            return [..._bad, l.first, ..._bad, ...l.skip(1), ..._bad];
          });
          expect(jsonEncode(await ask()), clean);
          expect(changed, greaterThan(0));
        });
      }
    },
  );

  group('with no entry that can be read the answer fails:', () {
    for (final MapEntry(key: name, value: ask) in lists.entries) {
      test(name, () async {
        await ask();
        meddle = (a) => _lists(a, (_) => _bad);
        await expectLater(ask(), throwsA(isA<TypeError>()));
      });
    }
  });

  test('a list that is empty is empty, not a failure', () async {
    meddle = (a) => _lists(a, (_) => []);
    expect((await api.history.getHistory()).items, isEmpty);
    expect(await api.voicemail.getVoicemailBoxes(), isEmpty);
  });

  test('counts and the cursor are the platform\'s, also with the last entry '
      'left out', () async {
    final clean = await api.history.getHistory(limit: 3);
    expect(clean.nextBefore, isNotNull);
    meddle = (a) => _lists(
      a,
      (l) => [
        ...l.take(2),
        {...l[2]! as Map, 'number': 491570156},
      ],
    );
    final page = await api.history.getHistory(limit: 3);
    expect(page.items.map((e) => e.id), clean.items.take(2).map((e) => e.id));
    expect(page.nextBefore, clean.nextBefore);
    expect(page.counts.toJson(), clean.counts.toJson());
    // Nothing is fetched twice or skipped.
    meddle = (a) => a;
    final next = await api.history.getHistory(
      limit: 3,
      before: page.nextBefore,
    );
    final all = await api.history.getHistory();
    expect(next.items.first.id, all.items[3].id);
  });

  test('an answer whose frame cannot be read still fails', () async {
    for (final broken in <Object? Function(Object?)>[
      (a) => {...a! as Map<String, dynamic>, 'items': 'none'},
      (a) => {...a! as Map<String, dynamic>}..remove('items'),
      (a) => {...a! as Map<String, dynamic>, 'counts': null},
      (a) => {...a! as Map<String, dynamic>, 'nextBefore': 7},
    ]) {
      meddle = broken;
      await expectLater(api.history.getHistory(), throwsA(isA<TypeError>()));
    }
  });

  test(
    'desks: the ones that can be read, and with none the colleagues stay',
    () async {
      // The mock server has no desks.
      const desk = {
        'extensionId': 'desk-1',
        'extension': '230',
        'name': 'Front door',
        'initials': 'FD',
        'presence': {'extension': '230', 'presence': 'available'},
      };
      final clean = await api.directory.getDirectoryColleagues();
      for (final (sent, read) in [
        ([..._bad, desk, ..._bad], 1),
        (_bad, null),
        (<Object?>[], 0),
      ]) {
        meddle = (a) => {...a! as Map<String, dynamic>, 'desks': sent};
        final dir = await api.directory.getDirectoryColleagues();
        expect(dir.items, hasLength(clean.items.length));
        expect(dir.desks?.length, read);
      }
    },
  );

  test('a shared contact keeps the numbers that can be read', () async {
    final clean = await api.directory.getDirectorySharedContacts();
    meddle = (a) => [
      for (final c in a! as List)
        {
          ...c as Map<String, dynamic>,
          'numbers': [..._bad, ...c['numbers'] as List],
        },
    ];
    expect(
      jsonEncode(await api.directory.getDirectorySharedContacts()),
      jsonEncode(clean),
    );
  });

  test('presence that is polled: the same', () async {
    final clean = await pollPresence(dio, null);
    expect(clean.items, hasLength(greaterThan(1)));
    meddle = (a) => _lists(a, (l) => [..._bad, ...l, ..._bad]);
    expect(
      jsonEncode((await pollPresence(dio, null)).items),
      jsonEncode(clean.items),
    );
    meddle = (a) => _lists(a, (_) => _bad);
    await expectLater(pollPresence(dio, null), throwsA(isA<TypeError>()));
  });

  test(
    'presence from the event stream: the same, and what was known stays',
    () async {
      final events = StreamController<ServerEvent>();
      final live = LiveEvents(
        connect: () => events.stream,
        poll: (_) async => (items: null, etag: null),
      );
      final container = ProviderContainer(
        overrides: [liveEventsProvider.overrideWithValue(live)],
      );
      addTearDown(container.dispose);
      addTearDown(live.dispose);
      container.listen(presenceProvider, (_, _) {});
      // The directory first: its answer makes the presence anew.
      await container.read(colleaguesProvider.future);
      await pumpEventQueue();
      live.resume();
      const items = [
        ..._bad,
        {'extension': '204', 'presence': 'available'},
        {'extension': 205, 'presence': 'available'},
      ];
      events.add(const ServerEvent('presence.snapshot', {'items': items}));
      await pumpEventQueue();
      expect(container.read(presenceProvider).keys, ['204']);
      events.add(const ServerEvent('presence.snapshot', {'items': _bad}));
      await pumpEventQueue();
      expect(container.read(presenceProvider).keys, ['204']);
    },
  );

  // tool/gen_api.dart writes readEach into the client. A generator that puts
  // its lists another way would take it out again without a word.
  test('no list of the generated client is read in one go', () {
    final whole = RegExp(
      r'\.map\(\s*\((?:dynamic )?\w+\) =>\s*\w+\.fromJson\(\s*\w+ as Map',
    );
    for (final f in Directory(
      'lib/api',
    ).listSync(recursive: true).whereType<File>()) {
      expect(whole.hasMatch(f.readAsStringSync()), isFalse, reason: f.path);
    }
  });
}
