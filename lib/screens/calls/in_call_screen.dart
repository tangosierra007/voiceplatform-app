import 'dart:math' as math;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:vp_linphone/vp_linphone.dart'
    show VpCommand, VpCommandFailure, VpMergeRefusal;

import '../../api/models/caller_id.dart';
import '../../calls/call_actions.dart';
import '../../calls/calls_together.dart';
import '../../calls/directory.dart';
import '../../calls/held_answer.dart';
import '../../calls/me_state.dart';
import '../../calls/numbers.dart';
import '../../engine/engine_provider.dart';
import '../../nav/routes.dart';
import '../../shell/layout.dart';
import '../../theme/app_theme.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_fit_column.dart';
import '../../widgets/vp_icons.dart';
import 'call_details_panel.dart';
import 'call_widgets.dart';

/// AppInCall: the line called, timer, Encrypted and HD tags, the live
/// waveform; Mute, Keypad (DTMF), Speaker (or the route sheet), Hold,
/// Transfer, Add call (Merge with two calls); red hang up. Ink in both themes.
class InCallScreen extends ConsumerStatefulWidget {
  const InCallScreen({
    super.key,
    required this.callId,
    this.afterAnother = false,
  });
  final String callId;

  /// It takes the place of a call that has just ended ([CallTapGuard]).
  final bool afterAnother;

  @override
  ConsumerState<InCallScreen> createState() => _InCallScreenState();
}

class _InCallScreenState extends ConsumerState<InCallScreen> {
  bool _keypad = false;
  String _dtmf = '';

  /// The call this one has been merged with.
  String? _mergedWith;

  /// The engine refuses to merge the same two calls again. The other call's bar
  /// stays after a merge, so a second tap is likely: nothing has failed then.
  Future<void> _merge(CallSnapshot other) async {
    final engine = _engine;
    // Both live already is a merge too, begun from the other call's screen.
    if (_mergedWith == other.id || other.state == CallState.connected) {
      try {
        await engine.merge(other.id, widget.callId);
      } on CallEngineError {
        // As above.
      }
      return;
    }
    // From here: a quick second tap comes before the answer.
    _mergedWith = other.id;
    final merged = await ref
        .read(callNoticeProvider.notifier)
        .guard(
          () => engine.merge(other.id, widget.callId),
          mergeRefused,
          why: mergeRefusedText,
        );
    if (!merged) _mergedWith = null;
  }

  CallEngine get _engine => ref.read(callEngineProvider);

