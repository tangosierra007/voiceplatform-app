// The platform for the lists: each person's calls, voicemail and texts, which
// others change too, the event stream that tells of it, and requests that are
// slow, refused, or done and their answer lost.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart'
    show DioException, DioExceptionType, RequestOptions;
import 'package:voiceplatform_app/calls/numbers.dart' show nationalDigits;
import 'package:voiceplatform_app/net/events.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../../tool/mock_server/paging.dart';
import '../support/fake_api.dart';
import 'platform.dart';

typedef Json = Map<String, Object?>;

/// What is to happen to the next request that changes something, and to which.
enum Fate { refused, broken, lost, slow }

/// The two halves of the badges, each with its lists.
enum Part { recents, messages }

/// One person's lists, as the platform has them.
class Lists {
  Lists(DateTime now) {
    // The fixtures' days, moved to just before today.
    final by = now.difference(DateTime.parse('2026-10-27T05:00:00Z'));
    List<Json> copy(List<Map<String, Object?>> from) => [
      for (final m in from)
        {
          for (final MapEntry(:key, :value) in m.entries)
            key: (key == 'at' || key == 'lastAt')
                ? _time(DateTime.parse('$value').add(by))
                : value,
        },
    ];
    history = copy(fx.history);
    voicemails = copy(fx.voicemails);
    threads = copy(fx.threads);
    recordings = copy(fx.recordings);
    texts = {
      for (final MapEntry(:key, :value) in fx.threadMessages.entries)
        key: copy(value),
    };
    unseen = {
      for (final h in history)
        if (h['outcome'] == 'missed') h['id']! as String,
    };
  }

  late final List<Json> history;
  late final List<Json> voicemails;
  late final List<Json> threads;
  late final List<Json> recordings;
  late final Map<String, List<Json>> texts;

  /// Missed calls nobody has looked at.
  late final Set<String> unseen;

  Iterable<Json> get fresh => voicemails.where((v) => v['heard'] != true);
  int unread([String? line]) => threads
      .where((t) => line == null || t['lineId'] == line)
      .fold(0, (n, t) => n + (t['unread']! as int));

  Json get badges => {
    'recents': unseen.length + fresh.length,
    'messages': unread(),
  };

  List<Json> calls(String filter, {bool mine = false}) => [
    for (final h in history)
      if ((filter == 'all' ||
              h['outcome'] == filter ||
              filter == 'missed' && h['outcome'] == 'voicemail') &&
          (!mine || h['mine'] == true))
        h,
  ];

  List<Json> messages(String? box) => [
    for (final v in voicemails)
      if (box == null || v['boxId'] == box) v,
  ];

  List<Json> conversations(String? line) => [
    for (final t in threads)
      if (line == null || t['lineId'] == line) t,
  ];
}

String _time(DateTime t) => t.toUtc().toIso8601String();

class _Open {
  _Open(this.device);
  final String device;
  final out = StreamController<ServerEvent>();
  Timer? silence;
  bool dead = false;
}

