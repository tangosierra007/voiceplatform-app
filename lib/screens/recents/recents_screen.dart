import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../auth/auth.dart';
import '../../calls/directory.dart';
import '../../emergency/emergency.dart';
import '../../engine/engine_provider.dart';
import '../../features/recents/recents_data.dart';
import '../../features/recents/recents_format.dart';
import '../../features/recents/voicemail_actions.dart';
import '../../net/api.dart';
import '../../shell/shell_status.dart';
import '../../theme/app_theme.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_fit_column.dart';
import '../../widgets/vp_icons.dart';
import '../../widgets/vp_list.dart';
import '../../widgets/vp_long_list.dart';
import '../../widgets/vp_wide.dart';
import '../../shell/list_detail.dart';
import '../../shell/edge_swipe_back.dart';
import '../../shell/layout.dart';
import 'recent_detail.dart';
import 'voicemail_view.dart';

/// AppRecents: the call history with All, Missed, Voicemail and Mine only;
/// Voicemail shows the boxes and the player in place (AppVoicemail).
class RecentsScreen extends ConsumerStatefulWidget {
  const RecentsScreen({super.key});

  static const greetingPath = '/recents/greeting';

  @override
  ConsumerState<RecentsScreen> createState() => _RecentsScreenState();
}

class _RecentsScreenState extends ConsumerState<RecentsScreen> {
  late final VoicemailPlayerNotifier _player;

  /// On the screen: the tabs keep this page when another is opened.
  bool _shows = false;

  /// Somebody has opened it or picked a filter, and no call has rung since: the
  /// missed calls listed are seen.
  bool _opened = false;

  /// The lists on the phone when they were last marked seen: kept from before,
  /// they go on counting them.
  final _marked = Set<HistoryPage>.identity();
  late final StreamSubscription<CallSnapshot> _calls;

  /// The list and a call side by side.
  bool _split = false;

  @override
  void initState() {
    super.initState();
    _player = ref.read(voicemailPlayerProvider.notifier);
    // The phone may ring in a pocket: a call missed then isn't seen.
    _calls = ref.read(callEngineProvider).calls.listen((c) {
      if (c.state == CallState.incoming) _opened = false;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Folded with a call beside the list that nobody picked: its voicemail goes
    // from the screen with it.
    final wide = isListDetailLayout(context);
    if (_split && !wide && ref.read(pickedRecentProvider) == null) {
      _stopUnlessListed();
    }
    _split = wide;
    final shows = TickerMode.valuesOf(context).enabled;
    if (shows == _shows) return;
    _shows = shows;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (shows) {
        if (ref.read(returnFromCallProvider).take()) return;
        _opened = true;
        _markSeen();
      } else {
        _opened = false;
        // Left over from a call that was gone before its screen could show.
        ref.read(returnFromCallProvider).take();
        // Not for a call, which only pauses it.
        if (ref.read(callEngineProvider).activeCalls.isNotEmpty) return;
        unawaited(_player.stop().catchError((_) {}));
      }
    });
  }

  /// Missed calls on the screen clear their part of the badge. Not from
  /// Voicemail, Mine only or a call's own page, which don't list them.
  void _markSeen() {
    if (!mounted || !_opened) return;
    final filter = ref.read(recentsFilterProvider);
    if (filter != RecentsFilter.all && filter != RecentsFilter.missed) return;
    final picked = ref.read(pickedRecentProvider);
    if (picked != null &&
        !isListDetailLayout(context) &&
        _find(picked, filter) != null) {
      return;
    }
    final page = ref.read(historyProvider(filter));
    final list = page.value;
    if (page.isLoading || page.hasError || list == null) return;
    if (list.counts.missed == 0 || _marked.contains(list)) return;
    _marked.clear();
    for (final f in [RecentsFilter.all, RecentsFilter.missed]) {
      if (!ref.read(historyProvider(f).exists)) continue;
      if (ref.read(historyProvider(f)).value case final kept?) {
        _marked.add(kept);
      }
    }
    unawaited(
      ref.read(markHistorySeenProvider)().then((taken) {
        if (taken) return;
        _marked.clear();
        _opened = false;
      }),
    );
  }

