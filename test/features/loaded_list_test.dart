// Older calls, page by page (LoadedList): each once and none left out, whatever
// comes and goes meanwhile, one request at a time and never without end.
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/account_cache.dart';
import 'package:voiceplatform_app/features/loaded_list.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/net/api.dart';

import '../../tool/mock_server/paging.dart';
import '../support/fake_api.dart';

class _Token extends AccessTokenNotifier {
  @override
  String? build() => 't';
}

Row call(int n) => {
  'id': 'c$n',
  'at': DateTime.utc(2026).add(Duration(minutes: n)).toIso8601String(),
  'direction': 'incoming',
  'outcome': 'missed',
  'number': '+61491570006',
};

void main() {
  late List<Row> calls;
  late List<String?> asked;
  late ProviderContainer c;
  late FakeApi api;
  late ProviderSubscription<Object?> shown;

  /// In place of the next answers to a request for an older page.
  late List<Object? Function()> instead;
  final p = loadedCallsProvider(RecentsFilter.all);
  final newest = historyProvider(RecentsFilter.all);

  setUp(() {
    calls = [for (var n = 180; n > 0; n--) call(n)];
    asked = [];
    instead = [];
    c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        accessTokenProvider.overrideWith(_Token.new),
        dioProvider.overrideWithValue(
          Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
            ..httpClientAdapter = api = FakeApi({
              'GET /history': (r) {
                final before = r.uri.queryParameters['before'];
                asked.add(before);
                if (before != null && instead.isNotEmpty) {
                  return instead.removeAt(0)();
                }
                final page = pageOf(calls, before: before);
                if (page == null) return (400, {'error': 'validation'});
                return {
                  'items': page.items,
                  'nextBefore': ?page.next,
                  'counts': {'missed': 0, 'voicemail': 0},
                };
              },
            }),
        ),
      ],
    );
    addTearDown(c.dispose);
    shown = c.listen(p, (_, _) {});
  });

  Loaded<HistoryEntry> now() => c.read(p);
  List<String> ids() => [for (final h in now().items) h.id];
  List<String> there([int? n]) => [
    for (final h in calls.take(n ?? calls.length)) '${h['id']}',
  ];
  Future<void> load() => c.read(p.notifier).load();
  Future<void> refresh() async {
    c.invalidate(newest);
    await c.read(newest.future);
  }

  test('page after page to the end, and then no more requests', () async {
    await c.read(newest.future);
    expect(ids(), there(50));
    await load();
    expect(ids(), there(100));
    await load();
    await load();
    expect(ids(), there());
    expect(now().more, isFalse);
    await load();
    expect(asked, hasLength(4));
  });

  test('one request at a time', () async {
    await c.read(newest.future);
    await Future.wait([load(), load(), load()]);
    expect(asked, hasLength(2));
    expect(ids(), there(100));
  });

  test('new and deleted calls while older ones load: none twice, none '
      'missing', () async {
    await c.read(newest.future);
    final wait = Completer<void>();
    instead.add(() async {
      final page = pageOf(calls, before: asked.last)!;
      await wait.future;
      return {
        'items': page.items,
        'nextBefore': page.next,
        'counts': {'missed': 0, 'voicemail': 0},
      };
    });
    final older = load();
    await Future<void>.delayed(Duration.zero);
    calls
      ..insertAll(0, [call(183), call(182), call(181)])
      ..removeWhere((h) => h['id'] == 'c170');
    await refresh();
    wait.complete();
    await older;
    expect(ids(), there(102));
    await load();
    await load();
    expect(ids(), there());
  });

  test('a refresh asks for the newest page only and keeps the rest', () async {
    await c.read(newest.future);
    await load();
    calls.insert(0, call(181));
    asked.clear();
    await refresh();
    expect(asked, [null]);
    expect(ids(), there(101));
  });

  test('more news than a page: from the top again, with no gap', () async {
    await c.read(newest.future);
    await load();
    calls.insertAll(0, [for (var n = 240; n > 180; n--) call(n)]);
    await refresh();
    expect(ids(), there(50));
    await load();
    expect(ids(), there(100));
  });

  test(
    'a pull down starts over, and keeps what there is if it fails',
    () async {
      await c.read(newest.future);
      await load();
      await c.read(p.notifier).startOver();
      expect(ids(), there(50));
      await load();
      expect(ids(), there(100));
    },
  );

  test("a page that doesn't come: said, not asked for by itself, and tried "
      'again', () async {
    await c.read(newest.future);
    instead.add(() => (500, {'error': 'internal'}));
    await load();
    expect(now().failed, isTrue);
    expect(ids(), there(50));
    await load();
    expect(now().failed, isFalse);
    expect(ids(), there(100));
  });

  test('a cursor the platform no longer knows brings the first page: on from '
      'there, each once', () async {
    await c.read(newest.future);
    await load();
    instead.add(() {
      final first = pageOf(calls)!;
      return {
        'items': first.items,
        'nextBefore': first.next,
        'counts': {'missed': 0, 'voicemail': 0},
      };
    });
    await load();
    expect(ids(), there(150));
  });

  test('and with no cursor ever known, it ends', () async {
    await c.read(newest.future);
    instead.addAll(
      List.filled(
        30,
        () => {
          'items': calls.take(50).toList(),
          'nextBefore': 'again',
          'counts': {'missed': 0, 'voicemail': 0},
        },
      ),
    );
    asked.clear();
    await load();
    expect(asked, hasLength(3));
    expect(ids(), there(50));
    expect(now().more, isFalse);
  });

  test('pages with nothing new are gone through, ten at most', () async {
    await c.read(newest.future);
    var n = 0;
    Object? nothing() => {
      'items': <Object?>[],
      'nextBefore': 'x${n++}',
      'counts': {'missed': 0, 'voicemail': 0},
    };
    instead.addAll([nothing, nothing]);
    asked.clear();
    instead.add(
      () => {
        'items': [call(130)],
        'nextBefore': 'y',
        'counts': {'missed': 0, 'voicemail': 0},
      },
    );
    await load();
    expect(asked, hasLength(3));
    expect(ids(), there(51));
    instead.addAll(List.filled(30, nothing));
    asked.clear();
    await load();
    expect(asked, hasLength(10));
    expect(now().failed, isTrue);
  });

  test('500 at most', () async {
    calls = [for (var n = 900; n > 0; n--) call(n)];
    await c.read(newest.future);
    for (var i = 0; i < 20; i++) {
      await load();
    }
    expect(ids(), there(LoadedList.most));
    expect(asked, hasLength(10));
    expect(now().full, isTrue);
    calls.insert(0, call(901));
    await refresh();
    expect(ids(), there(LoadedList.most));
  });

  test('a deleted one on a page that was on its way stays away', () async {
    await c.read(newest.future);
    final wait = Completer<void>();
    final page = pageOf(calls, before: c.read(p).next)!;
    instead.add(() async {
      await wait.future;
      return {
        'items': page.items,
        'nextBefore': page.next,
        'counts': {'missed': 0, 'voicemail': 0},
      };
    });
    final older = load();
    c.read(p.notifier).remove('c120');
    calls.removeWhere((h) => h['id'] == 'c120');
    wait.complete();
    await older;
    expect(ids(), there(99));
  });

  test('a sign-out drops it all', () async {
    final sub = c.listen(p, (_, _) {});
    await c.read(newest.future);
    await load();
    c.read(accessTokenProvider.notifier).set(null);
    c.read(accountCacheProvider).dropAll();
    await c.read(newest.future);
    expect(ids(), isEmpty);
    expect(now().more, isFalse);
    sub.close();
  });

  test(
    'opened again after a refresh that failed, it is tried once more',
    () async {
      await c.read(newest.future);
      final all = {...api.routes};
      calls.insert(0, call(181));
      api.routes['GET /history'] = (_) => (503, {'error': 'unavailable'});
      c.invalidate(newest);
      await expectLater(c.read(newest.future), throwsA(anything));
      expect(ids(), hasLength(50));
      shown.close();
      await pumpEventQueue();
      api.routes.addAll(all);
      c.listen(p, (_, _) {});
      await pumpEventQueue();
      await c.read(newest.future);
      expect(ids(), there(51));
    },
  );

  test('with no more to ask for, asking changes nothing', () async {
    calls = calls.take(3).toList();
    await c.read(newest.future);
    await pumpEventQueue();
    var changes = 0;
    c.listen(p, (_, _) => changes++);
    await c.read(p.notifier).load();
    expect(changes, 0);
    expect(asked, [null]);
  });

  group('voicemail, whose pages are counted from the top', () {
    final box = loadedVoicemailProvider(null);
    final first = voicemailMessagesProvider(null);
    late List<Row> messages;
    late List<String?> asked;
    late ProviderContainer c;
    Row message(int n) => {
      'id': 'v$n',
      'boxId': 'b',
      'boxName': 'Mine',
      'at': DateTime.utc(2026).add(Duration(minutes: n)).toIso8601String(),
      'number': '+61491570006',
      'durationSeconds': 9,
      'heard': false,
    };
    List<String> ids() => [for (final v in c.read(box).items) v.id];
    List<String> there([int? n]) => [
      for (final v in messages.take(n ?? messages.length)) '${v['id']}',
    ];
    Future<void> load() => c.read(box.notifier).load();
    Future<void> refresh() async {
      c.invalidate(first);
      await c.read(first.future);
    }

    setUp(() async {
      messages = [for (var n = 180; n > 0; n--) message(n)];
      asked = [];
      c = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          accessTokenProvider.overrideWith(_Token.new),
          dioProvider.overrideWithValue(
            Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
              ..httpClientAdapter = FakeApi({
                'GET /voicemail/messages': (r) {
                  asked.add(r.uri.queryParameters['before']);
                  final page = pageOf(
                    messages,
                    before: asked.last,
                    by: By.position,
                  )!;
                  return {'items': page.items, 'nextBefore': ?page.next};
                },
              }),
          ),
        ],
      );
      addTearDown(c.dispose);
      c.listen(box, (_, _) {});
      await c.read(first.future);
    });

    test('new ones between two pages: none twice', () async {
      messages.insertAll(0, [for (var n = 185; n > 180; n--) message(n)]);
      await load();
      expect(ids(), there().skip(5).take(95));
      await refresh();
      expect(ids(), there(100));
    });

    test('one deleted between two pages is not the end of another', () async {
      await load();
      messages.removeWhere((v) => const ['v170', 'v160'].contains(v['id']));
      // The two that moved up a page are left out.
      await load();
      expect(ids(), isNot(contains('v80')));
      await refresh();
      expect(asked.last, isNull);
      // They come as the person goes on, in their place, and the rest after.
      while (c.read(box).more) {
        await load();
      }
      expect(ids(), there());
    });

    test('one deleted further down goes as its page comes again', () async {
      await load();
      messages.removeWhere((v) => v['id'] == 'v100');
      await refresh();
      expect(ids(), contains('v100'));
      while (c.read(box).more) {
        await load();
      }
      expect(ids(), there());
    });

    for (final newest in [true, false]) {
      test('one that only moved up a page, as another above it was deleted, '
          'stays, ${newest ? 'also when the newest page' : 'or a later one'} '
          'has had it since', () async {
        Future<void> leftOut(String deleted) async {
          await refresh();
          messages.removeWhere((v) => v['id'] == deleted);
          await load();
          expect(ids(), contains('v130'), reason: 'after $deleted');
        }

        await load();
        await leftOut('v170');
        if (newest) await refresh();
        messages.insert(0, message(181));
        if (!newest) {
          await refresh();
          await load();
        }
        await leftOut('v160');
        await refresh();
        while (c.read(box).more) {
          await load();
        }
        expect(ids(), there());
      });
    }

    test(
      'one deleted further down goes too when it was the last of its page, or '
      'of all',
      () async {
        Future<void> toTheEnd() async {
          await refresh();
          while (c.read(box).more) {
            await load();
          }
        }

        await toTheEnd();
        messages.removeWhere((v) => const ['v80', 'v1'].contains(v['id']));
        await toTheEnd();
        expect(ids(), isNot(contains('v1')));
        // Between two pages it may only have moved up: the next time tells.
        await toTheEnd();
        expect(ids(), there());
      },
    );
  });
}
