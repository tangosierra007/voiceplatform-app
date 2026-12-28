// The five lists that grow downwards, without their screens: pages that come
// late, in another order or not at all, items that arrive, move and go between
// two pages, refreshes, pull downs and sign-outs at any moment. None twice, all
// in order, none left out, and nobody else's. A failure prints its seed and what
// was done.
import 'dart:async';
import 'dart:io' show Platform, SocketException;
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/account_cache.dart';
import 'package:voiceplatform_app/features/loaded_list.dart';
import 'package:voiceplatform_app/features/me/me_data.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/net/api.dart' hide Platform;
import 'package:voiceplatform_app/net/retry.dart';

import '../../tool/mock_server/paging.dart';
import '../support/fake_api.dart';

/// As in calls_model_test.dart, and a run takes a few milliseconds.
final _runs = int.tryParse(Platform.environment['VP_MODEL_RUNS'] ?? '') ?? 60;
final _from = int.tryParse(Platform.environment['VP_MODEL_FROM'] ?? '') ?? 1;

class _Broken implements Exception {
  _Broken(this.rule);
  final String rule;
}

/// Which list, and how the platform counts its pages.
enum _Kind {
  calls(By.row),
  voicemail(By.position),
  threads(By.row),
  texts(By.time),
  recordings(By.position);

  const _Kind(this.by);
  final By by;
}

class _Request {
  _Request(this.before, this.owner, this.answer, this.at);
  final String? before;

  /// How many there had been by the time of [answer].
  int at;
  final String owner;

  /// What the platform said, when it said it as it was asked.
  final Object? answer;
  final done = Completer<Object?>();
}

class _Phone {
  _Phone(this.async, this.kind, int seed) : random = Random(seed) {
    size = 2 + random.nextInt(5);
    c = ProviderContainer(
      retry: random.nextBool() ? (_, _) => null : retryRequest,
      overrides: [
        dioProvider.overrideWithValue(
          Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
            ..httpClientAdapter = FakeApi({
              'GET /history': _asked,
              'GET /voicemail/messages': _asked,
              'GET /messages/threads': _asked,
              'GET /messages/threads/t/messages': _asked,
              'GET /recordings': _asked,
            }),
        ),
      ],
    );
    _in('ava');
  }

  final FakeAsync async;
  final _Kind kind;
  final Random random;
  late final ProviderContainer c;
  late final int size;
  final done = <String>[];
  void say(String s) => done.add(s);
  bool chance(int oneIn) => random.nextInt(oneIn) == 0;

  // -------------------------------------------------------- the platform

  int _n = 0;

  /// Those the phone has been told of.
  int _told = 0;
  int _minute = 0;
  String? person;
  final _rows = <String, List<Row>>{};
  List<Row> get rows => _rows[person]!;

  String get _at => kind == _Kind.threads ? 'lastAt' : 'at';
  String _now() =>
      DateTime.utc(2026).add(Duration(minutes: ++_minute)).toIso8601String();

  Row _row(String person, String at) {
    final id = '$person-${++_n}';
    return switch (kind) {
      _Kind.calls => {
        'id': id,
        'at': at,
        'direction': 'incoming',
        'outcome': 'missed',
        'number': '+61491570006',
      },
      _Kind.voicemail => {
        'id': id,
        'boxId': 'b',
        'boxName': 'Mine',
        'at': at,
        'number': '+61491570006',
        'durationSeconds': 9,
        'heard': false,
      },
      _Kind.threads => {
        'id': id,
        'lineId': 'l',
        'lineLabel': 'Sales',
        'number': '+61491570006',
        'lastAt': at,
        'lastText': 'word',
        'unread': 1,
        'channel': 'sms',
      },
      _Kind.texts => {
        'id': id,
        'threadId': 't',
        'direction': 'in',
        'at': at,
        'kind': 'text',
        'text': 'word',
        'status': 'received',
      },
      _Kind.recordings => {
        'id': id,
        'at': at,
        'direction': 'incoming',
        'number': '+61491570006',
        'durationSeconds': 9,
      },
    };
  }

  final open = <_Request>[];

  /// The one whose answer counts.
  _Request? _lastNewest;

  Object? _asked(SeenRequest r) {
    final owner = c.read(accessTokenProvider);
    if (owner == null) {
      throw _Broken('a page is asked for with nobody signed in');
    }
    final q = _Request(
      r.uri.queryParameters['before'],
      owner,
      chance(2) ? _answer(owner, r.uri.queryParameters['before']) : null,
      _n,
    );
    open.add(q);
    if (q.before == null) _lastNewest = q;
    return q.done.future;
  }

  Object? _answer(String owner, String? before) {
    final page = pageOf(
      _rows[owner]!,
      before: before,
      limit: size,
      at: _at,
      by: kind.by,
    )!;
    return {
      'items': [
        for (final r in kind == _Kind.texts ? page.items.reversed : page.items)
          {...r},
      ],
      'nextBefore': ?page.next,
      if (kind == _Kind.calls) 'counts': {'missed': 0, 'voicemail': 0},
      if (kind == _Kind.threads) 'unreadTotal': 0,
    };
  }

