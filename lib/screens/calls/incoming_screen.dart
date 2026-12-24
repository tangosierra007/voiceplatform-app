import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/auth.dart';
import '../../calls/call_actions.dart';
import '../../calls/directory.dart';
import '../../calls/numbers.dart';
import '../../engine/engine_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_fit_column.dart';
import '../../widgets/vp_icons.dart';
import 'call_widgets.dart';
import 'microphone_sheet.dart';

/// What [CallNotice] says when one of the three buttons is refused.
const answerRefused = "Couldn't answer. Try again.";
const _notRefused = "Couldn't decline the call. Try again.";
const _notSent = "Couldn't send the call to voicemail. Try again.";

/// The taps the engine has taken, or not answered yet: by call and by what a
/// refusal would say, and when.
final _tapsProvider = Provider<Map<(String, String), DateTime>>((ref) => {});

/// How long a call may take to stop ringing once the engine has taken the tap.
const _slowest = Duration(seconds: 5);

/// Runs [action] for [callId], and says [refusal] if the call still rings a
/// moment later. Not for the second half of a double tap, which is refused as
/// well: the first goes through, however long the phone takes over it.
Future<void> _whileRinging(
  ProviderRead read,
  String callId,
  Future<void> Function() action,
  String refusal,
) async {
  final engine = read(callEngineProvider);
  final notice = read(callNoticeProvider.notifier);
  final taps = read(_tapsProvider);
  final now = read(clockProvider);
  final tap = (callId, refusal);
  bool isTaken() =>
      taps[tap] != null && now().difference(taps[tap]!) < _slowest;
  final isFirst = !isTaken();
  if (isFirst) taps[tap] = now();
  try {
    await action();
  } on CallEngineError catch (e) {
    if (isFirst) taps.remove(tap);
    if (e is MicrophoneDenied) rethrow;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final rings = engine.activeCalls.any(
      (c) => c.id == callId && c.state == CallState.incoming,
    );
    if (rings && !isTaken()) notice.say(refusal);
  }
}

/// AppIncoming: which number or group was called, who else is ringing, the
/// repeat-caller pill and "Last answered by", then Decline, To voicemail and
/// Answer. Ink in both themes. A phone contact's name shows on the device
/// only (APP12).
class IncomingScreen extends ConsumerWidget {
  const IncomingScreen({
    super.key,
    required this.callId,
    this.afterAnother = false,
  });
  final String callId;

  /// It takes the place of a call that has just ended ([CallTapGuard]).
  final bool afterAnother;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final call = ref.watch(callSnapshotProvider(callId)).value;
    if (call == null) return const CallScaffold(child: SizedBox.expand());
    final engine = ref.read(callEngineProvider);
    Future<void> ask(Future<void> Function(String) action, String refusal) =>
        _whileRinging(ref.read, callId, () => action(callId), refusal);
    final local = callerName(call, ref.watch(contactMatcherProvider));

    final info = call.incoming;
    final now = ref.read(clockProvider)();
    final label = info?.calledLabel;
    final shortLabel = label?.replaceFirst(
      RegExp(r'\s+group$', caseSensitive: false),
      '',
    );

    String? calledLine() {
      final parts = <String>[];
      if (info?.calledNumber != null) {
        parts.add(
          'Called ${formatAuNumber(info!.calledNumber!)}${shortLabel == null ? '' : ' $shortLabel'}.',
        );
      } else if (shortLabel != null) {
        parts.add('Called $shortLabel.');
      }
      final also = info?.alsoRinging ?? const [];
      if (also.isNotEmpty) parts.add('Also ringing ${_list(also)}.');
      return parts.isEmpty ? null : parts.join(' ');
    }

    final called = calledLine();
    final repeat = info?.repeatCount;
    final lastBy = info?.lastAnsweredBy;
    final lastAt = info?.lastAnsweredAt;