  @override
  void dispose() {
    unawaited(_calls.cancel());
    unawaited(_player.stop().catchError((_) {}));
    _list?.dispose();
    super.dispose();
  }

  /// The list's place, kept across fold and unfold: the phone's list and
  /// the one beside the detail are different lists, so each new one starts
  /// where the last one was.
  double _listOffset = 0;
  ScrollController? _list;
  bool? _listWide;

  ScrollController _listController({required bool wide}) {
    if (_list == null || _listWide != wide) {
      final old = _list;
      final next = ScrollController(initialScrollOffset: _listOffset);
      next.addListener(() {
        if (next.hasClients) _listOffset = next.offset;
      });
      _list = next;
      _listWide = wide;
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    }
    return _list!;
  }

  HistoryEntry? _find(String id, RecentsFilter filter) {
    for (final f in {filter, RecentsFilter.all}) {
      final hit = ref
          .read(loadedCallsProvider(f))
          .items
          .where((h) => h.id == id)
          .firstOrNull;
      if (hit != null) return hit;
    }
    return null;
  }

  void _pick(String? id) {
    // The call's voicemail goes from the screen with it.
    _stopUnlessListed();
    ref.read(pickedRecentProvider.notifier).pick(id);
  }

  /// Under Voicemail the list has the player itself.
  void _stopUnlessListed() {
    if (ref.read(recentsFilterProvider) == RecentsFilter.voicemail) return;
    unawaited(Future(_player.stop).catchError((_) {}));
  }

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(recentsFilterProvider);
    ref.watch(loadedCallsProvider(filter));
    ref.watch(loadedCallsProvider(RecentsFilter.all));
    final picked = ref.watch(pickedRecentProvider);
    final entry = picked == null ? null : _find(picked, filter);
    if (_opened) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _markSeen());
    }
    if (isListDetailLayout(context)) return _wide(context, filter, entry);
    if (entry != null) {
      // The call's own page on the phone; Back returns to the list.
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _pick(null);
        },
        child: EdgeSwipeBack(
          onBack: () => _pick(null),
          behind: (context) => _phone(context, filter),
          child: SafeArea(
            bottom: false,
            child: RecentDetail(
              key: ValueKey(entry.id),
              entry: entry,
              onBack: () => _pick(null),
            ),
          ),
        ),
      );
    }
    return _phone(context, filter);
  }

  Widget _seg(RecentsFilter filter, {required bool wide}) {
    final counts = ref.watch(historyProvider(RecentsFilter.all)).value?.counts;
    String withCount(String label, int? n) =>
        n == null || n == 0 ? label : '$label $n';
    return VpSeg<RecentsFilter>(
      label: 'Show',
      options: [
        (RecentsFilter.all, 'All'),
        (RecentsFilter.missed, withCount('Missed', counts?.missed)),
        (
          RecentsFilter.voicemail,
          withCount(
            'Voicemail',
            counts == null
                ? null
                : withPending(
                    counts.voicemail,
                    ref
                        .watch(voicemailPendingProvider)
                        .total(VoicemailCount.history),
                  ),
          ),
        ),
        // "Mine only" in both layouts (TJ, 2 Nov; FoldRecents' "Mine" is
        // corrected).
        (RecentsFilter.mine, 'Mine only'),
      ],
      value: filter,
      onChanged: (f) {
        if (f != RecentsFilter.voicemail) {
          unawaited(_player.stop());
        }
        _opened = true;
        ref.read(recentsFilterProvider.notifier).set(f);
      },
    );
  }

  Widget? _greeting(BuildContext context, RecentsFilter filter) =>
      filter == RecentsFilter.voicemail
      // No larger than the title beside it grows.
      ? MediaQuery.withClampedTextScaling(
          maxScaleFactor: 2,
          child: VpLink(
            'Greeting',
            onTap: () => context.push(RecentsScreen.greetingPath),
          ),
        )
      : null;

  /// The call shown unasked beside the list, and the filter it came from. A
  /// new call arriving by itself doesn't take its place.
  (RecentsFilter, String)? _unasked;

  /// FoldRecents: the calls (360 dp) and the one picked beside them; until
  /// the person picks one, the newest in the list.
  Widget _wide(
    BuildContext context,
    RecentsFilter filter,
    HistoryEntry? picked,
  ) {
    final kept = _unasked;
    final first =
        (kept != null && kept.$1 == filter ? _find(kept.$2, filter) : null) ??
        ref.watch(loadedCallsProvider(filter)).items.firstOrNull ??
        ref.watch(loadedCallsProvider(RecentsFilter.all)).items.firstOrNull;
    if (first != null) _unasked = (filter, first.id);
    final shown = picked ?? first;
    return SafeArea(
      bottom: false,
      child: ListDetailLayout(
        list: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            WideListHeader(
              title: 'Recents',
              trailing: _greeting(context, filter),
              children: [_seg(filter, wide: true)],
            ),
            Expanded(
              child: filter == RecentsFilter.voicemail
                  ? const VoicemailView()
                  : _HistoryList(
                      filter: filter,
                      controller: _listController(wide: true),
                      wide: true,
                      shownId: shown?.id,
                      onPick: (id) => id == shown?.id
                          // Beside the list already: its voicemail plays on.
                          ? ref.read(pickedRecentProvider.notifier).pick(id)
                          : _pick(id),
                    ),
            ),
          ],
        ),
        detail: shown == null
            ? const SizedBox.shrink()
            : RecentDetail(key: ValueKey(shown.id), entry: shown, wide: true),
      ),
    );
  }

  Widget _phone(BuildContext context, RecentsFilter filter) => SafeArea(
    bottom: false,
    child: VpFitPage.list(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VpPageTitle(
                'Recents',
                // The same height with or without the link, so the filters
                // don't move between All and Voicemail.
                trailing:
                    _greeting(context, filter) ?? const SizedBox(height: 48),
              ),
              const SizedBox(height: 12),
              _seg(filter, wide: false),
            ],
          ),
        ),
        VpFit.list(
          child: filter == RecentsFilter.voicemail
              ? const VoicemailView()
              : _HistoryList(
                  filter: filter,
                  controller: _listController(wide: false),
                ),
        ),
      ],
    ),
  );
}