  void _reply(_Request q, {bool well = true}) {
    open.remove(q);
    if (well) {
      if (q.answer == null) q.at = _n;
      final a = (q.answer ?? _answer(q.owner, q.before))! as Row;
      if (identical(q, _lastNewest)) {
        _told = q.at;
        for (final r in a['items']! as List<Row>) {
          _late.remove(r['id']);
        }
      }
      q.done.complete(a);
    } else if (chance(2)) {
      q.done.complete((500, {'error': 'internal', 'message': 'Later'}));
    } else {
      q.done.completeError(const SocketException('lost'));
    }
    _pass();
  }

  // ------------------------------------------------------------ the phone

  ProviderListenable<Loaded<Object?>> get _state => switch (kind) {
    _Kind.calls => loadedCallsProvider(RecentsFilter.all),
    _Kind.voicemail => loadedVoicemailProvider(null),
    _Kind.threads => loadedThreadsProvider(null),
    _Kind.texts => loadedTextsProvider('t'),
    _Kind.recordings => loadedRecordingsProvider,
  };

  LoadedList<Object?> get _list => switch (kind) {
    _Kind.calls => c.read(loadedCallsProvider(RecentsFilter.all).notifier),
    _Kind.voicemail => c.read(loadedVoicemailProvider(null).notifier),
    _Kind.threads => c.read(loadedThreadsProvider(null).notifier),
    _Kind.texts => c.read(loadedTextsProvider('t').notifier),
    _Kind.recordings => c.read(loadedRecordingsProvider.notifier),
  };

  void _invalidate() => switch (kind) {
    _Kind.calls => c.invalidate(historyProvider),
    _Kind.voicemail => c.invalidate(voicemailMessagesProvider),
    _Kind.threads => c.invalidate(threadsProvider),
    _Kind.texts => c.invalidate(threadMessagesProvider),
    _Kind.recordings => c.invalidate(recordingsProvider),
  };

  ProviderSubscription<Object?>? _shown;
  Loaded<Object?> get now => c.read(_state);

  static (String, DateTime) idAt(Object? x) => switch (x) {
    HistoryEntry() => (x.id, x.at),
    VoicemailMessage() => (x.id, x.at),
    Thread() => (x.id, x.lastAt),
    Message() => (x.id, x.at),
    Recording() => (x.id, x.at),
    _ => throw StateError('$x'),
  };

  void _pass() => async.elapse(const Duration(milliseconds: 1));

  void _in(String who) {
    person = who;
    _gone.clear();
    _rows[who] ??= [
      for (var i = random.nextInt(25); i > 0; i--) _row(who, _now()),
    ].reversed.toList();
    c.read(accessTokenProvider.notifier).set(who);
    _show();
  }

  void _show() {
    _shown ??= c.listen(_state, (_, _) {});
    _pass();
  }

  void _hide() {
    _shown?.close();
    _shown = null;
    _pass();
  }

  /// Deleted here.
  final _gone = <String>{};

  /// Calls that were written down after a newer one, and that no newest page has
  /// had. With a page's worth of newer ones by then it would never have them; a
  /// real page has 50, and that doesn't happen.
  final _late = <String>{};

  void _news() {
    final at = _now();
    // A call that ended later than one that began after it goes in below.
    final below = kind == _Kind.calls && rows.length > 1 && chance(4);
    if (below) {
      final then = DateTime.parse('${rows[1]['at']}');
      if (!then.isBefore(DateTime.parse('${rows[0]['at']}'))) {
        return;
      }
      final r = _row(
        person!,
        then.add(const Duration(milliseconds: 1)).toIso8601String(),
      );
      rows.insert(1, r);
      _late.add('${r['id']}');
    } else {
      rows.insert(0, _row(person!, at));
    }
  }

