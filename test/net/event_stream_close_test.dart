// Closing `GET /events` against a server that has nothing to say. The stream
// is quiet for minutes at a time, so a close that waits for the next event
// holds up whoever asked for it and leaves the connection open. And telling
// that quiet from a connection that has died: only the heartbeat differs.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';

/// Speaks just enough HTTP for one event stream per connection, on a bare
/// socket so it can see when the app hangs up.
class _QuietServer {
  _QuietServer._(this._server) {
    _server.listen((s) {
      final c = _Connection(s, answer: answers);
      connections.add(c);
    });
  }

  static Future<_QuietServer> start() async =>
      _QuietServer._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  final ServerSocket _server;
  final connections = <_Connection>[];

  /// False: takes the request and never answers it.
  bool answers = true;

  int get open => connections.where((c) => !c.hungUp).length;

  Dio dio() => Dio(BaseOptions(baseUrl: 'http://127.0.0.1:${_server.port}'));

  Future<void> close() async {
    for (final c in connections) {
      c.drop();
    }
    await _server.close();
  }
}

class _Connection {
  _Connection(this._socket, {required bool answer}) {
    // Writing to a socket the app has closed fails here, which is expected.
    _socket.done.catchError((Object _) {});
    _socket.listen(
      (bytes) {
        _request += latin1.decode(bytes);
        if (asked || !_request.contains('\r\n\r\n')) return;
        asked = true;
        if (!answer) return;
        _socket.write(
          'HTTP/1.1 200 OK\r\n'
          'content-type: text/event-stream\r\n'
          'transfer-encoding: chunked\r\n\r\n',
        );
        send('presence.snapshot', '{"items":[]}');
      },
      onError: (Object _) => hungUp = true,
      onDone: () => hungUp = true,
      cancelOnError: true,
    );
  }

  final Socket _socket;
  var _request = '';
  bool asked = false;
  bool hungUp = false;

  void send(String type, String data) =>
      _chunk('event: $type\ndata: $data\n\n');

  void heartbeat() => _chunk(': keep-alive\n\n');

  void _chunk(String text) =>
      _socket.write('${text.length.toRadixString(16)}\r\n$text\r\n');

  /// Goes away halfway through the answer.
  void drop() => _socket.destroy();
}

/// Far less than the time to the next event, which never comes here.
const _quick = Duration(seconds: 1);

