import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../auth/account_cache.dart';
import '../../auth/auth.dart';
import '../../calls/numbers.dart';
import '../../net/api.dart';
import '../../shell/list_detail.dart';
import '../../shell/shell_status.dart';
import '../loaded_list.dart';

/// The Recents filters (AppRecents): All, Missed, Voicemail, Mine only.
enum RecentsFilter { all, missed, voicemail, mine }

final recentsFilterProvider =
    NotifierProvider<RecentsFilterNotifier, RecentsFilter>(
      RecentsFilterNotifier.new,
    );

class RecentsFilterNotifier extends Notifier<RecentsFilter> {
  @override
  RecentsFilter build() => RecentsFilter.all;
  void set(RecentsFilter f) => state = f;
}

/// The call the person opened (by `HistoryEntry.id`): its own page on the
/// phone, beside the list from about 680 dp ([listDetailMinWidth];
/// FoldRecents). Kept across
/// fold and unfold.
final pickedRecentProvider = NotifierProvider<PickedNotifier, String?>(
  PickedNotifier.new,
);

/// One page of history for a filter (`GET /history`), newest first. Kept
/// for the signed-in account only ([AccountCache]).
final historyProvider = FutureProvider.autoDispose
    .family<HistoryPage, RecentsFilter>((ref, f) async {
      if (ref.watch(accessTokenProvider) == null) {
        return const HistoryPage(
          items: [],
          counts: Counts(missed: 0, voicemail: 0),
        );
      }
      ref.keepForAccount();
      return _historyPage(ref.watch(appApiProvider), f);
    });

/// The line above Recents when a refresh failed and the list on screen is the
/// last one that came (FU473).
const recentsStaleHint = "Couldn't refresh. Showing your last list.";

/// How long a refresh the app made by itself (after a call, on coming back,
/// after a push: `AutoRefresh`) may go on failing before Recents says
/// [recentsStaleHint].
///
/// 10 seconds: Riverpod tries again 0.2, 0.6, 1.4, 3.0 and 6.2 seconds after
/// the first failure (waits doubling from 200 ms,
/// [ProviderContainer.defaultRetry], which `retryRequest` uses for a lost
/// connection), so a few seconds without
/// signal, in a lift or between Wi-Fi and mobile data, get through on a retry
/// with nothing said. The next try is at 12.6 seconds, so the line is up
/// before it if the list is still out of date. A pull down says it at once:
/// the person asked.
const recentsStaleAfter = Duration(seconds: 10);

/// When Recents says [recentsStaleHint] above one filter's list (FU473; iOS
/// and planning, 24 Dec): the list is out of date, either since a pull down
/// ([pulled]) or for [after] since a refresh failed. One answer that came
/// clears it. Fed every state of the filter's `historyProvider` ([see]).
///
/// A failed request stays failed until an answer comes: Riverpod keeps the
/// error while it tries again, so that never starts the time again.
class RecentsStaleHint {
  RecentsStaleHint({required this.onChange, this.after = recentsStaleAfter});

  /// Called when [out] changes by itself ([after] has passed).
  final void Function() onChange;
  final Duration after;

  Timer? _timer;

  /// A request failed and no answer has come since.
  bool _failing = false;

  /// The person pulled down since the last answer.
  bool _pulled = false;

  /// [_failing] for [after] or longer.
  bool _long = false;

  /// The list is out of date and the person should hear it (the screen
  /// still leaves the line out under the "Can't reach VoicePlatform" banner).
  bool get out => _failing && (_pulled || _long);

  /// The person pulled the list down: a failure says so at once.
  void pulled() => _pulled = true;

  /// The filter's history now. Safe to call on every build.
  void see(AsyncValue<Object?> page) {
    if (page.hasValue && !page.hasError && !page.isLoading) {
      reset();
    } else if (page.hasError && !_failing) {
      _failing = true;
      _timer = Timer(after, () {
        _timer = null;
        _long = true;
        onChange();
      });
    }
  }

