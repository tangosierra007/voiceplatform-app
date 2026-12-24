import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/account_cache.dart';
import '../../auth/auth.dart';
import '../../calls/numbers.dart';
import '../../net/api.dart';
import '../../shell/list_detail.dart';
import '../../shell/shell_status.dart';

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
      final api = ref.watch(appApiProvider);
      return api.history.getHistory(
        filter: switch (f) {
          RecentsFilter.missed => HistoryFilter.missed,
          RecentsFilter.voicemail => HistoryFilter.voicemail,
          _ => HistoryFilter.all,
        },
        mine: f == RecentsFilter.mine,
      );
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
        final page = await ref
            .watch(appApiProvider)
            .history
            .getHistory(number: number);
        return [...page.items.where(same)];
      } catch (_) {
        final all = await ref.watch(historyProvider(RecentsFilter.all).future);
        return [...all.items.where(same)];
      }
    });

/// Opening Recents marks the missed calls seen up to now (`POST
/// /history/seen`), which clears that part of the tab badge.
Future<void> markHistorySeen(Ref ref) async {
  try {
    await ref
        .read(appApiProvider)
        .history
        .postHistorySeen(
          body: HistorySeenRequestBody(upTo: ref.read(clockProvider)().toUtc()),
        );
    ref.read(liveBadgesProvider.notifier).forget();
    ref.invalidate(meProvider);
  } catch (_) {
    // Next time.
  }
}

final markHistorySeenProvider = Provider<Future<void> Function()>(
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
      final page = await ref
          .watch(appApiProvider)
          .voicemail
          .getVoicemailMessages(boxId: box);
      return page.items;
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