  void step() {
    final n = random.nextInt(100);
    if (n < 30) {
      if (open.isEmpty) return;
      final q = open[random.nextInt(open.length)];
      final well = !chance(5);
      say(
        '${q.before == null ? 'the newest page' : 'an older page'} '
        '${well ? 'comes' : 'fails'}',
      );
      _reply(q, well: well);
    } else if (n < 48) {
      if (_shown == null) return;
      say('the end comes near');
      unawaited(_list.load());
      _pass();
    } else if (n < 60) {
      say('a new one');
      _news();
    } else if (n < 66) {
      if (kind != _Kind.threads || rows.isEmpty) return;
      say('an old conversation goes on');
      final r = rows.removeAt(random.nextInt(rows.length));
      rows.insert(0, {...r, 'lastAt': _now()});
    } else if (n < 72) {
      if (kind.by != By.position || rows.isEmpty) return;
      final r = rows.removeAt(random.nextInt(rows.length));
      say('${r['id']} is deleted on another phone');
    } else if (n < 78) {
      if (kind != _Kind.voicemail || now.items.isEmpty) return;
      final x = now.items[random.nextInt(now.items.length)]!;
      final id = idAt(x).$1;
      final r = rows.where((r) => r['id'] == id).firstOrNull;
      if (r == null) return;
      if (chance(2)) {
        say('$id is deleted here');
        rows.remove(r);
        _gone.add(id);
        _list.remove(id);
      } else {
        say('$id is heard here');
        r['heard'] = true;
        _list.put(VoicemailMessage.fromJson(r));
      }
      _invalidate();
      _pass();
    } else if (n < 88) {
      say('refresh');
      _invalidate();
      _pass();
    } else if (n < 92) {
      if (_shown == null) return;
      say('pull down');
      unawaited(_list.startOver());
      _pass();
    } else if (n < 95) {
      say(_shown == null ? 'opened' : 'left');
      _shown == null ? _show() : _hide();
    } else if (n < 97) {
      final s = random.nextInt(50);
      say('$s seconds');
      async.elapse(Duration(seconds: s));
    } else {
      final next = chance(2) ? 'ava' : 'ben';
      say('sign out, and $next signs in');
      final asked = open.length;
      c.read(accessTokenProvider.notifier).set(null);
      c.read(accountCacheProvider).dropAll();
      _hide();
      person = null;
      async.elapse(const Duration(seconds: 1));
      if (open.length > asked) {
        throw _Broken('a page is asked for with nobody signed in');
      }
      _in(next);
    }
  }

  void check() {
    if (_shown == null) return;
    final s = now;
    final all = [for (final x in s.items) idAt(x)];
    final ids = {for (final (id, _) in all) id};
    if (ids.any((id) => !id.startsWith('$person-'))) {
      throw _Broken("somebody else's are here");
    }
    if (ids.length < all.length) throw _Broken('one is here twice');
    for (var i = 1; i < all.length; i++) {
      if (all[i].$2.isAfter(all[i - 1].$2)) throw _Broken('out of order');
    }
    if (_gone.any(ids.contains)) throw _Broken('a deleted one is back');
    if (s.loading && !open.any((q) => q.before != null)) {
      throw _Broken('it says it loads, and nothing is on its way');
    }
    if (kind.by == By.position || all.isEmpty) return;
    for (final r in rows) {
      final at = DateTime.parse('${r[_at]}');
      if (at.isBefore(all.first.$2) &&
          at.isAfter(all.last.$2) &&
          !ids.contains(r['id'])) {
        // What has come in since is for the next refresh to bring.
        if (int.parse('${r['id']}'.split('-').last) > _told) continue;
        if (_late.contains(r['id'])) continue;
        throw _Broken('one in the middle is missing');
      }
    }
  }

  /// Every answer comes from here on; a refresh, or a pull down, and on to the
  /// end: all there is.
  void heal() {
    void quiet() {
      for (var i = 0; i < 200; i++) {
        while (open.isNotEmpty) {
          _reply(open.first);
        }
        async.elapse(const Duration(seconds: 1));
        if (i > 60 && open.isEmpty) return;
      }
    }

    _show();
    quiet();
    final pull = chance(2);
    say('all is well, and a ${pull ? 'pull down' : 'refresh'}');
    // Counted by position, one that goes between two pages goes the second time.
    for (var n = pull || kind.by != By.position ? 1 : 2; n > 0; n--) {
      if (pull) {
        unawaited(_list.startOver());
      } else {
        _invalidate();
      }
      quiet();
      check();
      for (var i = 0; now.more; i++) {
        if (i > 60) throw _Broken('it never ends');
        unawaited(_list.load());
        quiet();
        check();
      }
    }
    String shown(Object? x) =>
        x is VoicemailMessage ? '${x.id} ${x.heard}' : idAt(x).$1;
    final here = [for (final x in now.items) shown(x)];
    final there = [
      for (final r in rows)
        if (!_late.contains(r['id']) ||
            now.items.any((x) => idAt(x).$1 == r['id']))
          kind == _Kind.voicemail ? '${r['id']} ${r['heard']}' : '${r['id']}',
    ];
    if ('$here' != '$there') {
      throw _Broken('at the end: $here, and the platform has $there');
    }
  }
}

void main() {
  for (final kind in _Kind.values) {
    test('older items: ${kind.name}', () {
      final broken = <String, List<String>>{};
      for (var seed = _from; seed < _from + _runs; seed++) {
        fakeAsync((async) {
          final p = _Phone(async, kind, seed);
          try {
            for (var i = 0; i < 60; i++) {
              p.step();
              p.check();
            }
            p.heal();
          } on _Broken catch (e) {
            broken
                .putIfAbsent(e.rule.split(':').first, () => [])
                .add('seed $seed: ${e.rule}\n      ${p.done.join('\n      ')}');
          }
          p.c.dispose();
          async.elapse(const Duration(minutes: 5));
        });
      }
      if (broken.isEmpty) return;
      final b = StringBuffer();
      broken.forEach((rule, all) {
        all.sort((x, y) => x.length.compareTo(y.length));
        b.writeln('${all.length} x $rule\n    ${all.first}');
      });
      fail('$b'.length > 9000 ? '$b'.substring(0, 9000) : '$b');
    });
  }
}
