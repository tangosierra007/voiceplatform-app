import 'dart:async';
import 'dart:math' show Random;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth.dart';
import '../calls/numbers.dart';
import '../engine/engine_provider.dart';
import '../net/api.dart';
import '../net/live_events.dart';
import '../shell/shell_status.dart';
import 'messages/messages_data.dart';
import 'recents/recents_data.dart';

/// What a cause can make out of date.
enum RefreshPart {
  /// History, the voicemail boxes and their messages.
  recents,

  /// The conversations and their texts.
  messages,

  /// The tab badges, from `GET /me`.
  badges,
}

/// Fetches Recents, voicemail, Messages and their badges again when a call
/// ends, when the app comes back to the front, when a `badges` event changes
/// a count, when the event stream is back after it was lost, and after a push.
/// The app watches it once.
///
/// It only marks lists out of date. Riverpod fetches the ones on screen; one
/// on another tab, under a call or under another page waits until it is
/// opened (its listeners are paused, or gone). A list keeps its last answer
/// while the next one loads.
///
/// Back after a lost stream is spread out and limited ([AutoRefresh.spread],
/// [AutoRefresh.rest]): when the platform restarts, every phone is back in the
/// same second.
final autoRefreshProvider = Provider<AutoRefresh>(AutoRefresh.new);

/// How long this phone waits to refresh once the stream is back.
final refreshSpreadProvider = Provider<Duration Function()>((_) {
  final random = Random();
  return () =>
      Duration(milliseconds: random.nextInt(AutoRefresh.spread.inMilliseconds));
});

class AutoRefresh {
  AutoRefresh(this._ref) {
    final state = WidgetsBinding.instance.lifecycleState;
    _away = state != null && _isAway(state);
    // Started and not yet shown (`detached`): coming up isn't coming back.
    _shown = state != AppLifecycleState.detached;
    final lifecycle = AppLifecycleListener(onStateChange: _onLifecycle);
    final calls = _ref.watch(callEngineProvider).calls.listen(_onCall);
    final back = _ref
        .watch(liveEventsProvider)
        .back
        .listen((_) => _onStreamBack());
    _ref
      ..onDispose(lifecycle.dispose)
      ..onDispose(calls.cancel)
      ..onDispose(back.cancel)
      ..onDispose(_clear)
      ..listen(liveBadgesProvider, (_, b) => _onBadges(b))
      ..listen(accessTokenProvider, (_, t) => _onToken(t))
      ..listen(authProvider, (_, s) {
        if (s is! SignedIn) _forget();
      })
      // Weak: told of answers, never the reason for a request.
      ..listen(meProvider, weak: true, (_, me) => _onMe(me))
      ..listen(historyProvider(RecentsFilter.all), weak: true, (_, page) {
        if (_answered(page)) _history = page.value;
      });
  }

  final Ref _ref;

  /// Causes this close together become one refresh, at the end of it. It
  /// also gives the platform time to write the record of a finished call.
  static const settle = Duration(seconds: 2);

  /// The platform writes a call's record after the call, in its own time,
  /// and nothing says when it's there (a `badges` event comes only when a
  /// count changes, which an answered call doesn't do). A call still missing
  /// from Recents this long after the refresh is looked for once more.
  static const lookAgain = Duration(seconds: 5);

  /// After the stream is back, phones refresh spread over this long.
  static const spread = Duration(seconds: 10);

  /// And not again for this long, on a network that comes and goes. What is lost
  /// meanwhile is fetched at the end of it.
  static const rest = Duration(minutes: 1);

  final _parts = <RefreshPart>{};
  Timer? _spread;
  Timer? _rest;
  bool _lostAgain = false;
  Timer? _window;
  Timer? _again;
  late bool _away;
  late bool _shown;

  /// The refresh waiting is only for coming back to the front.
  bool _onlyBack = false;

  /// The last call that ended and hasn't been looked for twice, and the
  /// history that was on the phone then.
  CallSnapshot? _ended;
  Set<String>? _before;
  HistoryPage? _history;

  /// The badge counts last shown.
  ({int recents, int messages})? _counts;

  /// `GET /me` has been asked for new badges, and the event it replaces.
  bool _askedMe = false;
  Badges? _replaces;

  static bool _isAway(AppLifecycleState s) =>
      s == AppLifecycleState.hidden ||
      s == AppLifecycleState.paused ||
      s == AppLifecycleState.detached;

  static bool _answered(AsyncValue<Object?> v) =>
      v.hasValue && !v.isLoading && !v.hasError;

  /// Something made [parts] out of date. Nothing is fetched in the
  /// background: coming back to the front fetches everything.
  void ask(Set<RefreshPart> parts) => _ask(parts);

  void _ask(Set<RefreshPart> parts, {bool back = false}) {
    if (_away || _ref.read(authProvider) is! SignedIn) return;
    _onlyBack = back && (_window == null || _onlyBack);
    _parts.addAll(parts);
    _window ??= Timer(settle, _refresh);
  }