class _HistoryList extends ConsumerStatefulWidget {
  const _HistoryList({
    required this.filter,
    required this.controller,
    this.wide = false,
    this.shownId,
    this.onPick,
  });
  final RecentsFilter filter;
  final ScrollController controller;

  /// FoldRecents' compact rows; a tap shows the call beside the list.
  final bool wide;
  final String? shownId;
  final ValueChanged<String>? onPick;

  @override
  ConsumerState<_HistoryList> createState() => _HistoryListState();
}

class _HistoryListState extends ConsumerState<_HistoryList> {
  // FU473: when the list says it is the last one. Only this screen's state:
  // it needs an answer for the filter to show, and an answer clears it, so
  // nothing outlives an account (keepForAccount drops the old answers).
  late final _stale = RecentsStaleHint(
    onChange: () {
      if (mounted) setState(() {});
    },
  );

  @override
  void didUpdateWidget(_HistoryList old) {
    super.didUpdateWidget(old);
    if (old.filter != widget.filter) _stale.reset();
  }

  @override
  void dispose() {
    _stale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filter = widget.filter;
    final wide = widget.wide;
    final page = ref.watch(historyProvider(filter));
    final matcher = ref.watch(contactMatcherProvider);
    final now = ref.watch(clockProvider)();
    // The "Can't reach VoicePlatform" banner (AppShell's, on every tab but an
    // offline Keypad, or its clock version) already says the app can't connect.
    final banner =
        ref.watch(wrongClockProvider) ||
        ref.watch(shellStatusProvider.select((s) => s.meFailed));
    // B994: signed in from the stored session but with no access token yet (a
    // cold start, until the refresh works): the empty page is no answer from
    // the platform, so Recents never says "No calls yet." then. Under that
    // banner (the refresh failed) it says it didn't load; before it (the
    // refresh still trying on a slow network) it shows nothing.
    final token = ref.watch(accessTokenProvider);
    final noToken =
        ref.watch(authProvider.select((s) => s is SignedIn)) && token == null;
    final noAnswer = banner && noToken;
    _stale.see(page);
    final loaded = ref.watch(loadedCallsProvider(filter));
    final list = ref.read(loadedCallsProvider(filter).notifier);
    final items = page.hasValue ? loaded.items : null;
    Future<void> refresh() {
      _stale.pulled();
      // No access token: `GET /me` refreshes the session, and the list loads
      // once a token comes.
      if (ref.read(accessTokenProvider) == null) ref.invalidate(meProvider);
      return list.startOver();
    }

    return RefreshIndicator(
      onRefresh: refresh,
      child: VpLongList(
        controller: widget.controller,
        what: 'calls',
        more: loaded.more,
        failed: loaded.failed,
        full: loaded.full,
        onMore: list.load,
        header: [
          // FU473: the list is out of date and the calls below are the last
          // that came. After a refresh by itself only once it has been so for
          // a while (recentsStaleAfter), so a blip isn't read out.
          if (items != null && _stale.out && !banner)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                child: Text(
                  recentsStaleHint,
                  style: VpType.caption.copyWith(color: context.vp.textMuted),
                ),
              ),
            ),
          if ((items == null && page.hasError) ||
              (noAnswer && items != null && items.isEmpty))
            const VpEmpty("Recents didn't load. Pull down to try again.")
          // No answer yet: the token or the page is still coming (the page
          // kept meanwhile may be the empty one for no token), so no words.
          else if (items == null ||
              (items.isEmpty && (noToken || page.isLoading)))
            const SizedBox.shrink()
          else if (items.isEmpty)
            VpEmpty(switch (filter) {
              RecentsFilter.missed => 'No missed calls.',
              RecentsFilter.mine => 'No calls to or from you yet.',
              _ => 'No calls yet.',
            }),
        ],
        count: items?.length ?? 0,
        idOf: (i) => items![i].id,
        row: (context, i) {
          final h = items![i];
          return wide
              ? _WideHistoryRow(
                  entry: h,
                  title: historyTitle(h, matcher),
                  when: recentsWhen(h.at, now),
                  selected: h.id == widget.shownId,
                  onTap: () => widget.onPick?.call(h.id),
                )
              : _HistoryRow(
                  entry: h,
                  title: historyTitle(h, matcher),
                  when: recentsWhen(h.at, now),
                );
        },
      ),
    );
  }
}