class ListsPlatform extends MemoryPlatform {
  ListsPlatform(
    super.random,
    DateTime Function() now, {
    required this.badgesOnOpen,
    this.pageSize = 50,
    this.many = 0,
  }) {
    this.now = now;
    void on(String route, Object? Function(SeenRequest, Lists) f) =>
        api.routes[route] = (r) => _older(
          r,
          () => answer(
            r,
            (r, d) => MemoryPlatform.marked(f(r, _of(d)), who[d]!),
            signedIn: true,
          ),
        );
    String? q(SeenRequest r, String name) => r.uri.queryParameters[name];
    on(
      'GET /me',
      (_, l) => {...fx.me(status: 'available'), 'badges': l.badges},
    );
    on('GET /history', (r, l) {
      final number = q(r, 'number');
      return {
        ..._page(r, [
          for (final h in l.calls(
            q(r, 'filter') ?? 'all',
            mine: q(r, 'mine') == 'true',
          ))
            if (number == null ||
                nationalDigits('${h['number']}') == nationalDigits(number))
              h,
        ]),
        'counts': {'missed': l.unseen.length, 'voicemail': l.fresh.length},
      };
    });
    on('POST /history/seen', (r, l) {
      final upTo = DateTime.parse(MemoryPlatform.field(r, 'upTo')!);
      change(l, () {
        l.unseen.removeWhere(
          (id) => l.history.any((h) => h['id'] == id && !_at(h).isAfter(upTo)),
        );
      });
      return null;
    });
    on(
      'GET /voicemail/boxes',
      (_, l) => [
        for (final b in fx.voicemailBoxes)
          {
            ...b,
            'newCount': l.fresh.where((v) => v['boxId'] == b['id']).length,
            'totalCount': l.messages('${b['id']}').length,
          },
      ],
    );
    on(
      'GET /voicemail/messages',
      (r, l) => _page(r, l.messages(q(r, 'boxId')), by: By.position),
    );
    on(
      'GET /messages/threads',
      (r, l) => {
        ..._page(
          r,
          l.conversations(q(r, 'lineId')).take(mostThreads).toList(),
          at: 'lastAt',
        ),
        'unreadTotal': l.unread(q(r, 'lineId')),
      },
    );
    on('GET /recordings', (r, l) => _page(r, l.recordings, by: By.position));
    on('POST /messages/send', (r, l) {
      final body = jsonDecode(r.body) as Json;
      final text = body['text']! as String;
      sent.add(text);
      final t = _thread(l, '${body['lineId']}', '${body['to']}');
      return _say(l, t, {
        'direction': 'out',
        'text': text,
        'senderName': 'Ava',
        'status': 'queued',
      });
    });
    api.routes['POST /messages/send'] = _changing('POST /messages/send');
    for (final v in fx.voicemails) {
      _voicemailRoutes('${v['id']}');
    }
    for (final t in fx.threads) {
      _threadRoutes('${t['id']}');
    }
    for (final r in fx.recordings) {
      _recordingRoutes('${r['id']}');
    }
  }

  /// The mock server says the counts as a stream opens. The contract promises
  /// them only "when either changes".
  final bool badgesOnOpen;

  final _lists = <String, Lists>{};
  Lists of(String person) => _lists[person] ??= _filled(Lists(now()));

  /// The rows of a page at most, however many the app asks for.
  final int pageSize;

  /// So many more of everything, older than the fixtures.
  final int many;

  Lists _filled(Lists l) {
    final from = DateTime.parse('${l.history.last['at']}');
    for (var i = 1; i <= many; i++) {
      final at = _time(from.subtract(Duration(hours: 9 * i)));
      final number = '+6149157${'${i % 1000}'.padLeft(4, '0')}';
      final missed = i % 5 == 0;
      l.history.add({
        ...l.history[1],
        'id': 'old-call-$i',
        'at': at,
        'number': number,
        'name': 'Old $i',
        'outcome': missed ? 'voicemail' : 'answered',
        'mine': i.isEven,
        if (missed) 'voicemailId': 'old-voicemail-$i',
      });
      if (missed || i % 3 == 0) {
        final box = fx.voicemailBoxes[i % 3];
        l.voicemails.add({
          ...l.voicemails.first,
          'id': 'old-voicemail-$i',
          'boxId': box['id'],
          'boxName': box['name'],
          'at': at,
          'number': number,
          'name': 'Old $i',
          'heard': i != 45,
          // Short: dio reads an answer over 50 KB in an isolate of its own, which
          // a test's clock never sees done.
          'waveform': const <double>[],
        });
        _voicemailRoutes('old-voicemail-$i');
        l.recordings.add({
          ...l.recordings.first,
          'id': 'old-recording-$i',
          'at': at,
          'number': number,
          'name': 'Old $i',
        });
        _recordingRoutes('old-recording-$i');
      }
      final id = 'old-thread-$i';
      final text = {
        'id': 'old-text-$i',
        'threadId': id,
        'direction': 'in',
        'at': at,
        'kind': 'text',
        'text': 'old text $i',
        'status': 'received',
      };
      l.threads.add({
        ...l.threads[i % 4],
        'id': id,
        'number': number,
        'name': 'Old $i',
        'lastAt': at,
        'lastText': text['text'],
        'unread': i == 40 ? 2 : 0,
      });
      l.texts[id] = [text];
      _threadRoutes(id);
      final olivia = '${fx.threads.first['id']}';
      l.texts[olivia]!.insert(0, {
        ...text,
        'id': 'older-text-$i',
        'threadId': olivia,
        'at': _time(from.subtract(Duration(minutes: 40 * i))),
        'text': 'older text $i',
      });
    }
    for (final rows in [
      l.history,
      l.voicemails,
      l.recordings,
      l.threads,
      ...l.texts.values,
    ]) {
      final oldestFirst = l.texts.values.contains(rows);
      final by = rows == l.threads ? 'lastAt' : 'at';
      rows.sort((a, b) => '${b[by]}'.compareTo('${a[by]}'));
      if (oldestFirst) rows.setAll(0, [...rows.reversed]);
    }
    return l;
  }