  void _onStreamBack() {
    if (_away || _spread != null) return;
    if (_rest != null) {
      _lostAgain = true;
      return;
    }
    _spread = Timer(_ref.read(refreshSpreadProvider)(), () {
      _spread = null;
      _ask(RefreshPart.values.toSet());
      _rest = Timer(rest, () {
        _rest = null;
        if (!_lostAgain) return;
        _lostAgain = false;
        _onStreamBack();
      });
    });
  }

  void _refresh() {
    _window = null;
    final parts = {..._parts};
    _parts.clear();
    if (parts.length == RefreshPart.values.length) {
      // Everything: the stream's own has nothing left to do.
      _spread?.cancel();
      _spread = null;
    }
    if (parts.contains(RefreshPart.recents)) refreshRecents(_ref);
    if (parts.contains(RefreshPart.messages)) refreshThreads(_ref);
    if (parts.contains(RefreshPart.badges)) _askMe();
    if (_ended != null) _again ??= Timer(lookAgain, _lookAgain);
  }

  void _askMe() {
    _expectMe();
    _ref.invalidate(meProvider);
  }

  void _expectMe() {
    _askedMe = true;
    _replaces = _ref.read(liveBadgesProvider);
  }

  void _onLifecycle(AppLifecycleState s) {
    if (_isAway(s)) {
      _away = true;
      _clear();
    } else if (s == AppLifecycleState.resumed && _away) {
      _away = false;
      if (!_shown) {
        _shown = true;
        return;
      }
      // `/me` failing is asked again at once (`meRetryOnResumeProvider`).
      final meFailed = _ref.read(shellStatusProvider).meFailed;
      _ask({
        RefreshPart.recents,
        RefreshPart.messages,
        if (!meFailed) RefreshPart.badges,
      }, back: _ended == null);
    }
  }

  void _onCall(CallSnapshot c) {
    if (c.state != CallState.ended) return;
    _again?.cancel();
    _again = null;
    _ended = c;
    _before = _history == null ? null : {for (final h in _history!.items) h.id};
    _ask(RefreshPart.values.toSet());
  }

  void _lookAgain() {
    _again = null;
    final call = _ended;
    if (call == null) return;
    _ended = null;
    if (_recorded(call)) return;
    final missed =
        call.direction == CallDirection.incoming && call.connectedAt == null;
    _parts.addAll({RefreshPart.recents, if (missed) RefreshPart.badges});
    // With another refresh about to run, that one does it.
    if (_window == null) _refresh();
  }

  /// Whether the history fetched since [call] ended has it. Not sure counts
  /// as no: the cost is one request.
  bool _recorded(CallSnapshot call) {
    final before = _before;
    if (before == null) return false;
    final number = nationalDigits(call.remoteNumber);
    return (_history?.items ?? const <HistoryEntry>[]).any(
      (h) => !before.contains(h.id) && nationalDigits(h.number) == number,
    );
  }

  void _onBadges(Badges? b) {
    if (b == null) return;
    final was = _counts;
    final now = (recents: b.recents ?? 0, messages: b.messages ?? 0);
    _counts = now;
    // The first counts of all come with the first lists.
    if (was == null) return;
    final parts = {
      if (now.recents != was.recents) RefreshPart.recents,
      if (now.messages != was.messages) RefreshPart.messages,
    };
    // The event carries the badges themselves.
    if (parts.isNotEmpty) _ask(parts);
  }

  void _onMe(AsyncValue<Me?> me) {
    if (me.isLoading) return;
    final asked = _askedMe;
    _askedMe = false;
    if (!_answered(me)) return;
    final live = _ref.read(liveBadgesProvider);
    // Only now the answer is here, so the old count never shows meanwhile;
    // and not if a newer event came while it was on its way.
    final replace = asked && live != null && identical(live, _replaces);
    if (replace) _ref.read(liveBadgesProvider.notifier).forget();
    final b = me.value?.badges;
    if (b != null && (live == null || replace)) {
      _counts = (recents: b.recents ?? 0, messages: b.messages ?? 0);
    }
  }

  /// A new access token fetches every list again by itself. Coming back
  /// after more than a few minutes brings one, so it isn't done twice.
  void _onToken(String? token) {
    if (token == null) return;
    if (_spread != null && _window == null) {
      _spread!.cancel();
      _spread = null;
      return _expectMe();
    }
    if (_window == null || !_onlyBack) return;
    _clear();
    _expectMe();
  }

  void _clear() {
    _window?.cancel();
    _window = null;
    _again?.cancel();
    _again = null;
    _spread?.cancel();
    _spread = null;
    _rest?.cancel();
    _rest = null;
    _lostAgain = false;
    _parts.clear();
  }

  void _forget() {
    _clear();
    _ended = null;
    _before = null;
    _history = null;
    _counts = null;
    _askedMe = false;
    _replaces = null;
  }
}
