import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:call_engine/call_engine.dart';

import '../../calls/call_actions.dart';
import '../../engine/engine_provider.dart';
import '../../calls/numbers.dart';
import '../../net/api.dart';
import '../../theme/app_theme.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_icons.dart';
import 'call_widgets.dart' show callNoticeProvider;
import 'incoming_screen.dart' show answerRefused;

/// AppMicrophone, over the keypad: the microphone was refused when a call
/// started. Steps to Settings (the call starts when you come back with it
/// on), or "Call from my desk phone instead" (A1).
///
/// For an incoming call ([answerCallId]) there is no desk phone option: back
/// from Settings with the microphone on, the call is answered.
///
/// iOS normally ends the app when its microphone switch changes, and the sheet
/// and the call go with it, so on an iPhone the words don't promise either.
Future<void> showMicrophoneSheet(
  BuildContext context, {
  required String number,
  CallerId? callerId,
  String? answerCallId,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useRootNavigator: true,
  useSafeArea: true,
  barrierColor: VpPalette.ink900.withValues(alpha: 0.45),
  backgroundColor: Colors.transparent,
  elevation: 0,
  builder: (_) => MicrophoneSheet(
    number: number,
    callerId: callerId,
    answerCallId: answerCallId,
  ),
);

/// iPhone: a call answered on the lock screen was lost because the microphone is
/// off. The app wasn't there to say so then, so it does when it next opens.
Future<void> showLostAnswerSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      useSafeArea: true,
      barrierColor: VpPalette.ink900.withValues(alpha: 0.45),
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => const MicrophoneSheet.lostAnswer(),
    );

class MicrophoneSheet extends ConsumerStatefulWidget {
  const MicrophoneSheet({
    super.key,
    required String this.number,
    this.callerId,
    this.answerCallId,
  });

  /// Explains a call already lost: nothing to place or answer.
  const MicrophoneSheet.lostAnswer({super.key})
    : number = null,
      callerId = null,
      answerCallId = null;

  /// Null only for [MicrophoneSheet.lostAnswer].
  final String? number;
  final CallerId? callerId;

  /// Set for an incoming call: answer it instead of placing a call.
  final String? answerCallId;

  @override
  ConsumerState<MicrophoneSheet> createState() => _MicrophoneSheetState();
}

class _MicrophoneSheetState extends ConsumerState<MicrophoneSheet> {
  late final AppLifecycleListener _listener;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    // Back from Settings with the microphone on: the call starts.
    _listener = AppLifecycleListener(onResume: _retry);
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  Future<void> _retry() async {
    if (!await ref.read(micPermissionProvider).isGranted() || !mounted) return;
    final answer = widget.answerCallId;
    if (answer != null) {
      final engine = ref.read(callEngineProvider);
      final notice = ref.read(callNoticeProvider.notifier);
      Navigator.of(context).pop();
      final ringing = engine.activeCalls.any(
        (c) => c.id == answer && c.state == CallState.incoming,
      );
      if (ringing) {
        await notice.guard(() => engine.answer(answer), answerRefused);
      }
      return;
    }
    final number = widget.number;
    if (number == null) return Navigator.of(context).pop();
    final read = ProviderScope.containerOf(context).read;
    final root = Navigator.of(context, rootNavigator: true).context;
    Navigator.of(context).pop();
    if (root.mounted) {
      await startCallWith(root, read, number, callerId: widget.callerId);
    }
  }

  Future<void> _deskPhone(String number) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final desk = await ref.read(deskPhoneCallProvider)(
        number,
        widget.callerId,
      );
      if (!mounted) return;
      setState(
        () => _message =
            '$desk is ringing. Pick it up to call ${formatAuNumber(number)}.',
      );
    } catch (_) {
      if (mounted) {
        setState(
          () => _message = "Couldn't reach your desk phone. Check it's plugged in, then try again.",
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final number = widget.number;
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final then = number == null
        ? '.'
        : !ios
        ? '. Come back here and the call starts.'
        : widget.answerCallId == null
        ? ', then call again.'
        : '. This call may end, so call them back.';
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      padding: EdgeInsets.fromLTRB(
        24,
        12,
        24,
        10 + math.max(0, MediaQuery.viewPaddingOf(context).bottom - 10),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 5,
                decoration: BoxDecoration(
                  color: c.borderStrong,
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: VpIconTile(
                icon: VpIcon.micOff,
                size: 56,
                radius: 16,
                iconSize: 28,
                background: c.brandTint,
                colour: c.brandText,
              ),
            ),
            const SizedBox(height: 14),
            Semantics(
              header: true,
              child: VpWordSafeText(
                'Let the app use the microphone',
                style: vpTitle(context, size: 24, line: 30),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              number == null
                  ? "A call you answered was lost because the microphone is off. Until it's on, calls can't be answered on this phone."
                  : "Without it, people can't hear you on calls. It's only used during a call, never in the background.",
              style: vpMuted(context),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: c.surfaceRaised,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text.rich(
                TextSpan(
                  children: [
                    const TextSpan(
                      text: 'In Settings:',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontVariations: [FontVariation('wght', 700)],
                      ),
                    ),
                    TextSpan(
                      text:
                          ' VoicePlatform, then turn on Microphone$then',
                    ),
                  ],
                ),
                style: VpType.body.copyWith(
                  fontSize: 14,
                  height: 21 / 14,
                  color: c.text,
                ),
              ),
            ),
            if (_message != null) ...[
              const SizedBox(height: 14),
              Semantics(
                liveRegion: true,
                child: Text(
                  _message!,
                  style: VpType.bodyStrong.copyWith(color: c.text),
                ),
              ),
            ],
            const SizedBox(height: 14),
            VpButton(
              label: 'Open Settings',
              onPressed: () => ref.read(micPermissionProvider).openSettings(),
            ),
            const SizedBox(height: 14),
            if (number == null)
              VpButton(
                label: 'Not now',
                kind: VpButtonKind.ghost,
                large: false,
                height: VpSize.controlHeight,
                onPressed: () => Navigator.of(context).maybePop(),
              )
            else if (widget.answerCallId == null)
              VpButton(
                label: 'Call from my desk phone instead',
                kind: VpButtonKind.ghost,
                large: false,
                height: VpSize.controlHeight,
                busy: _busy,
                onPressed: () => _deskPhone(number),
              ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
