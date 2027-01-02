import 'dart:async';
import 'dart:math' as math;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpCommand, VpCommandFailure;

import '../../calls/call_actions.dart';
import '../../calls/directory.dart';
import '../../calls/numbers.dart';
import '../../emergency/emergency.dart';
import '../../engine/engine_provider.dart';
import '../../nav/routes.dart' show topLocation, transferringCall;
import '../../net/api.dart';
import '../../net/live_events.dart';
import '../../theme/app_theme.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_fit_column.dart';
import '../../widgets/vp_icons.dart';
import 'call_widgets.dart';
import 'in_call_screen.dart'
    show holdRefused, resumeRefused, transferNotYet, transferRefused;

/// AppTransfer: the caller waits on hold; pick a colleague (team and live
/// presence) or a desk (spec 31 step 4, G14: an extension with no user, such
/// as Reception, with its live presence), then "Talk to `<name>` first"
/// (attended) or "Send now" (blind).
class TransferScreen extends ConsumerStatefulWidget {
  const TransferScreen({super.key, required this.callId});
  final String callId;

  @override
  ConsumerState<TransferScreen> createState() => _TransferScreenState();
}

/// A picked colleague or desk: the extension the call goes to, and the name
/// the "Talk to … first" button uses (a colleague's first name, a desk's
/// whole name).
typedef _Pick = ({String extension, String talkName});

class _TransferScreenState extends ConsumerState<TransferScreen> {
  final _query = TextEditingController();
  _Pick? _picked;

  /// A typed extension or number picked instead of a colleague
  /// ([typedTransferTarget]).
  String? _typed;

  /// Send now was tapped, and the call is still here: the button shows it, so a
  /// tap that landed can be told from one that didn't.
  bool _sending = false;

  /// Why the call is still here, until something else is picked or tried. The
  /// notice over the page has gone after a few seconds.
  String? _problem;
  Timer? _giveUp;
  late final StreamSubscription<VpCommandFailure> _failures;

  /// The iPhone's engine says within 10 seconds that a transfer failed
  /// (`EngineCalls.answerWait`). Android's says nothing.
  static const _sendLimit = Duration(seconds: 12);

  /// Where the call goes: the colleague's or desk's extension, or what was
  /// typed.
  String? get _target => _picked?.extension ?? _typed;
  late final LiveEvents _live = ref.read(liveEventsProvider);

  @override
  void initState() {
    super.initState();
    // The caller waits on hold while you choose, as the artboard shows.
    final c = _call();
    if (c?.state == CallState.connected) {
      ref
          .read(callNoticeProvider.notifier)
          .guard(
            () => ref.read(callEngineProvider).hold(widget.callId),
            holdRefused,
          );
    }
    // Presence polling (the stream's fallback) runs while Transfer is open.
    _live.presenceVisible = true;
    // CallFlow says it. This only gives the button back.
    _failures = ref.read(commandFailuresProvider).listen((f) {
      if (f.command == VpCommand.transfer && f.callId == widget.callId) {
        _notSent(transferRefused);
      }
    });
  }

  @override
  void dispose() {
    _live.presenceVisible = false;
    _giveUp?.cancel();
    _failures.cancel();
    _query.dispose();
    super.dispose();
  }

  CallSnapshot? _call() => ref
      .read(callEngineProvider)
      .activeCalls
      .where((c) => c.id == widget.callId)
      .firstOrNull;

  Future<void> _cancel() async {
    final router = GoRouter.of(context);
    final c = _call();
    if (c?.state == CallState.heldByMe) {
      // Refused: back to the call all the same, where Hold can be tried.
      await ref
          .read(callNoticeProvider.notifier)
          .guard(
            () => ref.read(callEngineProvider).resume(widget.callId),
            resumeRefused,
          );
    }
    // Not once the call has ended meanwhile, or another has taken the screen.
    final top = topLocation(router.routerDelegate.currentConfiguration);
    if (transferringCall(top) == widget.callId) router.pop();
  }

  void _notSent(String? problem) {
    _giveUp?.cancel();
    if (!mounted) return;
    setState(() {
      _sending = false;
      _problem = problem;
    });
  }