  @override
  Widget build(BuildContext context) {
    // iPhone: answered, and not here or not connected yet.
    final shown = ref.watch(heldAnswerProvider);
    final answered = ref.read(heldAnswerProvider.notifier).of(widget.callId);
    final waits = answered?.id == widget.callId;
    final call = waits
        ? answered!.snapshot
        : ref.watch(callSnapshotProvider(widget.callId)).value ??
              // Its first frame: the stream has nothing yet. Only for one that waited,
              // whose Hang up is on the screen already.
              (ref.read(heldAnswerProvider.notifier).hasWaited(widget.callId)
                  ? _engine.activeCalls
                        .where((c) => c.id == widget.callId)
                        .firstOrNull
                  : null);
    if (call == null) return const CallScaffold(child: SizedBox.expand());
    final calls = ref.watch(activeCallsProvider).value ?? const [];
    final others = [
      for (final c in calls)
        if (c.id != call.id &&
            c.id != answered?.callId &&
            c.state != CallState.ended)
          c,
    ];
    // Answered after this one, which the user has come back to.
    final waiting =
        answered == null && shown?.callId == null && shown?.over == null
        ? shown
        : null;
    final book = ref.watch(callBookProvider);
    final matcher = ref.watch(contactMatcherProvider);
    final local = callerName(call, matcher);

    final audio = ref.watch(audioStateProvider).value;
    final connected = call.state == CallState.connected;
    final held = call.state == CallState.heldByMe;
    final live = connected || held || call.state == CallState.heldByRemote;
    final transfer = book.transfer;
    final isConsult = transfer != null && transfer.$2 == call.id;
    ref.watch(callsTogetherProvider);
    final together = ref.read(callsTogetherProvider.notifier);
    final merged = {for (final c in together.withCall(call.id)) c.id};
    final mergedLarge = merged.isNotEmpty && _large(context);

    final avatar = FittedBox(child: CallAvatar(name: local, size: 96));
    final title = Semantics(
      header: true,
      child: VpWordSafeText(
        // iOS's screen says no more either.
        waits ? 'Incoming call' : callTitle(call, local),
        textAlign: TextAlign.center,
        style: callName,
      ),
    );
    // Hang up stays put above the system bar. On a small phone the gaps and
    // the avatar give way, so every control shows without a scroll; only
    // large text still scrolls.
    final column = CallBody(
      side: 28,
      // Clear of what scrolls: an End that is half out of view must not be a
      // finger's width from the button that ends the call for everybody.
      above: mergedLarge ? 16 : 0,
      pinned: CallTapGuard(
        key: ValueKey(call.id),
        waits: widget.afterAnother,
        child: CallControl(
          label: '',
          semanticLabel: 'Hang up',
          semanticHint: switch (merged.length) {
            0 => null,
            2 => 'Ends the call with both of them',
            final n => 'Ends the call with all $n of them',
          },
          icon: VpIcon.phone,
          rotate: true,
          size: 78,
          iconSize: 30,
          background: VpCallColours.hangUp,
          iconColour: VpCallColours.onControl,
          onPressed: !waits
              ? () => together.hangUp(call.id)
              : answered!.over == null
              ? () => ref.read(heldAnswerProvider.notifier).hangUp(call.id)
              : null,
        ),
      ),
      children: [
        const VpFit.gap(24, least: 8),
        for (final o in others) ...[
          _HeldBar(
            // A caller who leaves must not hand a screen reader's focus, and with it
            // End, to the next one.
            key: ValueKey(o.id),
            call: o,
            matcher: matcher,
            isTransfer: isConsult && o.id == transfer.$1,
            // Only a merge has two live calls.
            isMerged: connected,
            canEnd: merged.contains(o.id),
          ),
          const VpFit.gap(10, least: 6),
        ],
        if (waiting != null) ...[
          _HeldBar(
            key: ValueKey(waiting.id),
            call: waiting.snapshot,
            matcher: matcher,
            isTransfer: false,
            isMerged: false,
            canEnd: false,
            waits: true,
          ),
          const VpFit.gap(10, least: 6),
        ],
        // Both callers and their Ends come first, in view without a scroll and
        // far from Hang up.
        if (mergedLarge) ...[
          title,
          const SizedBox(height: 6),
          _EndOne(
            key: ValueKey(call.id),
            call: call,
            name: callTitle(call, local),
          ),
          const VpFit.gap(16, least: 10),
        ],
        // Not twice: the title says it.
        ExcludeSemantics(
          excluding: waits,
          child: Text(
            waits ? ' ' : _lineCalled(call, book),
            textAlign: TextAlign.center,
            style: callEyebrow(),
          ),
        ),
        // With the keypad open the avatar and the waveform make way, so
        // the keys and Hide keypad fit above Hang up on a phone.
        if (!_keypad) ...[
          const VpFit.gap(10 + 18, least: 8),
          VpFit(
            least: 48,
            most: 96,
            child: merged.isEmpty || mergedLarge
                ? avatar
                // Beside the caller, where it takes no height from the controls.
                : Stack(
                    alignment: Alignment.center,
                    children: [
                      avatar,
                      Align(
                        alignment: Alignment.centerRight,
                        child: _EndOne(
                          key: ValueKey(call.id),
                          call: call,
                          name: callTitle(call, local),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
        if (!mergedLarge) ...[const VpFit.gap(10 + 8, least: 4), title],
        // Room for the caller's number, so that the line under it stays where it is.
        if (waits ? ' ' : callSubtitle(call, local) case final sub?) ...[
          const VpFit.gap(10, least: 2),
          ExcludeSemantics(
            excluding: waits,
            child: Text(sub, style: callText(16, colour: VpCallColours.soft)),
          ),
        ],
        const VpFit.gap(10 + 4, least: 4),
        CallStateSpoken(
          // Kept as the keypad opens and closes, so nothing is said twice.
          key: const ValueKey('state'),
          // Said once for the wait, though the call gets another id in it.
          callId: answered?.id ?? call.id,
          words: answered?.words ?? _spokenState(call.state),
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              if (live && call.connectedAt != null)
                Semantics(
                  label: 'Call time',
                  child: CallTimer(since: call.connectedAt!),
                )
              else
                ExcludeSemantics(
                  child: answered != null
                      ? VpWordSafeText(
                          answered.words,
                          textAlign: TextAlign.center,
                          style: callText(18, weight: FontWeight.w700),
                        )
                      : Text(
                          _stateText(call.state),
                          style: callText(18, weight: FontWeight.w700),
                        ),
                ),
              if (held || call.state == CallState.heldByRemote)
                ExcludeSemantics(
                  child: Text(
                    _spokenState(call.state),
                    style: callText(
                      14,
                      weight: FontWeight.w700,
                      colour: VpCallColours.muted,
                    ),
                  ),
                ),
              if (call.encrypted) const CallTag('ENCRYPTED'),
              if (call.hdAudio) const CallTag('HD'),
            ],
          ),
        ),
        if (!_keypad) ...[
          const VpFit.gap(10 + 6, least: 4),
          if (connected)
            LiveWaveform(muted: call.muted)
          else
            const SizedBox(height: 30),
        ],
        const VpFit.gap(16, least: 4, fill: true),
        if (_keypad)
          ..._dtmfPad(call.id)
        else
          ...vpFitRows(
            gap: const VpFit.gap(22, least: 10),
            _controls(
              call: call,
              others: others,
              audio: audio,
              isConsult: isConsult,
              answered: answered != null,
              onKeypad: connected ? () => setState(() => _keypad = true) : null,
              onCompleteTransfer: isConsult
                  ? () => ref
                        .read(callNoticeProvider.notifier)
                        .guard(
                          () => _engine.transferAttended(
                            transfer.$1,
                            transfer.$2,
                          ),
                          transferRefused,
                        )
                  : null,
            ),
          ),
        const VpFit.gap(26, least: 8),
      ],
    );

    return CallScaffold(
      child: LayoutBuilder(
        builder: (context, box) {
          if (!isWideLayout(context)) return column;
          // FoldInCall: the call stays phone width with its caller's
          // details beside it ([phonePaneSplit]; a call has no rail).
          final split = phonePaneSplit(box.maxWidth);
          if (split == null) {
            return Center(
              child: SizedBox(
                width: math.min(box.maxWidth, phonePaneMaxWidth),
                child: column,
              ),
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: split.phone, child: column),
              Expanded(
                child: CallDetailsPanel(
                  call: call,
                  localName: local,
                  audio: audio,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// An incoming call with no line label: "INCOMING CALL" until it's
  /// answered, then "CONNECTED" (FU44).
  static String _incomingState(CallSnapshot c) =>
      c.connectedAt == null ? 'INCOMING CALL' : 'CONNECTED';

  /// "SALES · 03 5550 1201" for a call to a group; "MAIN · 03 5550 1200" for
  /// an outgoing call, from the caller ID it used.
  String _lineCalled(CallSnapshot c, CallBook book) {
    final info = c.incoming;
    if (c.direction == CallDirection.incoming && info != null) {
      final label = info.calledLabel?.replaceFirst(
        RegExp(r'\s+group$', caseSensitive: false),
        '',
      );
      final number = info.calledNumber == null
          ? null
          : formatAuNumber(info.calledNumber!);
      final line = [
        label,
        number,
      ].whereType<String>().join(' · ').toUpperCase();
      // The platform sends the line called in X-VP-Called (A7); until it
      // does, the header still says what the call is, never blank.
      return line.isEmpty ? _incomingState(c) : line;
    }
    if (c.direction == CallDirection.incoming) return _incomingState(c);
    // Outgoing: the caller ID the platform presented (X-VP-Caller-Applied,
    // follow-up 51), never the one asked for: a choice it refused shows the
    // number it really used. Until it says (dialling, or a platform that
    // doesn't send it), nothing about the caller ID: "CALLING", then
    // "CONNECTED" once answered, as an incoming call's header does (an
    // internal call carries no caller ID at all; follow-up 63).
    final applied = c.callerApplied;
    if (applied == null) return c.connectedAt == null ? 'CALLING' : 'CONNECTED';
    if (applied == 'withheld') return 'NUMBER WITHHELD';
    final known = [
      book.callerIds[c.id],
      ...(ref.watch(callerIdsProvider).value ?? const <CallerId>[]),
    ].whereType<CallerId>().where((id) => id.value == applied).firstOrNull;
    final name = (known?.label ?? '')
        .replaceAll(RegExp(r'[\d\s+]+$'), '')
        .trim();
    return [
      if (name.isNotEmpty) name,
      formatAuNumber(applied),
    ].join(' · ').toUpperCase();
  }

  static String _stateText(CallState s) => switch (s) {
    CallState.dialling => 'Calling',
    CallState.ringing => 'Ringing',
    CallState.transferring => 'Transferring',
    CallState.ended => 'Call ended',
    _ => '',
  };

  /// What a screen reader says for a state: also the ones with no word on
  /// the screen but the timer.
  static String _spokenState(CallState s) => switch (s) {
    CallState.connected => 'Connected',
    CallState.heldByMe => 'On hold',
    CallState.heldByRemote => 'Held by them',
    _ => _stateText(s),
  };

  List<Widget> _controls({
    required CallSnapshot call,
    required List<CallSnapshot> others,
    required AudioState? audio,
    required bool isConsult,
    required bool answered,
    required VoidCallback? onKeypad,
    required VoidCallback? onCompleteTransfer,
  }) {
    final engine = ref.read(callEngineProvider);
    final notice = ref.read(callNoticeProvider.notifier);
    final connected = call.state == CallState.connected;
    final held = call.state == CallState.heldByMe;
    final route = audio?.route ?? AudioRoute.earpiece;
    final routes =
        audio?.available ?? const {AudioRoute.earpiece, AudioRoute.speaker};
    final speakerOn = route == AudioRoute.speaker;
    final simpleRoutes = routes.difference({
      AudioRoute.earpiece,
      AudioRoute.speaker,
    }).isEmpty;

    return [
      CallControl(
        label: 'Mute',
        icon: VpIcon.micOff,
        on: call.muted,
        onPressed: connected || held
            ? () => notice.guard(
                () => engine.setMuted(!call.muted),
                call.muted
                    ? "Couldn't unmute. They may not hear you."
                    : "Couldn't mute. They may still hear you.",
              )
            : null,
      ),
      CallControl(label: 'Keypad', icon: VpIcon.keypad, onPressed: onKeypad),
      CallControl(
        // With a headset or a car it opens the list, and says where the call plays.
        label: simpleRoutes ? 'Speaker' : audioRouteName(route),
        icon: VpIcon.speaker,
        on: speakerOn,
        semanticLabel: simpleRoutes ? null : 'Audio: ${audioRouteName(route)}',
        // One route (an iPad has no earpiece): nothing to change to.
        onPressed: routes.length == 1 || answered
            ? null
            : () => simpleRoutes
                  ? notice.guard(
                      () => engine.setAudioRoute(
                        speakerOn ? AudioRoute.earpiece : AudioRoute.speaker,
                      ),
                      _routeRefused,
                    )
                  : showAudioRouteSheet(context, ref, routes, route),
      ),
      CallControl(
        label: 'Hold',
        icon: VpIcon.hold,
        on: held,
        onPressed: connected
            ? () => ref.read(callsTogetherProvider.notifier).hold(call.id)
            : held
            ? () => notice.guard(() => engine.resume(call.id), resumeRefused)
            : null,
      ),
      if (isConsult)
        CallControl(
          label: 'Complete transfer',
          icon: VpIcon.transfer,
          onPressed: onCompleteTransfer,
        )
      else
        CallControl(
          label: 'Transfer',
          icon: VpIcon.transfer,
          onPressed: connected || held
              ? () => context.push(Routes.transfer(call.id))
              : null,
        ),
      if (others.isNotEmpty && !isConsult)
        CallControl(
          label: 'Merge',
          icon: VpIcon.plus,
          onPressed: connected ? () => _merge(others.first) : null,
        )
      else
        CallControl(
          label: 'Add call',
          icon: VpIcon.plus,
          onPressed: connected && others.isEmpty
              ? () => context.go('${Routes.keypad}?add=1')
              : null,
        ),
    ];
  }

  /// A refused key is said. Not when the call is connected: whatever refused it
  /// has passed, and the user can only press on. The engine queues the keys, so
  /// a key pressed soon after another isn't refused (`EngineTones`).
  Future<void> _sendKey(String callId, String key) async {
    try {
      await _engine.sendDtmf(callId, key);
    } on CallEngineError catch (e) {
      if (!mounted) return;
      final up = _engine.activeCalls.any(
        (c) => c.id == callId && c.state == CallState.connected,
      );
      if (e is InvalidState && up) return;
      ref.read(callNoticeProvider.notifier).say(_keyRefused);
    }
  }

  /// The in-call keypad: digits go out as DTMF (RFC 4733) as they are
  /// pressed.
  List<Widget> _dtmfPad(String callId) => [
    // One line, smaller as it grows: every tone sent stays readable.
    ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 30),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          _dtmf,
          maxLines: 1,
          style: callText(24, weight: FontWeight.w600, height: 30 / 24),
        ),
      ),
    ),
    const VpFit.gap(8, least: 2),
    ...vpFitRows(gap: const VpFit.gap(12, least: 4), least: 50, most: 64, [
      for (final k in const [
        ...['1', '2', '3', '4', '5', '6'],
        ...['7', '8', '9', '*', '0', '#'],
      ])
        _DtmfKey(
          digit: k,
          onPressed: () {
            setState(() => _dtmf += k);
            _sendKey(callId, k);
          },
        ),
    ]),
    TextButton(
      onPressed: () => setState(() => _keypad = false),
      style: TextButton.styleFrom(foregroundColor: VpCallColours.text),
      child: const Text('Hide keypad'),
    ),
  ];
}

/// What [CallNotice] says when hold, resume, a merge, a transfer or a new route
/// is refused.
const holdRefused = "Couldn't put the call on hold.";
const resumeRefused = "Couldn't take the call off hold.";
const mergeRefused = "Couldn't merge the calls. Try again.";
const mergeSameNumber =
    "Calls with the same number can't be merged. Your calls are still up.";
const mergeHiddenNumber =
    "Calls with hidden numbers can't be merged. Your calls are still up.";
const transferRefused =
    "The transfer didn't go through. The caller is still on hold.";
const transferNotYet =
    "The transfer hasn't gone through yet. The caller is still on hold.";
const _routeRefused = "Couldn't change where the call plays.";
const _keyRefused = "Couldn't send that key.";

/// Why a merge was refused, from the engine's [reason]. Trying again helps only
/// when it isn't one of [VpMergeRefusal]'s.
String mergeRefusedText(String? reason) => switch (reason) {
  VpMergeRefusal.sameNumber => mergeSameNumber,
  VpMergeRefusal.hiddenNumber => mergeHiddenNumber,
  _ => mergeRefused,
};

/// What to say about a command that was accepted and then failed, with [calls]
/// up now and the call [onScreen] (null on a tab). Null when it no longer
/// matters: its call has ended, or has been put right since.
String? lateFailureText(
  VpCommandFailure f,
  List<CallSnapshot> calls, {
  String? onScreen,
}) {
  final call = calls.where((c) => c.id == f.callId).firstOrNull;
  if (call == null) return null;
  final held = call.state == CallState.heldByMe;
  // The call left on hold for this one: "the call" would mean the wrong one.
  final other = onScreen != null && onScreen != call.id;
  return switch (f.command) {
    VpCommand.hold when held => null,
    VpCommand.hold =>
      other ? "Couldn't put the other call on hold." : holdRefused,
    VpCommand.resume when !held => null,
    VpCommand.resume =>
      other ? "Couldn't take the other call off hold." : resumeRefused,
    VpCommand.transfer =>
      held ? transferRefused : "The transfer didn't go through.",
    VpCommand.merge => calls.length < 2 ? null : mergeRefusedText(f.reason),
  };
}

/// Where the call plays, in words.
String audioRouteName(AudioRoute r) => switch (r) {
  AudioRoute.earpiece => 'Phone',
  AudioRoute.speaker => 'Speaker',
  AudioRoute.bluetooth => 'Bluetooth',
  AudioRoute.wiredHeadset => 'Headset',
  AudioRoute.car => 'Car',
};

/// With Bluetooth, a headset or a car: pick where the call plays.
Future<void> showAudioRouteSheet(
  BuildContext context,
  WidgetRef ref,
  Set<AudioRoute> routes,
  AudioRoute current,
) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final r in AudioRoute.values)
            if (routes.contains(r))
              ListTile(
                title: VpWordSafeText(
                  audioRouteName(r),
                  style: const TextStyle(),
                ),
                trailing: r == current ? const Icon(Icons.check) : null,
                selected: r == current,
                onTap: () {
                  ref
                      .read(callNoticeProvider.notifier)
                      .guard(
                        () => ref.read(callEngineProvider).setAudioRoute(r),
                        _routeRefused,
                      );
                  Navigator.of(context).pop();
                },
              ),
        ],
      ),
    ),
  ),
);

/// Text too large for an End beside something else.
bool _large(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(10) > 13;

/// The other call: on hold, with a tap to swap to it. Merged, both are connected,
/// and a tap only shows it, as it does a live call from the screen of the one on
/// hold.
class _HeldBar extends ConsumerWidget {
  const _HeldBar({
    super.key,
    required this.call,
    required this.matcher,
    required this.isTransfer,
    required this.isMerged,
    required this.canEnd,
    this.waits = false,
  });
  final CallSnapshot call;
  final ContactMatcher matcher;
  final bool isTransfer;

  /// iPhone: answered, and not here yet ([HeldAnswer]).
  final bool waits;

  /// With the call on the screen, if this one is live.
  final bool isMerged;

  /// Merged with the call on the screen: it can be ended by itself.
  final bool canEnd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = waits
        ? 'Incoming call'
        : callTitle(call, callerName(call, matcher));

    final live = call.state == CallState.connected;
    final calling =
        call.state == CallState.dialling || call.state == CallState.ringing;
    final text = waits
        ? '$name · connecting'
        : isTransfer && !live
        ? '$name · on hold, to transfer'
        : live
        ? isMerged
              ? '$name · on this call'
              : '$name · connected'
        : calling
        ? '$name · calling'
        : '$name · on hold';
    final action = live || waits ? 'Show' : 'Swap';
    // Large text with an End: the name has the bar to itself, on two lines if
    // it needs them, and how the call stands is under it.
    final stacked = (canEnd || waits) && _large(context);
    final bar = Semantics(
      button: true,
      label: '$text. $action${live || waits ? '' : ' to'} this call',
      excludeSemantics: true,
      onTap: () => _swap(context, ref),
      child: Material(
        color: VpCallColours.control,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _swap(context, ref),
          child: Container(
            // 48 px to touch on both phones; larger text makes it higher.
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: stacked
                ? _stacked(context, name, text.substring(name.length), action)
                : Row(
                    children: [
                      VpSvgIcon(
                        live || calling || waits ? VpIcon.phone : VpIcon.hold,
                        size: 18,
                        colour: VpCallColours.muted,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          text,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: callText(13, colour: VpCallColours.muted),
                        ),
                      ),
                      Text(
                        action,
                        style: callText(
                          13,
                          weight: FontWeight.w700,
                          colour: VpCallColours.wave,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
    if (!canEnd) return bar;
    // Large text: beside the name it would leave nothing of it.
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          bar,
          const SizedBox(height: 6),
          _EndOne(call: call, name: name),
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: bar),
        const SizedBox(width: 8),
        _EndOne(call: call, name: name),
      ],
    );
  }

  /// [state] as it follows the name on one line: " · on this call".
  Widget _stacked(
    BuildContext context,
    String name,
    String state,
    String action,
  ) {
    // As headings: at twice its size a name is easy to read, and the other
    // caller and both Ends still fit on a small phone.
    final scaler = vpHeadScaler(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        VpWordSafeText(
          name,
          maxLines: 2,
          style: callText(13, weight: FontWeight.w700),
        ),
        Wrap(
          spacing: 12,
          children: [
            Text(
              state.replaceFirst(' · ', ''),
              textScaler: scaler,
              style: callText(13, colour: VpCallColours.muted),
            ),
            Text(
              action,
              textScaler: scaler,
              style: callText(
                13,
                weight: FontWeight.w700,
                colour: VpCallColours.wave,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _swap(BuildContext context, WidgetRef ref) async {
    // There is no call yet to put this one on hold for.
    if (waits) return context.go(Routes.inCall(call.id));
    // Holding one of two merged calls holds both (IOS-33).
    if (call.state == CallState.connected) {
      return backToCall(context, ref, call.id);
    }
    final engine = ref.read(callEngineProvider);
    // It has just ended: nothing to put this one on hold for.
    if (!engine.activeCalls.any((c) => c.id == call.id)) return;
    final swapped = await ref.read(callNoticeProvider.notifier).guard(() async {
      for (final c in engine.activeCalls) {
        if (c.id != call.id && c.state == CallState.connected) {
          await engine.hold(c.id);
        }
      }
      if (call.state == CallState.heldByMe) await engine.resume(call.id);
    }, "Couldn't swap calls. Try again.");
    if (swapped && context.mounted) backToCall(context, ref, call.id);
  }
}

/// The small End beside each caller of a merged call.
class _EndOne extends ConsumerWidget {
  const _EndOne({super.key, required this.call, required this.name});
  final CallSnapshot call;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void end() => ref.read(callsTogetherProvider.notifier).endOne(call.id);
    return Semantics(
      button: true,
      label: 'End call with $name',
      excludeSemantics: true,
      onTap: end,
      child: Material(
        color: VpCallColours.hangUp,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: end,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 56),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                'End',
                // As the words on every button.
                textScaler: vpHeadScaler(context),
                style: callText(
                  13,
                  weight: FontWeight.w700,
                  colour: VpCallColours.onControl,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Round, as high as its row and no wider.
class _DtmfKey extends StatelessWidget {
  const _DtmfKey({required this.digit, required this.onPressed});
  final String digit;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: switch (digit) {
      '*' => 'Star',
      '#' => 'Hash',
      _ => digit,
    },
    excludeSemantics: true,
    onTap: onPressed,
    child: Material(
      color: VpCallColours.control,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: AspectRatio(
          aspectRatio: 1,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(digit, style: callText(26, weight: FontWeight.w600)),
            ),
          ),
        ),
      ),
    ),
  );
}