  /// Forgets it all, as after an answer (also for another filter).
  void reset() {
    dispose();
    _failing = false;
    _pulled = false;
    _long = false;
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

Future<HistoryPage> _historyPage(
  AppApi api,
  RecentsFilter f, {
  String? before,
}) => api.history.getHistory(
  before: before,
  filter: switch (f) {
    RecentsFilter.missed => HistoryFilter.missed,
    RecentsFilter.voicemail => HistoryFilter.voicemail,
    _ => HistoryFilter.all,
  },
  mine: f == RecentsFilter.mine,
);

/// The calls of a filter on the phone: [historyProvider]'s page and the older
/// ones scrolled to.
final loadedCallsProvider = NotifierProvider.autoDispose
    .family<LoadedCalls, Loaded<HistoryEntry>, RecentsFilter>(LoadedCalls.new);

class LoadedCalls extends LoadedList<HistoryEntry> {
  LoadedCalls(this.filter);
  final RecentsFilter filter;

  @override
  ProviderListenable<AsyncValue<List<HistoryEntry>>> get newest =>
      historyProvider(filter)
          .select((p) => p.whenData((p) => Paged(p.items, p.nextBefore)));

  @override
  Future<List<HistoryEntry>> older(String cursor) async {
    final p = await _historyPage(
      ref.read(appApiProvider),
      filter,
      before: cursor,
    );
    return Paged(p.items, p.nextBefore);
  }

  @override
  Future<void> askNewest() {
    ref.invalidate(historyProvider(filter));
    return ref.read(historyProvider(filter).future);
  }

  @override
  String idOf(HistoryEntry item) => item.id;
  @override
  DateTime atOf(HistoryEntry item) => item.at;
}

/// "Calls with this number" for a call's detail (`GET /history?number=`),
/// newest first. The app keeps only the entries with this number itself
/// too, so a server that doesn't filter yet still gives the right list;
/// if the request fails, the calls Recents has loaded stand in.
final callsWithProvider = FutureProvider.autoDispose
    .family<List<HistoryEntry>, String>((ref, number) async {
      ref.keepForAccount();
      final digits = nationalDigits(number);
      bool same(HistoryEntry h) => nationalDigits(h.number) == digits;
      try {
        if (ref.watch(accessTokenProvider) == null) {
          throw StateError('signed out');
        }
        final api = ref.watch(appApiProvider);
        // A server that doesn't filter yet can have a page with none of them.
        String? before;
        for (var i = 0; ; i++) {
          final page = await api.history.getHistory(
            number: number,
            before: before,
          );
          final next = page.nextBefore;
          final calls = [...page.items.where(same)];
          if (calls.isNotEmpty || next == null || next == before || i == 9) {
            return calls;
          }
          before = next;
        }
      } catch (_) {
        final all = await ref.watch(historyProvider(RecentsFilter.all).future);
        return [...all.items.where(same)];
      }
    });

/// Recents showing missed calls marks them seen up to now (`POST
/// /history/seen`), which clears that part of the tab badge. False when the
/// platform didn't take it.
Future<bool> markHistorySeen(Ref ref) async {
  try {
    await ref
        .read(appApiProvider)
        .history
        .postHistorySeen(
          body: HistorySeenRequestBody(upTo: ref.read(clockProvider)().toUtc()),
        );
    ref.read(liveBadgesProvider.notifier).forget();
    ref.invalidate(meProvider);
    return true;
  } catch (_) {
    // Next time.
    return false;
  }
}

final markHistorySeenProvider = Provider<Future<bool> Function()>(
  (ref) =>
      () => markHistorySeen(ref),
);

/// Recents comes back on the screen because a call ended, not because somebody
/// opened it: the phone may be in a pocket, and the call just missed isn't seen.
class ReturnFromCall {
  bool _due = false;

  void toRecents() => _due = true;

  /// Whether this showing is one, asked once per showing.
  bool take() {
    final due = _due;
    _due = false;
    return due;
  }
}

final returnFromCallProvider = Provider((_) => ReturnFromCall());

/// Voicemail boxes the user may open: Mine and shared ones, with counts.
final voicemailBoxesProvider = FutureProvider.autoDispose<List<VoicemailBox>>((
  ref,
) async {
  if (ref.watch(accessTokenProvider) == null) return const [];
  ref.keepForAccount();
  return ref.watch(appApiProvider).voicemail.getVoicemailBoxes();
});

/// The box picked in the Voicemail filter; null is "All boxes".
final voicemailBoxProvider = NotifierProvider<VoicemailBoxNotifier, String?>(
  VoicemailBoxNotifier.new,
);

class VoicemailBoxNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? id) => state = id;
}