  /// Now and then an older page takes its time or doesn't come.
  bool oddPages = false;

  Future<Object?> _older(SeenRequest r, Future<Object?> Function() ask) async {
    final odd = oddPages && r.uri.queryParameters['before'] != null
        ? random.nextInt(8)
        : 7;
    if (odd > 3) return ask();
    pending++;
    try {
      if (odd == 0) return (500, {'error': 'internal', 'message': 'Later'});
      // What it says is from before the wait, or from after it.
      if (odd == 1) await _wait();
      final a = await ask();
      if (odd == 2) await _wait();
      if (odd == 3) throw const SocketException('the page is lost');
      return a;
    } finally {
      pending--;
    }
  }

  Future<void> _wait() =>
      Future.delayed(Duration(milliseconds: 500 + random.nextInt(9000)));

  /// How much of [Lists.voicemails] had been deleted as a cursor was given.
  final _given = <String, int>{};

  /// A page counted from the top came after one had gone: the platform left one
  /// out, and the app can't know.
  bool leftOut = false;
  int _deleted = 0;

  Json _page(
    SeenRequest r,
    List<Json> rows, {
    String at = 'at',
    By by = By.row,
  }) {
    final q = r.uri.queryParameters;
    final page = pageOf(
      rows,
      before: q['before'],
      limit: min(pageSize, int.parse(q['limit'] ?? '50')),
      at: at,
      by: by,
    );
    if (page == null) throw StateError('no such limit: ${r.uri}');
    if (q['before'] case final before?) {
      olderPages++;
      if (by == By.position && _given[before] != _deleted) leftOut = true;
    }
    if (page.next case final next? when by == By.position) {
      _given[next] = _deleted;
    }
    return {'items': page.items, 'nextBefore': ?page.next};
  }

  /// Requests for another page than the newest.
  int olderPages = 0;

  Lists _of(String device) => of(who[device]!);

  /// The texts the platform has taken, in order.
  final sent = <String>[];

  /// For the next request that changes something.
  Fate? next;

  /// What went wrong for a person who asked for something: said to the app and
  /// not yet looked at.
  final failed = <String>[];

  /// What was done, and the app knows.
  final done = <String>[];
  int _ids = 0;

  static DateTime _at(Json m) => DateTime.parse('${m['at']}');

  // ------------------------------------------------------------- requests

