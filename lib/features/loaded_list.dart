import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../auth/account_cache.dart';
import '../net/api.dart';
import '../net/retry.dart' show KeepOnceAnswered;

/// The newest page of a list, with the cursor of the one after it.
class Paged<T> extends UnmodifiableListView<T> {
  Paged(super.source, this.next);
  final String? next;
}

/// The cursor that came with [page], or null when it was the last.
String? nextOf(List<Object?> page) => page is Paged ? page.next : null;

/// What the phone has of a list: the newest page and the older ones asked for
/// since, newest first.
@immutable
class Loaded<T> {
  const Loaded({
    this.items = const [],
    this.next,
    this.loading = false,
    this.failed = false,
    this.full = false,
  });

  final List<T> items;

  /// The cursor of the next page; null at the end.
  final String? next;

  /// A page is on its way.
  final bool loading;

  /// The last one didn't come.
  final bool failed;

  /// As many as the phone keeps ([LoadedList.most]).
  final bool full;

  bool get more => next != null && !full;

  Loaded<T> _with({
    List<T>? items,
    String? Function()? next,
    bool loading = false,
    bool failed = false,
  }) => Loaded(
    items: items ?? this.items,
    next: next == null ? this.next : next(),
    loading: loading,
    failed: failed,
    full: full || (items ?? this.items).length >= LoadedList.most,
  );
}

/// A list that grows downwards. Its newest page is a provider of its own
/// ([newest]), which is what a refresh asks for again (a new call, an event, the
/// app back in front); the older pages stay as they are. Kept for the signed-in
/// account only ([AccountCache]).
abstract class LoadedList<T> extends Notifier<Loaded<T>> {
  /// The most of one list on the phone.
  static const most = 500;

  /// Pages in a row that bring nothing to show, before the person is asked.
  static const _pages = 10;

  @protected
  ProviderListenable<AsyncValue<List<T>>> get newest;

  /// The page before [cursor], newest first.
  @protected
  Future<List<T>> older(String cursor);

  /// Asks for the newest page again; done when it is here.
  @protected
  Future<void> askNewest();

  @protected
  String idOf(T item);
  @protected
  DateTime atOf(T item);

  /// The platform counts from the top for this list's pages: one that arrives
  /// between two pages comes twice, and with one deleted another is left out.
  /// So after a refresh the pages are asked for from the top again, once the
  /// person comes to the end; what is on the phone stays meanwhile.
  @protected
  bool get byPosition => false;

  /// Goes up as the list starts over: a page asked for before that is dropped.
  int _turn = 0;
  bool _startOver = false;
  String? _newestNext;

  /// Goes up with each change that a page on its way may not have.
  int _changes = 0;

  /// [byPosition]: the last row before the next page.
  DateTime? _end;

  /// Left out between two pages: deleted at the platform, or another above them
  /// was and they moved up. The second time in a row they are gone.
  final _skipped = <String>{};

  /// Deleted here. A page that was on its way can still have them.
  final _removed = <String>{};

  @override
  Loaded<T> build() {
    ref.listen(newest, (_, page) {
      if (page.isLoading || page.hasError) return;
      if (page.value case final items?) {
        _keepOnce();
        state = _join(state, items);
      }
    });
    // Opened again after a refresh that failed: tried once more.
    ref.onResume(() {
      scheduleMicrotask(() {
        if (!ref.mounted || state.items.isEmpty) return;
        final page = ref.read(newest);
        if (page.hasError && !page.isLoading) {
          askNewest().then((_) {}, onError: (_) {});
        }
      });
    });
    final now = ref.read(newest).value;
    if (now == null) return Loaded<T>();
    _keepOnce();
    return _join(Loaded<T>(), now);
  }

  /// With something in it. Kept from the start, it would keep a failure of a page
  /// that is asked for again each time it opens ([KeepOnceAnswered]).
  void _keepOnce() {
    if (_kept) return;
    _kept = true;
    ref.keepForAccount();
  }

  bool _kept = false;

  Loaded<T> _join(Loaded<T> was, List<T> page) {
    _changes++;
    final next = _newestNext = nextOf(page);
    _end = page.isEmpty ? null : atOf(page.last);
    _skipped.removeAll(page.map(idOf));
    final fresh = [
      for (final x in page)
        if (!_removed.contains(idOf(x))) x,
    ];
    final over = _startOver;
    _startOver = false;
    final kept = over || next == null || page.isEmpty || was.items.isEmpty
        ? <T>[]
        : _below(page, was.items);
    // Not `failed`: the connection is back, and the next page is asked for again.
    if (kept.isEmpty) {
      // The first, all there is, or more news than a page: from the top again.
      // The page after it may be on its way already.
      final same = !over && was.loading && was.next == next;
      if (!same) _turn++;
      return Loaded(
        items: fresh,
        next: next,
        loading: same,
        full: fresh.length >= most,
      );
    }
    return Loaded(
      items: [...fresh, ...kept].take(most).toList(),
      next: byPosition ? next : was.next,
      loading: was.loading,
      full: was.full || fresh.length + kept.length >= most,
    );
  }