final voicemailMessagesProvider = FutureProvider.autoDispose
    .family<List<VoicemailMessage>, String?>((ref, box) async {
      if (ref.watch(accessTokenProvider) == null) return const [];
      ref.keepForAccount();
      return _voicemailPage(ref.watch(appApiProvider), box);
    });

Future<Paged<VoicemailMessage>> _voicemailPage(
  AppApi api,
  String? box, {
  String? before,
}) async {
  final p = await api.voicemail.getVoicemailMessages(
    boxId: box,
    before: before,
  );
  return Paged(p.items, p.nextBefore);
}

/// A box's messages on the phone: [voicemailMessagesProvider]'s page and the
/// older ones scrolled to.
final loadedVoicemailProvider = NotifierProvider.autoDispose
    .family<LoadedVoicemail, Loaded<VoicemailMessage>, String?>(
      LoadedVoicemail.new,
    );

class LoadedVoicemail extends LoadedList<VoicemailMessage> {
  LoadedVoicemail(this.box);
  final String? box;

  @override
  ProviderListenable<AsyncValue<List<VoicemailMessage>>> get newest =>
      voicemailMessagesProvider(box);

  @override
  bool get byPosition => true;

  @override
  Future<List<VoicemailMessage>> older(String cursor) =>
      _voicemailPage(ref.read(appApiProvider), box, before: cursor);

  @override
  Future<void> askNewest() {
    ref.invalidate(voicemailMessagesProvider(box));
    return ref.read(voicemailMessagesProvider(box).future);
  }

  @override
  String idOf(VoicemailMessage item) => item.id;
  @override
  DateTime atOf(VoicemailMessage item) => item.at;
}

/// The voicemail of an older call, which can be on a page of its own: looked for
/// among all the boxes' messages, as far back as the call. One that was deleted
/// would otherwise be looked for to the very end, after each refresh again.
final callVoicemailProvider = FutureProvider.autoDispose
    .family<VoicemailMessage?, ({String id, DateTime call})>((ref, of) async {
      final sub = ref.listen(loadedVoicemailProvider(null), (_, _) {});
      ref.onDispose(sub.close);
      await ref.read(voicemailMessagesProvider(null).future);
      if (!ref.mounted) return null;
      return ref
          .read(loadedVoicemailProvider(null).notifier)
          .find(
            (m) => m.id == of.id,
            // It is left after the call has begun.
            since: of.call.subtract(const Duration(minutes: 5)),
          );
    });

/// The message open with the player; null opens the newest.
final openVoicemailProvider = NotifierProvider<OpenVoicemailNotifier, String?>(
  OpenVoicemailNotifier.new,
);

class OpenVoicemailNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? id) => state = id;
}

/// Marks Recents and Voicemail out of date: what is on screen is fetched
/// again now, the rest when it is next opened.
void refreshRecents(Ref ref) {
  ref.invalidate(historyProvider);
  ref.invalidate(callsWithProvider);
  ref.invalidate(voicemailBoxesProvider);
  ref.invalidate(voicemailMessagesProvider);
}