  /// The route [key], with [next] for it.
  Object? Function(SeenRequest) _changing(String key) {
    final f = api.routes[key]!;
    return (r) async {
      final fate = next;
      next = null;
      pending++;
      try {
        if (fate == Fate.slow) {
          await Future<void>.delayed(const Duration(seconds: 9));
        }
        if (fate == Fate.refused || fate == Fate.broken) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          failed.add(key);
          return fate == Fate.refused
              ? (409, {'error': 'legal_hold', 'message': 'No'})
              : (500, {'error': 'internal', 'message': 'Later'});
        }
        final Object? a;
        try {
          a = await (f(r)! as Future<Object?>);
        } catch (_) {
          failed.add(key);
          rethrow;
        }
        if (a case (final int status, _) when status >= 400 && status != 401) {
          failed.add(key);
        }
        if (fate == Fate.lost) {
          failed.add(key);
          throw const SocketException('the answer is lost');
        }
        if (a is! (int, Object?)) done.add(key);
        return a;
      } finally {
        pending--;
      }
    };
  }

  void _own(
    String route,
    Object? Function(SeenRequest r, Lists l) f, {
    bool changes = true,
  }) {
    api.routes[route] = (r) => _older(
      r,
      () => answer(
        r,
        (r, d) => MemoryPlatform.marked(f(r, _of(d)), who[d]!),
        signedIn: true,
      ),
    );
    if (changes) api.routes[route] = _changing(route);
  }

  static const _gone = (404, {'error': 'not_found', 'message': 'Not found'});

  void _voicemailRoutes(String id) {
    Json? find(Lists l) => l.voicemails.where((v) => v['id'] == id).firstOrNull;
    final at = 'POST /voicemail/messages/$id';
    _own('$at/media-url', (_, l) {
      if (find(l) == null) return _gone;
      return {'url': '/app/v1/media/$id', 'expiresAt': _time(now())};
    });
    _own('$at/read', (r, l) {
      final v = find(l);
      if (v == null) return _gone;
      change(l, () => v['heard'] = r.body.contains('true'));
      return null;
    });
    _own('$at/delete', (_, l) {
      if (find(l) == null) return _gone;
      delete(l, id);
      return null;
    });
  }

  void _recordingRoutes(String id) =>
      _own('POST /recordings/$id/media-url', (_, l) {
        if (!l.recordings.any((r) => r['id'] == id)) return _gone;
        return {'url': '/app/v1/media/$id', 'expiresAt': _time(now())};
      });

  void _threadRoutes(String id) {
    _own('GET /messages/threads/$id/messages', changes: false, (r, l) {
      final t = l.texts[id];
      if (t == null) return _gone;
      // The newest page first, and in it the oldest text first.
      final page = _page(r, [...t.reversed], by: By.time);
      return {...page, 'items': (page['items']! as List).reversed.toList()};
    });
    _own('POST /messages/threads/$id/read', changes: false, (_, l) {
      read(l, id);
      return null;
    });
  }

  // -------------------------------------------------- what happens there

  /// When each half was last changed, and was last made known to the app.
  final _changed = <(Lists, Part), DateTime>{};
  final _told = <(String, Part), DateTime>{};

  /// The app has had the news of [part]: from here it shows what there was.
  void tell(String person, Part part) => _told[(person, part)] = now();

  /// Nothing has changed in [part] that the app hasn't been told of.
  bool knows(String person, Part part) {
    final c = _changed[(of(person), part)];
    final t = _told[(person, part)];
    return c == null || t != null && !t.isBefore(c);
  }

  /// Does [f], and says so on the streams when it moved a count.
  void change(Lists l, void Function() f, {Part? quiet}) {
    final was = l.badges;
    f();
    if (quiet != null) _changed[(l, quiet)] = now();
    final b = l.badges;
    final moved = [
      for (final p in Part.values)
        if (b[p.name] != was[p.name]) p,
    ];
    for (final p in moved) {
      _changed[(l, p)] = now();
    }
    if (moved.isEmpty) return;
    for (final s in _streams) {
      if (s.dead || _of(s.device) != l) continue;
      s.out.add(ServerEvent('badges', b));
      for (final p in moved) {
        tell(who[s.device]!, p);
      }
    }
  }

  String _id(String kind) => '$kind-${++_ids}';

  Json call(Lists l, String number, String outcome, {String? voicemail}) {
    final h = <String, Object?>{
      'id': _id('call'),
      'at': _time(now()),
      'direction': 'incoming',
      'outcome': outcome,
      'number': number,
      'name': 'Caller $_ids',
      'line': 'Sales',
      'mine': _ids.isEven,
      'voicemailId': ?voicemail,
      if (outcome == 'answered') 'durationSeconds': 20,
    };
    change(l, quiet: Part.recents, () {
      l.history.insert(0, h);
      if (outcome == 'missed') l.unseen.add('${h['id']}');
    });
    return h;
  }

  void voicemail(Lists l, String number) {
    final id = _id('voicemail');
    final box = fx.voicemailBoxes[random.nextInt(3)];
    _voicemailRoutes(id);
    change(l, () {
      l.voicemails.insert(0, {
        'id': id,
        'boxId': box['id'],
        'boxName': box['name'],
        'at': _time(now()),
        'number': number,
        'name': 'Caller $_ids',
        'durationSeconds': 12,
        'heard': false,
        'waveform': const [0.2, 0.6],
        'transcript': null,
      });
      call(l, number, 'voicemail', voicemail: id);
    });
  }

  void delete(Lists l, String id) => change(l, quiet: Part.recents, () {
    _deleted++;
    l.voicemails.removeWhere((v) => v['id'] == id);
    for (final h in l.history) {
      if (h['voicemailId'] == id) h.remove('voicemailId');
    }
  });

  void recording(Lists l, String number) {
    final id = _id('recording');
    _recordingRoutes(id);
    l.recordings.insert(0, {
      ...fx.recordings.first,
      'id': id,
      'at': _time(now()),
      'number': number,
      'name': 'Caller $_ids',
    });
  }

  void unrecord(Lists l, String id) {
    _deleted++;
    l.recordings.removeWhere((r) => r['id'] == id);
  }

  void read(Lists l, String thread) => change(l, () {
    l.threads.firstWhere((t) => t['id'] == thread)['unread'] = 0;
  });

  void text(Lists l, String number) => _say(
    l,
    _thread(l, '${fx.smsLines[random.nextInt(2)]['id']}', number),
    {'direction': 'in', 'text': 'word ${++_ids}', 'status': 'received'},
  );

  void textIn(Lists l, Json thread, String text) =>
      _say(l, thread, {'direction': 'in', 'text': text, 'status': 'received'});

  Json _thread(Lists l, String line, String number) {
    final e164 = number.startsWith('+')
        ? number
        : '+61${nationalDigits(number).replaceFirst(RegExp('^0'), '')}';
    final there = l.threads
        .where((t) => t['lineId'] == line && t['number'] == e164)
        .firstOrNull;
    if (there != null) return there;
    final id = _id('thread');
    final t = <String, Object?>{
      'id': id,
      'lineId': line,
      'lineLabel': fx.smsLines.firstWhere((x) => x['id'] == line)['label'],
      'number': e164,
      'lastAt': _time(now()),
      'lastText': '',
      'unread': 0,
      'channel': 'sms',
    };
    l.threads.add(t);
    l.texts[id] = [];
    _threadRoutes(id);
    return t;
  }

  Json _say(Lists l, Json t, Json what) {
    final m = <String, Object?>{
      'id': _id('text'),
      'threadId': t['id'],
      'at': _time(now()),
      'kind': 'text',
      ...what,
    };
    change(l, quiet: Part.messages, () {
      l.texts[t['id']]!.add(m);
      t['lastAt'] = m['at'];
      final mine = what['direction'] == 'out';
      t['lastText'] = '${mine ? 'You: ' : ''}${what['text']}';
      if (!mine) t['unread'] = (t['unread']! as int) + 1;
      l.threads
        ..remove(t)
        ..insert(0, t);
    });
    return m;
  }

  // -------------------------------------------------------------- stream

  final _streams = <_Open>[];

  /// The device the app is signed in with now.
  String? Function() device = () => null;

  bool _lost = false;

  Stream<ServerEvent> connect() {
    final d = device();
    final s = _Open(d ?? '');
    s.out.onListen = () => Timer(const Duration(milliseconds: 70), () {
      if (s.out.isClosed) return;
      if (!network || ill || d == null || revoked.contains(d)) {
        _lost = true;
        s.out.addError(const SocketException('no stream'));
        return;
      }
      _streams.add(s);
      s.out.add(ServerEvent('presence.snapshot', const {'items': <Object?>[]}));
      if (badgesOnOpen) {
        s.out.add(ServerEvent('badges', _of(d).badges));
      }
      if (_lost) {
        _lost = false;
        for (final p in Part.values) {
          tell(who[d]!, p);
        }
      }
    });
    s.out.onCancel = () {
      s.silence?.cancel();
      _streams.remove(s);
    };
    return s.out.stream;
  }

  /// A connection that is gone says nothing: the app finds out by its silence.
  void networkGone() {
    for (final s in [..._streams]) {
      s.dead = true;
      _lost = true;
      s.silence = Timer(const Duration(seconds: 60), () {
        if (s.out.isClosed) return;
        s.out.addError(
          DioException(
            requestOptions: RequestOptions(),
            type: DioExceptionType.receiveTimeout,
          ),
        );
      });
    }
  }

  void dispose() {
    for (final s in _streams) {
      s.silence?.cancel();
    }
  }
}
