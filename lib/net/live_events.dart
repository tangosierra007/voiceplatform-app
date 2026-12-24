import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth.dart';
import 'api.dart';
import 'api_log.dart';
import 'events.dart';
import 'read_each.dart';

/// One poll of `GET /presence`: the entries, or null when unchanged (304).
typedef PresencePoll = ({List<Map<String, Object?>>? items, String? etag});

/// Keeps the presence and badge events coming while the app is in the
/// foreground (spec 22, Contacts and presence; decision 138):
///
/// - [resume] opens `GET /events`; [pause] closes it and stops every timer.
///   Nothing runs in the background.
/// - A `reauth` event: [refreshToken] runs, then the stream reopens at once.
///   With no new token it counts as a failure: the old one may only bring the
///   next `reauth`.
/// - The stream failing or closing: reopen after a random wait of 1 to 3 s,
///   then 2 to 6 s, and so on up to 2 minutes ([longestWait]). When the platform
///   restarts, every phone loses its stream in the same moment.
/// - Not even a heartbeat for [eventsSilence]: reopen at once.
/// - Three failures in a row: fall back. Poll `GET /presence` (with its ETag)
///   every 30 s while Contacts or Transfer is open ([presenceVisible]), and
///   go on trying the stream. The first event on a reopened stream ends the
///   fallback.
///
/// Polled presence comes out of [events] as a `presence.snapshot`, so screens
/// handle one kind of event whichever way it arrived. Only timers are used,
/// so fake_async drives it in tests.
class LiveEvents {
  LiveEvents({
    required this.connect,
    required this.poll,
    Future<bool> Function()? refreshToken,
    math.Random? random,
  }) : refreshToken = refreshToken ?? _noRefresh,
       _random = random ?? math.Random();

  static Future<bool> _noRefresh() async => true;

  /// Opens the event stream. Cancelling the subscription closes it.
  final Stream<ServerEvent> Function() connect;

  /// `GET /presence` with `If-None-Match: <etag>`.
  final Future<PresencePoll> Function(String? etag) poll;

  /// Gets a new access token before the stream reopens after `reauth`; false
  /// when there is none.
  final Future<bool> Function() refreshToken;

  static const failuresBeforeFallback = 3;
  static const pollEvery = Duration(seconds: 30);

  /// The longest the nth failure in a row (n = 1, 2, …) waits before the stream
  /// is tried again; the shortest is a third of it.
  static Duration longestWait(int failures) =>
      Duration(seconds: math.min(3 << math.min(failures - 1, 6), 120));

  final math.Random _random;

  Duration _wait() =>
      longestWait(_failures) * ((1 + 2 * _random.nextDouble()) / 3);

  final _out = StreamController<ServerEvent>.broadcast();
  final _back = StreamController<void>.broadcast();
  StreamSubscription<ServerEvent>? _sub;
  Timer? _reconnect;
  Timer? _poll;
  bool _running = false;
  bool _presenceVisible = false;
  bool _gotEvent = false;
  bool _wasLost = false;
  int _failures = 0;
  String? _etag;
  int _generation = 0;

  /// Presence snapshots and changes, badges; from the stream or polling.
  Stream<ServerEvent> get events => _out.stream;

  /// The stream has events again after it was lost. Whatever changed meanwhile
  /// went unsaid: `badges` comes only as a count changes.
  Stream<void> get back => _back.stream;

  bool get isRunning => _running;
  bool get isStreamOpen => _sub != null;
  bool get inFallback => _failures >= failuresBeforeFallback;
  bool get isPolling => _poll != null;
  int get consecutiveFailures => _failures;

  /// Contacts or Transfer is on screen: polling runs only then.
  bool get presenceVisible => _presenceVisible;
  set presenceVisible(bool v) {
    if (_presenceVisible == v) return;
    _presenceVisible = v;
    _updatePolling();
  }

  /// The app came to the foreground.
  void resume() {
    if (_running) return;
    _running = true;
    // What failed before the app was away says nothing about now, and one more
    // failure could wait two minutes.
    _failures = 0;
    _wasLost = false;
    _open();
    _updatePolling();
  }

  /// The app went to the background: close the stream, stop every timer.
  void pause() {
    _running = false;
    _generation++;
    _closeStream();
    _reconnect?.cancel();
    _reconnect = null;
    _stopPolling();
  }

  Future<void> dispose() async {
    pause();
    await _out.close();
    await _back.close();
  }

  void _open() {
    if (!_running) return;
    _closeStream();
    _reconnect?.cancel();
    _reconnect = null;
    _gotEvent = false;
    final gen = ++_generation;
    _sub = connect().listen(
      (e) => _onEvent(gen, e),
      onError: (Object e) => _onError(gen, e),
      onDone: () => _onFailure(gen),
      cancelOnError: true,
    );
  }