class _HistoryRow extends ConsumerWidget {
  const _HistoryRow({
    required this.entry,
    required this.title,
    required this.when,
  });
  final HistoryEntry entry;
  final String title;
  final String when;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final missed = historyIsMissed(entry);
    final private = isPrivateNumber(entry.number);
    final sub = historySubtitle(entry);
    final (icon, iconColour) = switch (entry) {
      _ when missed => (VpIcon.missedCall, c.statusBad),
      HistoryEntry(outcome: HistoryEntryOutcome.answeredElsewhere) => (
        VpIcon.transfer,
        c.textDisabled,
      ),
      HistoryEntry(direction: HistoryEntryDirection.outgoing) => (
        VpIcon.outgoingCall,
        c.textMuted,
      ),
      _ => (VpIcon.incomingCall, c.textMuted),
    };
    return Semantics(
      container: true,
      child: Material(
        color: Colors.transparent,
        child: Container(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  button: !private,
                  label: private
                      ? '$title, $sub, $when'
                      : 'Call back $title, $sub, $when',
                  excludeSemantics: true,
                  onTap: private ? null : () => _callBack(context, ref),
                  child: InkWell(
                    // Tapping a row calls back; Private has no number to call.
                    onTap: private ? null : () => _callBack(context, ref),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 0, 12),
                      child: Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: c.surfaceRaised,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            alignment: Alignment.center,
                            child: VpSvgIcon(
                              icon,
                              size: 18,
                              colour: iconColour,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: VpRowText(
                              title: title,
                              subtitle: sub,
                              titleColour: missed ? c.statusBad : null,
                              when: when,
                            ),
                          ),
                          if (!vpLargestText(context)) ...[
                            const SizedBox(width: 12),
                            Text(
                              when,
                              style: VpType.caption.copyWith(
                                color: c.textMuted,
                                fontWeight: FontWeight.w500,
                                fontVariations: const [
                                  FontVariation('wght', 500),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Semantics(
                button: true,
                label: 'Details for $title',
                excludeSemantics: true,
                onTap: () => _details(context, ref),
                child: InkWell(
                  onTap: () => _details(context, ref),
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: Center(
                      child: VpSvgIcon(
                        VpIcon.info,
                        size: 18,
                        colour: c.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _callBack(BuildContext context, WidgetRef ref) =>
      dialNumber(context, ref, entry.number);

  /// Opens the call's own page (RecentDetail); unfolded, it shows beside
  /// the list.
  void _details(BuildContext context, WidgetRef ref) =>
      ref.read(pickedRecentProvider.notifier).pick(entry.id);
}

/// FoldRecents' `.lrow`: a 34 px icon tile, the caller (in the alert colour
/// when missed), what happened, the time. A tap shows it beside the list;
/// Call back is in the detail.
class _WideHistoryRow extends StatelessWidget {
  const _WideHistoryRow({
    required this.entry,
    required this.title,
    required this.when,
    required this.selected,
    required this.onTap,
  });
  final HistoryEntry entry;
  final String title;
  final String when;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final missed = historyIsMissed(entry);
    final sub = historySubtitle(entry);
    final (icon, iconColour) = switch (entry) {
      _ when missed => (VpIcon.missedCall, c.statusBad),
      HistoryEntry(outcome: HistoryEntryOutcome.answeredElsewhere) => (
        VpIcon.transfer,
        c.textMuted,
      ),
      HistoryEntry(direction: HistoryEntryDirection.outgoing) => (
        VpIcon.outgoingCall,
        c.textMuted,
      ),
      _ => (VpIcon.incomingCall, c.textMuted),
    };
    // Large text in the narrow list (280 dp at 680): the time goes under
    // the caller, and each line may take two, so the name still reads.
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    final lines = large ? 2 : 1;
    return WideListRow(
      selected: selected,
      onTap: onTap,
      semanticLabel: '$title, $sub, $when. Details',
      children: [
        Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.surfaceRaised,
            borderRadius: BorderRadius.circular(10),
          ),
          child: VpSvgIcon(icon, size: 18, colour: iconColour),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: lines,
                overflow: TextOverflow.ellipsis,
                style: VpType.body.copyWith(
                  fontSize: 15,
                  height: 22 / 15,
                  fontWeight: FontWeight.w700,
                  fontVariations: const [FontVariation('wght', 700)],
                  color: missed ? c.statusBad : c.text,
                ),
              ),
              Text(
                sub,
                maxLines: lines,
                overflow: TextOverflow.ellipsis,
                style: VpType.caption.copyWith(color: c.textMuted),
              ),
              if (large)
                Text(
                  when,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: VpType.caption.copyWith(color: c.textMuted),
                ),
            ],
          ),
        ),
        if (!large)
          Text(when, style: VpType.caption.copyWith(color: c.textMuted)),
      ],
    );
  }
}