  Future<void> _sendNow() async {
    final target = _target;
    if (target == null || _sending) return;
    // Emergency numbers, however written, go to the phone's dialler, never
    // through a transfer (isEmergencyNumber, the one rule).
    if (isEmergencyNumber(target)) {
      await showEmergencySheet(context, target);
      return;
    }
    if (refusedByTestBuild(context, ref.read, target)) return;
    final notice = ref.read(callNoticeProvider.notifier);
    setState(() {
      _sending = true;
      _problem = null;
    });
    // The page closes with the call. Still here by then, nothing came of it.
    _giveUp = Timer(_sendLimit, () {
      _notSent(transferNotYet);
      notice.say(transferNotYet);
    });
    try {
      await ref.read(callEngineProvider).transferBlind(widget.callId, target);
    } on EmergencyNumberUseDialler {
      _notSent(null);
      if (mounted) await showEmergencySheet(context, target);
    } on CallEngineError {
      if (!mounted) return;
      _notSent(transferRefused);
      notice.say(transferRefused);
    }
  }

  Future<void> _talkFirst() async {
    final target = _target;
    if (target == null) return;
    // The colleague's call takes the place of this page before it is out.
    final book = ref.read(callBookProvider.notifier);
    final engine = ref.read(callEngineProvider);
    final callId = widget.callId;
    // startCall opens the phone's dialler for an emergency number, however
    // written, and returns null: never a consult call.
    final consult = await startCall(context, ref, target);
    if (consult == null) return;
    // Not when one of the two has ended while the second was going out: there is
    // nothing to complete, and the call left is one like any other.
    final up = {for (final c in engine.activeCalls) c.id};
    if (up.containsAll([callId, consult])) book.startTransfer(callId, consult);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final outer = Theme.of(context);
    final call = ref.watch(callSnapshotProvider(widget.callId)).value;
    final colleagues = ref.watch(colleaguesProvider).value ?? const [];
    final presence = ref.watch(presenceProvider);
    final matcher = ref.watch(contactMatcherProvider);
    final local = call == null ? null : callerName(call, matcher);
    final caller = call == null ? '' : callTitle(call, local);
    final first = caller.split(' ').first;
    final q = _query.text.trim().toLowerCase();
    final shown = [
      for (final col in colleagues)
        if (q.isEmpty ||
            col.name.toLowerCase().contains(q) ||
            col.extensionValue.contains(q) ||
            (col.mobile != null &&
                nationalDigits(col.mobile!).contains(nationalDigits(q))))
          col,
    ];
    // Desks after the colleagues, in the reply's order, as Contacts lists
    // them. The platform leaves out a desk an admin switched out of the apps
    // (66-c), so only what the reply lists is shown, whatever presence says.
    final desks =
        ref.watch(colleagueDirectoryProvider).value?.desks ?? const [];
    final shownDesks = [
      for (final d in desks)
        if (q.isEmpty ||
            d.name.toLowerCase().contains(q) ||
            d.extensionValue.contains(q))
          d,
    ];
    final typed = typedTransferTarget(
      _query.text,
      colleagues,
      deskExtensions: [for (final d in desks) d.extensionValue],
    );

    return CallScaffold(
      pinned: false,
      child: Column(
        children: [
          SizedBox(
            height: 56,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: call?.connectedAt == null
                  ? Text(
                      '$caller · on hold',
                      style: callText(13, colour: VpCallColours.muted),
                    )
                  : FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$caller · ',
                            style: callText(13, colour: VpCallColours.muted),
                          ),
                          CallTimer(
                            since: call!.connectedAt!,
                            style: callText(13, colour: VpCallColours.muted),
                          ),
                          Text(
                            ' · on hold',
                            style: callText(13, colour: VpCallColours.muted),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
          Expanded(
            child: Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: c.canvas,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
              ),
              child: Theme(
                // The sheet follows the app's theme; only the strip above is ink.
                data: outer,
                child: Builder(
                  builder: (context) => _sheet(
                    context,
                    first,
                    shown,
                    shownDesks,
                    typed,
                    presence,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sheet(
    BuildContext context,
    String first,
    List<Colleague> shown,
    List<Desk> shownDesks,
    String? typed,
    Map<String, PresenceEntry> presence,
  ) {
    final c = context.vp;
    // "Talk to Mia first" (the artboard), "Talk to Reception first" (a
    // desk); a typed target by its number or extension: "Talk to 101 first",
    // "Talk to 0491 570 737 first".
    final talkTo =
        _picked?.talkName ?? (_typed == null ? null : formatAuNumber(_typed!));
    final talk = VpButton(
      label: talkTo == null ? 'Talk first' : 'Talk to $talkTo first',
      kind: VpButtonKind.outline,
      large: false,
      height: VpSize.controlHeight,
      onPressed: _target == null || _sending ? null : _talkFirst,
    );
    final send = VpButton(
      label: _sending ? 'Sending' : 'Send now',
      busy: _sending,
      large: false,
      height: VpSize.controlHeight,
      onPressed: _target == null ? null : _sendNow,
    );
    // Between the search and the buttons the list takes the room left, and
    // keeps enough to pick from: with the keyboard up at large text the whole
    // sheet scrolls instead.
    return VpFitPage(
      children: [
        Container(
          width: 40,
          height: 5,
          margin: const EdgeInsets.fromLTRB(0, 10, 0, 6),
          decoration: BoxDecoration(
            color: c.borderStrong,
            borderRadius: BorderRadius.circular(9),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: VpWordSafeText(
                    'Transfer $first to',
                    style: vpTitle(context, size: 20, line: 26),
                  ),
                ),
              ),
              Semantics(
                button: true,
                label: 'Cancel',
                excludeSemantics: true,
                onTap: _cancel,
                child: InkWell(
                  onTap: _cancel,
                  child: Padding(
                    // A 48 px tap target around the link.
                    padding: const EdgeInsets.symmetric(
                      vertical: 14,
                      horizontal: 6,
                    ),
                    child: Text(
                      'Cancel',
                      style: VpType.body.copyWith(
                        fontSize: 14,
                        color: c.brandText,
                        fontWeight: FontWeight.w700,
                        fontVariations: const [FontVariation('wght', 700)],
                        decoration: TextDecoration.underline,
                        decorationColor: c.brandText,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
          child: TextField(
            controller: _query,
            onChanged: (text) => setState(() {
              // A typed target stays picked only while it is still typed.
              if (_typed != null &&
                  _typed != typedTransferTarget(text, const [])) {
                _typed = null;
              }
            }),
            style: VpType.body.copyWith(color: c.text),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Name, extension or number',
              hintStyle: VpType.body.copyWith(color: c.textMuted),
              prefixIcon: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: VpSvgIcon(VpIcon.search, size: 18, colour: c.textMuted),
              ),
              prefixIconConstraints: const BoxConstraints(
                minWidth: 38,
                minHeight: 36,
              ),
              filled: true,
              fillColor: c.surface,
              // 48 px to touch (the artboard's field is 36).
              constraints: const BoxConstraints(minHeight: 48),
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(VpRadius.md),
                borderSide: BorderSide(color: c.borderStrong),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(VpRadius.md),
                borderSide: BorderSide(color: c.focus, width: 2),
              ),
              semanticCounterText: 'Search',
            ),
          ),
        ),
        VpFit(
          least: 120,
          most: 120,
          fill: true,
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              // An extension with no user, or an outside number: no
              // colleague to pick, so the typed target is offered itself.
              if (typed != null)
                _TypedRow(
                  target: typed,
                  picked: _typed == typed,
                  onTap: () => setState(() {
                    _picked = null;
                    _typed = typed;
                    _problem = null;
                  }),
                ),
              for (final col in shown)
                _ColleagueRow(
                  colleague: col,
                  presence:
                      presence[col.extensionValue]?.presence ??
                      col.presence.presence,
                  picked: _picked?.extension == col.extensionValue,
                  onTap: () => setState(() {
                    _typed = null;
                    _picked = (
                      extension: col.extensionValue,
                      talkName: col.name.split(' ').first,
                    );
                    _problem = null;
                  }),
                ),
              for (final d in shownDesks)
                _TargetRow(
                  name: d.name,
                  sub: [
                    d.extensionValue,
                    'Desk',
                    presenceText(
                      presence[d.extensionValue]?.presence ??
                          d.presence.presence,
                    ),
                  ].join(' · '),
                  presence:
                      presence[d.extensionValue]?.presence ??
                      d.presence.presence,
                  picked: _picked?.extension == d.extensionValue,
                  onTap: () => setState(() {
                    _typed = null;
                    _picked = (extension: d.extensionValue, talkName: d.name);
                    _problem = null;
                  }),
                ),
            ],
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: c.surface,
            border: Border(top: BorderSide(color: c.border)),
          ),
          padding: EdgeInsets.fromLTRB(
            20,
            14,
            20,
            4 + math.max(26, MediaQuery.viewPaddingOf(context).bottom),
          ),
          child: Column(
            children: [
              // Side by side as drawn; one above the other at large text,
              // where a name would break in half a screen.
              if (MediaQuery.textScalerOf(context).scale(10) <= 13)
                Row(
                  children: [
                    Expanded(child: talk),
                    const SizedBox(width: 10),
                    Expanded(child: send),
                  ],
                )
              else ...[
                talk,
                const SizedBox(height: 10),
                send,
              ],
              const SizedBox(height: 10),
              Text(
                _problem ?? 'Talk first lets you introduce the call before handing over.',
                textAlign: TextAlign.center,
                style: _problem == null
                    ? vpMuted(context, size: 12, line: 18)
                    : VpType.small.copyWith(
                        color: c.statusBad,
                        fontWeight: FontWeight.w700,
                        fontVariations: const [FontVariation('wght', 700)],
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The search as a transfer target when no colleague matches it: an
/// extension with no user ("101": the directory lists users with
/// extensions) or a phone number, as dial digits ("+" kept); null for
/// anything else. Emergency numbers come through too: sending one opens
/// the phone's dialler, never a transfer. A desk's extension
/// ([deskExtensions]) is someone too: the desk's own row is offered, not a
/// typed one.
String? typedTransferTarget(
  String query,
  List<Colleague> colleagues, {
  Iterable<String> deskExtensions = const [],
}) {
  final raw = query.trim();
  if (!RegExp(r'^\+?[\d\s().-]+$').hasMatch(raw)) return null;
  final national = nationalDigits(raw);
  if (national.length < 3 || national.length > 15) return null;
  final someone =
      colleagues.any(
        (c) =>
            c.extensionValue == national ||
            (c.mobile != null && nationalDigits(c.mobile!) == national),
      ) ||
      deskExtensions.contains(national);
  return someone ? null : dialDigits(raw);
}

/// "Transfer to 101", "Transfer to 0491 570 737": the typed target.
class _TypedRow extends StatelessWidget {
  const _TypedRow({
    required this.target,
    required this.picked,
    required this.onTap,
  });
  final String target;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final title = 'Transfer to ${formatAuNumber(target)}';
    return Semantics(
      button: true,
      selected: picked,
      label: title,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: picked ? c.brandTint : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.border)),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.surfaceRaised,
                    shape: BoxShape.circle,
                  ),
                  child: VpSvgIcon(VpIcon.phone, size: 18, colour: c.text),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: VpType.bodyStrong.copyWith(color: c.text),
                  ),
                ),
                if (picked)
                  VpSvgIcon(VpIcon.check, size: 20, colour: c.brandText),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A colleague: extension, team and status under the name.
class _ColleagueRow extends StatelessWidget {
  const _ColleagueRow({
    required this.colleague,
    required this.presence,
    required this.picked,
    required this.onTap,
  });
  final Colleague colleague;
  final Presence presence;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final team = colleague.team ?? colleague.role;
    return _TargetRow(
      name: colleague.name,
      sub: [
        colleague.extensionValue,
        team,
        presenceText(presence),
      ].whereType<String>().join(' · '),
      presence: presence,
      picked: picked,
      onTap: onTap,
    );
  }
}

/// One pickable row, a colleague's or a desk's: avatar with the presence
/// dot, the name, and the line under it ("210 · Desk · Available" for a
/// desk).
class _TargetRow extends StatelessWidget {
  const _TargetRow({
    required this.name,
    required this.sub,
    required this.presence,
    required this.picked,
    required this.onTap,
  });
  final String name;
  final String sub;
  final Presence presence;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    return Semantics(
      button: true,
      selected: picked,
      label: '$name, $sub',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: picked ? c.brandTint : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.border)),
            ),
            child: Row(
              children: [
                PresenceAvatar(name: name, presence: presence),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: VpType.bodyStrong.copyWith(color: c.text),
                      ),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: VpType.caption.copyWith(
                          color: c.textMuted,
                          fontWeight: FontWeight.w500,
                          fontVariations: const [FontVariation('wght', 500)],
                        ),
                      ),
                    ],
                  ),
                ),
                if (picked)
                  VpSvgIcon(VpIcon.check, size: 20, colour: c.brandText),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A 40 px avatar with the presence dot: green free (status-ok), orange on a
/// call (brand), red do not disturb (status-bad), grey away or offline
/// (border-strong). Nearest tokens to the artboard's dot colours.
class PresenceAvatar extends StatelessWidget {
  const PresenceAvatar({super.key, required this.name, required this.presence});
  final String name;
  final Presence presence;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final dot = switch (presenceLook(presence)) {
      PresenceLook.free => c.statusOk,
      PresenceLook.onCall => c.brand,
      PresenceLook.dnd => c.statusBad,
      PresenceLook.away => c.borderStrong,
    };
    return SizedBox(
      width: 40,
      height: 40,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c.surfaceRaised,
              shape: BoxShape.circle,
            ),
            child: Text(
              initialsOf(name),
              textScaler: TextScaler.noScaling,
              style: VpType.body.copyWith(
                fontSize: 14,
                height: 1,
                fontWeight: FontWeight.w800,
                fontVariations: const [FontVariation('wght', 800)],
                color: c.text,
              ),
            ),
          ),
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: dot,
                shape: BoxShape.circle,
                border: Border.all(color: c.canvas, width: 2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