    return CallScaffold(
      // Decline, To voicemail and Answer stay put above the system bar; the
      // rest scrolls when it must (large text, a small phone).
      child: CallBody(
        side: 28,
        gap: 40,
        pinned: CallTapGuard(
          key: ValueKey(callId),
          waits:
              afterAnother ||
              ref.read(callEngineProvider).activeCalls.length > 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.start,
              // Each control may narrow (its label shrinks) on a small phone
              // at large text, rather than run off the side.
              children: [
                Flexible(
                  child: CallControl(
                    label: 'Decline',
                    icon: VpIcon.phone,
                    rotate: true,
                    iconSize: 30,
                    background: VpCallColours.hangUp,
                    iconColour: VpCallColours.onControl,
                    onPressed: () => ask(engine.decline, _notRefused),
                  ),
                ),
                Flexible(
                  child: CallControl(
                    label: 'To voicemail',
                    icon: VpIcon.voicemail,
                    iconSize: 28,
                    onPressed: () => ask(engine.toVoicemail, _notSent),
                  ),
                ),
                Flexible(
                  child: CallControl(
                    label: 'Answer',
                    icon: VpIcon.phone,
                    iconSize: 30,
                    background: VpCallColours.answer,
                    iconColour: VpCallColours.onControl,
                    onPressed: () => _answer(context, ref),
                  ),
                ),
              ],
            ),
          ),
        ),
        // At their least, the name still shows at 200% on a small phone.
        children: [
          const VpFit.gap(40, least: 8),
          Text(
            label == null
                ? 'INCOMING CALL'
                : 'INCOMING · ${label.toUpperCase()}',
            textAlign: TextAlign.center,
            style: callEyebrow(),
          ),
          const VpFit.gap(10 + 40, least: 18),
          VpFit(
            least: 56,
            most: 112,
            child: FittedBox(
              child: CallAvatar(name: local, size: 112, rings: true),
            ),
          ),
          const VpFit.gap(10 + 30, least: 18),
          Semantics(
            header: true,
            child: VpWordSafeText(
              callTitle(call, local),
              textAlign: TextAlign.center,
              style: callName,
            ),
          ),
          if (callSubtitle(call, local) case final sub?) ...[
            const VpFit.gap(10, least: 2),
            Text(sub, style: callText(16, colour: VpCallColours.soft)),
          ],
          if (called != null) ...[
            const VpFit.gap(10 + 6, least: 6),
            Text(
              called,
              textAlign: TextAlign.center,
              style: callText(14, colour: VpCallColours.muted, height: 20 / 14),
            ),
          ],
          if ((repeat ?? 0) >= 2 || lastBy != null) ...[
            const VpFit.gap(10 + 18, least: 8),
            if ((repeat ?? 0) >= 2)
              RepeatCallerPill(
                text: '${ordinal(repeat!)} call this week',
                dark: true,
              ),
            if (lastBy != null) ...[
              const SizedBox(height: 6),
              Text(
                lastAt == null
                    ? 'Last answered by $lastBy'
                    : 'Last answered by $lastBy, ${whenShort(lastAt, now)}',
                textAlign: TextAlign.center,
                style: callText(13, colour: VpCallColours.muted),
              ),
            ],
          ],
          const VpFit.gap(24, least: 8, fill: true),
        ],
      ),
    );
  }

  /// The microphone is asked for when a call starts: answering is one.
  /// Refused: AppMicrophone with the steps to Settings (no desk phone option
  /// for an incoming call); back with it on, the call is answered.
  Future<void> _answer(BuildContext context, WidgetRef ref) async {
    final mic = ref.read(micPermissionProvider);
    final engine = ref.read(callEngineProvider);
    // The screen may go while the phone asks for the microphone.
    final read = ProviderScope.containerOf(context, listen: false).read;
    final number =
        engine.activeCalls
            .where((c) => c.id == callId)
            .firstOrNull
            ?.remoteNumber ??
        '';
    Future<void> refused() async {
      if (context.mounted) {
        await showMicrophoneSheet(
          context,
          number: number,
          answerCallId: callId,
        );
      }
    }

    if (!await mic.isGranted() && !await mic.request()) return refused();
    // BLUETOOTH_CONNECT is asked by CallFlow once the call connects, so no
    // system dialog stands between Answer and the caller.
    try {
      await _whileRinging(
        read,
        callId,
        () => engine.answer(callId),
        answerRefused,
      );
    } on MicrophoneDenied {
      await refused();
    }
  }

  static String _list(List<String> items) => items.length == 1
      ? items.single
      : '${items.sublist(0, items.length - 1).join(', ')} and ${items.last}';
}

/// "3rd call this week": the amber outline pill (DESIGN_SYSTEM_app-sections,
/// Repeat callers). Dark screens: #e0b25c text on a #5a4a2a outline; light
/// screens: #7a4f00 text, #fff4e0 fill, #c98a2b outline.
class RepeatCallerPill extends StatelessWidget {
  const RepeatCallerPill({super.key, required this.text, required this.dark});
  final String text;
  final bool dark;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    decoration: BoxDecoration(
      color: dark ? null : VpRepeatCallerColours.lightFill,
      border: Border.all(
        color: dark
            ? VpRepeatCallerColours.darkBorder
            : VpRepeatCallerColours.lightBorder,
      ),
      borderRadius: BorderRadius.circular(99),
    ),
    child: Text(
      text,
      style: callText(
        13,
        weight: FontWeight.w700,
        colour: dark
            ? VpRepeatCallerColours.darkText
            : VpRepeatCallerColours.lightText,
      ),
    ),
  );
}