  /// Those of [had] that come after [page]. What was newer than its end and isn't
  /// in it has been deleted.
  List<T> _below(List<T> page, List<T> had) {
    final end = atOf(page.last);
    // Between the two there may be some nobody has asked for.
    if (end.isAfter(atOf(had.first))) return [];
    final ids = {for (final x in page) idOf(x)};
    return [
      for (final x in had)
        if (!ids.contains(idOf(x)) && !atOf(x).isAfter(end)) x,
    ];
  }

  /// The next page, unless one is on its way or there is no more.
  Future<void> load() => _loading ??= _load().then((dropped) {
    _loading = null;
    // As the list started over: it may need its next page now.
    if (dropped && ref.mounted) state = state._with(failed: state.failed);
  });
  Future<void>? _loading;

  /// Whether what came was dropped.
  Future<bool> _load() async {
    if (!state.more || ref.read(accessTokenProvider) == null) return false;
    final turn = _turn;
    bool gone() => !ref.mounted || turn != _turn;
    state = state._with(loading: true);
    final asked = <String>[];
    for (var i = 0; i < _pages && state.more; i++) {
      final cursor = state.next!;
      asked.add(cursor);
      final changes = _changes;
      final end = _end;
      final List<T> page;
      try {
        page = await older(cursor);
      } catch (_) {
        if (gone()) return true;
        state = state._with(failed: true);
        return false;
      }
      if (gone()) return true;
      final had = {for (final x in state.items) idOf(x)};
      final changed = changes != _changes;
      final items = _merge(page, changed: changed, end: end);
      final next = byPosition && changed ? _newestNext : nextOf(page);
      _end = page.isEmpty ? null : atOf(page.last);
      // A cursor that the platform doesn't know brings the first page again, and
      // from there it goes on. Not round and round.
      final round =
          asked.where((c) => c == next).length > 1 && changes == _changes;
      state = state._with(
        items: items.take(most).toList(),
        next: () => round ? null : next,
        loading: true,
      );
      if (items.any((x) => !had.contains(idOf(x)))) {
        state = state._with();
        return false;
      }
    }
    // Nothing new in all of those: the person can go on.
    state = state._with(failed: state.more);
    return false;
  }

  /// [page] in its place among those here: at the end, or over what is there. What
  /// lies between its first and its last and isn't in it has been deleted, unless
  /// something has [changed] since the page was asked for. [byPosition], so has
  /// what lies below the last page of all, and what is left out twice between
  /// [end], where the page before it ended, and this one.
  List<T> _merge(List<T> page, {required bool changed, DateTime? end}) {
    final here = {for (final x in state.items) idOf(x): x};
    final rows = <T>[];
    final ids = <String>{};
    for (final x in page) {
      final id = idOf(x);
      final had = here[id];
      // Moved up since, by a newer text.
      if (had != null && atOf(had).isAfter(atOf(x))) continue;
      if (_removed.contains(id) || !ids.add(id)) continue;
      rows.add(changed ? had ?? x : x);
    }
    if (rows.isEmpty) return state.items;
    final first = atOf(rows.first);
    final last = atOf(rows.last);
    final above = <T>[];
    final below = <T>[];
    final between = <T>[];
    final sure = byPosition && !changed;
    final atEnd = sure && nextOf(page) == null;
    if (sure) _skipped.removeAll(ids);
    for (final x in state.items) {
      if (ids.contains(idOf(x))) continue;
      final at = atOf(x);
      if (!at.isBefore(first)) {
        final left = sure && end != null && at.isBefore(end);
        if (left && !_skipped.add(idOf(x))) continue;
        above.add(x);
      } else if (!at.isAfter(last)) {
        if (!atEnd) below.add(x);
      } else if (changed) {
        between.add(x);
      }
    }
    if (between.isNotEmpty) {
      rows
        ..addAll(between)
        ..sort((a, b) => atOf(b).compareTo(atOf(a)));
    }
    return [...above, ...rows, ...below];
  }

  /// Until [wanted] is here, the end is, or a page doesn't come; and no further
  /// back than [since], before which it can't be.
  Future<T?> find(bool Function(T) wanted, {required DateTime since}) async {
    while (true) {
      final hit = state.items.where(wanted).firstOrNull;
      if (hit != null || !state.more) return hit;
      if (state.items.lastOrNull case final last?
          when atOf(last).isBefore(since)) {
        return null;
      }
      if (ref.read(accessTokenProvider) == null) return null;
      await load();
      if (!ref.mounted || state.failed) return null;
    }
  }

  /// A pull down: the newest page alone, once it is here. Without it, what
  /// there is stays.
  Future<void> startOver() async {
    _startOver = true;
    try {
      await askNewest();
    } catch (_) {
      _startOver = false;
    }
  }

  /// [item] has changed here; the platform has it too.
  void put(T item) {
    _changes++;
    state = _keep(state, [
      for (final x in state.items) idOf(x) == idOf(item) ? item : x,
    ]);
  }

  /// Deleted here, and at the platform.
  void remove(String id) {
    _changes++;
    _removed.add(id);
    state = _keep(state, [
      for (final x in state.items)
        if (idOf(x) != id) x,
    ]);
  }

  static Loaded<T> _keep<T>(Loaded<T> s, List<T> items) => Loaded(
    items: items,
    next: s.next,
    loading: s.loading,
    failed: s.failed,
    full: s.full,
  );
}