Future<void> _until(bool Function() done, String what) async {
  final waited = Stopwatch()..start();
  while (!done()) {
    if (waited.elapsed > const Duration(seconds: 5)) fail('Waited for $what');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Long enough for anything late to show itself.
Future<void> _linger() =>
    Future<void>.delayed(const Duration(milliseconds: 300));

/// Runs [body] and returns every error nobody caught.
Future<List<Object>> _uncaught(Future<void> Function() body) async {
  final errors = <Object>[];
  final done = Completer<void>();
  runZonedGuarded(() async {
    try {
      await body();
      done.complete();
    } catch (e, s) {
      done.completeError(e, s);
    }
  }, (e, _) => errors.add(e));
  await done.future;
  return errors;
}

LiveEvents _live(Dio dio, {Duration silence = eventsSilence}) => LiveEvents(
  connect: () => connectEvents(dio, silence: silence),
  poll: (etag) async => (items: null, etag: etag),
);

void main() {
  late _QuietServer server;
  late Dio dio;

  setUpAll(() => HttpOverrides.global = null);

  setUp(() async {
    server = await _QuietServer.start();
    dio = server.dio();
  });

  tearDown(() async {
    dio.close(force: true);
    await server.close();
  });

  test('closing is quick while the server is silent, and hangs up', () async {
    final first = Completer<ServerEvent>();
    final sub = connectEvents(dio).listen(first.complete);
    await first.future;

    await sub.cancel().timeout(_quick);
    await _until(() => server.open == 0, 'the app to hang up');
  });

  test('nothing arrives and no error escapes after closing', () async {
    final errors = await _uncaught(() async {
      final live = _live(dio);
      final got = <String>[];
      live.events.listen((e) => got.add(e.type));
      live.resume();
      await _until(() => got.isNotEmpty, 'the first event');

      live.pause();
      // What ended the wait before: another event, then the server going.
      server.connections.single.send('badges', '{"recents":1}');
      await _linger();
      server.connections.single.drop();
      await _linger();
      expect(got, ['presence.snapshot']);
      expect(live.consecutiveFailures, 0);
      await live.dispose();
    });
    expect(errors, isEmpty);
  });

  test('no error escapes when the server goes away after closing', () async {
    final errors = await _uncaught(() async {
      final live = _live(dio);
      final first = live.events.first;
      live.resume();
      await first;
      live.pause();
      server.connections.single.drop();
      await _linger();
      await live.dispose();
    });
    expect(errors, isEmpty);
  });

  test('connecting again after a close gets events', () async {
    final first = Completer<ServerEvent>();
    final sub = connectEvents(dio).listen(first.complete);
    await first.future;
    await sub.cancel().timeout(_quick);

    final e = await connectEvents(dio).first.timeout(_quick);
    expect(e.type, 'presence.snapshot');
    expect(server.connections, hasLength(2));
    await _until(() => server.open == 0, 'the app to hang up');
  });

  test('two quick close and connect pairs leave one stream', () async {
    final errors = await _uncaught(() async {
      final live = _live(dio);
      final got = <String>[];
      live.events.listen((e) => got.add(e.type));
      live.resume();
      await _until(() => got.isNotEmpty, 'the first event');
      got.clear();

      live
        ..pause()
        ..resume()
        ..pause()
        ..resume();
      await _until(() => got.isNotEmpty, 'an event after coming back');
      await _until(() => server.open == 1, 'only one open stream');
      await _linger();
      expect(server.open, 1);
      expect(got, ['presence.snapshot']);

      server.connections
          .singleWhere((c) => !c.hungUp)
          .send('badges', '{"recents":1}');
      await _until(() => got.length == 2, 'the open stream to deliver');
      expect(got, ['presence.snapshot', 'badges']);
      await live.dispose();
      await _until(() => server.open == 0, 'the app to hang up');
    });
    expect(errors, isEmpty);
  });

  test('closing before the server has answered', () async {
    server.answers = false;
    final errors = await _uncaught(() async {
      final sub = connectEvents(dio).listen((_) {});
      await _until(
        () => server.connections.any((c) => c.asked),
        'the request to arrive',
      );
      await sub.cancel().timeout(_quick);
      await _until(() => server.open == 0, 'the app to hang up');
      await _linger();
    });
    expect(errors, isEmpty);
  });

  test('closing while still connecting', () async {
    final errors = await _uncaught(() async {
      // At once, then a little later each time.
      for (var turns = 0; turns < 20; turns++) {
        final sub = connectEvents(dio).listen((_) {});
        for (var i = 0; i < turns; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        await sub.cancel().timeout(_quick);
      }
      await _linger();
      expect(server.open, 0);
    });
    expect(errors, isEmpty);
  });

  test('the app allows for a late heartbeat, and one lost', () async {
    // The contract's heartbeat is every 25 s.
    expect(eventsSilence, greaterThan(const Duration(seconds: 25) * 2));
    final sent = <RequestOptions>[];
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) {
          sent.add(o);
          h.next(o);
        },
      ),
    );
    await connectEvents(dio).first;
    expect(sent.single.receiveTimeout, eventsSilence);
  });

  test('heartbeats alone keep a quiet stream open', () async {
    final live = _live(dio, silence: const Duration(milliseconds: 500));
    final first = live.events.first;
    live.resume();
    await first;
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      server.connections.first.heartbeat();
    }
    expect(server.connections, hasLength(1));
    expect(server.open, 1);
    expect(live.consecutiveFailures, 0);
    await live.dispose();
  });

  test('no heartbeat: hangs up and opens another, with no error', () async {
    final errors = await _uncaught(() async {
      final live = _live(dio, silence: const Duration(milliseconds: 500));
      final got = <String>[];
      final shown = <Object>[];
      live.events.listen((e) => got.add(e.type), onError: shown.add);
      live.resume();
      await _until(() => got.length == 2, 'the snapshot from a new stream');
      expect(server.connections, hasLength(2));
      expect(live.consecutiveFailures, 0);
      expect(shown, isEmpty);
      await _until(() => server.connections.first.hungUp, 'the old one closed');
      await live.dispose();
    });
    expect(errors, isEmpty);
  });
}