  void _onEvent(int gen, ServerEvent e) {
    if (gen != _generation) return;
    if (!_gotEvent) {
      _gotEvent = true;
      _failures = 0;
      _stopPolling();
      if (_wasLost) _back.add(null);
      _wasLost = false;
    }
    if (e.type == 'reauth') {
      final mine = ++_generation;
      _closeStream();
      unawaited(
        refreshToken().catchError((Object _) => false).then((renewed) {
          if (mine != _generation) return;
          renewed ? _open() : _onFailure(mine);
        }),
      );
      return;
    }
    _out.add(e);
  }

  /// A stream that worked and then went silent lost its connection, most
  /// often to a change of network: the server is probably fine, so reopen
  /// at once.
  void _onError(int gen, Object e) {
    final silent =
        e is DioException && e.type == DioExceptionType.receiveTimeout;
    if (silent && _gotEvent && gen == _generation) {
      _wasLost = true;
      return _open();
    }
    _onFailure(gen);
  }

  void _onFailure(int gen) {
    if (gen != _generation || !_running) return;
    _sub = null;
    _wasLost = true;
    _failures++;
    _reconnect = Timer(_wait(), _open);
    _updatePolling();
  }

  void _closeStream() {
    _sub?.cancel();
    _sub = null;
  }

  void _updatePolling() {
    final want = _running && _presenceVisible && inFallback;
    if (want && _poll == null) {
      _pollOnce();
      _poll = Timer.periodic(pollEvery, (_) => _pollOnce());
    } else if (!want) {
      _stopPolling();
    }
  }

  void _stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  Future<void> _pollOnce() async {
    final gen = _generation;
    try {
      final r = await poll(_etag);
      if (gen != _generation || !_running) return;
      _etag = r.etag ?? _etag;
      if (r.items != null) {
        _out.add(ServerEvent('presence.snapshot', {'items': r.items}));
      }
    } catch (_) {
      // Try again on the next tick.
    }
  }
}

/// `GET /presence` through Dio, keeping the ETag (the generated client hides
/// both the header and the 304).
Future<PresencePoll> pollPresence(Dio dio, String? etag, {ApiLog? log}) async {
  final res = await dio.get<List<Object?>>(
    '/presence',
    options: Options(
      headers: {'If-None-Match': ?etag},
      validateStatus: (s) => s == 200 || s == 304,
    ),
  );
  final tag = res.headers.value('etag');
  if (res.statusCode == 304) return (items: null, etag: tag ?? etag);
  try {
    return (
      // Tried here, so that one that can't be read is left out here.
      items: readEach(res.data ?? const [], (i) {
        PresenceEntry.fromJson(i);
        return i;
      }),
      etag: tag,
    );
  } catch (e, s) {
    log?.logError(e, s, res.requestOptions, response: res);
    rethrow;
  }
}

/// The event stream through Dio, closed (request cancelled) on cancel.
Stream<ServerEvent> connectEvents(Dio dio, {Duration silence = eventsSilence}) {
  final cancel = CancelToken();
  late final StreamController<ServerEvent> c;
  StreamSubscription<ServerEvent>? sub;
  c = StreamController<ServerEvent>(
    onListen: () {
      sub = openEvents(
        dio,
        cancelToken: cancel,
        silence: silence,
      ).listen(c.add, onError: c.addError, onDone: c.close);
    },
    onCancel: () async {
      final s = sub;
      sub = null;
      // The request first: the subscription alone only ends at the next
      // event, which can be minutes away.
      cancel.cancel();
      try {
        await s?.cancel();
      } catch (_) {
        // The cancelled request, or a connection lost as it closed.
      }
    },
  );
  return c.stream;
}

final liveEventsProvider = Provider<LiveEvents>((ref) {
  final dio = ref.watch(dioProvider);
  final live = LiveEvents(
    connect: () => connectEvents(dio),
    poll: (etag) => pollPresence(dio, etag, log: ref.read(apiLogProvider)),
    // `reauth`: a new access token with the device key, then reopen.
    refreshToken: () => ref.read(authProvider.notifier).refresh(),
  );
  ref.onDispose(live.dispose);
  return live;
});

/// Opens the stream while the app is in the foreground and someone is signed
/// in, and closes it otherwise. Wrap the app in it once.
class LiveEventsLifecycle extends ConsumerStatefulWidget {
  const LiveEventsLifecycle({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<LiveEventsLifecycle> createState() =>
      _LiveEventsLifecycleState();
}

class _LiveEventsLifecycleState extends ConsumerState<LiveEventsLifecycle> {
  late final AppLifecycleListener _listener;
  late bool _foreground;

  void _apply() {
    final live = ref.read(liveEventsProvider);
    if (_foreground && ref.read(authProvider) is SignedIn) {
      live.resume();
    } else {
      live.pause();
    }
  }

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    _apply();
    _listener = AppLifecycleListener(
      onStateChange: (s) {
        if (s == AppLifecycleState.resumed) {
          _foreground = true;
        } else if (s == AppLifecycleState.paused ||
            s == AppLifecycleState.hidden ||
            s == AppLifecycleState.detached) {
          _foreground = false;
        } else {
          return;
        }
        _apply();
      },
    );
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authProvider, (_, _) => _apply());
    return widget.child;
  }
}
