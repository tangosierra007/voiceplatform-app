import 'dart:async';
import 'dart:math' as math;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../calls/call_actions.dart';
import '../net/api.dart';
import '../platform/phone.dart';
import '../theme/app_theme.dart';
import '../widgets/vp_controls.dart';
import '../widgets/vp_icons.dart';

/// The number to put in the phone's dialler: always 000, 112 or 106, never
/// anything else. However they were written ("+61 000", "0011 61 112",
/// "1831 000" and "0000" dial 000 and 112; [emergencyNumberIn], the one
/// rule). If the sheet ever opens for something the rule doesn't read (the
/// engine refused it), it offers 000.
String emergencyDialString(String dialled) =>
    emergencyNumberIn(dialled) ?? '000';

/// The one way any screen (keypad, Recents, contacts, links) places a call:
/// [startCall]. Emergency numbers never reach the engine: they open
/// AppEmergency, which hands them to the phone's own dialler (decision 139,
/// amended 27 Oct; APP6), before the microphone or anything else.
Future<String?> dialNumber(
  BuildContext context,
  WidgetRef ref,
  String number, {
  CallerId? callerId,
}) => startCall(context, ref, number, callerId: callerId);

/// Whether AppEmergency is open. A call that comes meanwhile rings on, and its
/// screen waits until the person has closed the sheet (`CallFlow`): somebody may
/// be about to tap Call.
final emergencyOpenProvider = NotifierProvider<EmergencyOpen, bool>(
  EmergencyOpen.new,
);

class EmergencyOpen extends Notifier<bool> {
  int _sheets = 0;

  @override
  bool build() => false;

  /// Until [sheet] is over, however it closed.
  Future<void> during(Future<void> sheet) {
    _sheets++;
    state = true;
    return sheet.whenComplete(() {
      _sheets--;
      if (ref.mounted) state = _sheets > 0;
    });
  }
}

/// AppEmergency, over the screen the number was dialled from.
Future<void> showEmergencySheet(BuildContext context, String dialled) {
  final sheet = showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    // Over the whole screen, tab bar included, as the artboard draws it.
    useRootNavigator: true,
    useSafeArea: true,
    // rgba(20,17,15,.45): ink-900 at 45 %, as the artboard dims the keypad.
    barrierColor: VpPalette.ink900.withValues(alpha: 0.45),
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (_) => EmergencySheet(dialled: dialled),
  );
  // The sheet comes first: nothing here may keep it from opening.
  try {
    return ProviderScope.containerOf(
      context,
      listen: false,
    ).read(emergencyOpenProvider.notifier).during(sheet);
  } catch (_) {
    return sheet;
  }
}

class EmergencySheet extends ConsumerStatefulWidget {
  const EmergencySheet({super.key, required this.dialled});
  final String dialled;

  @override
  ConsumerState<EmergencySheet> createState() => _EmergencySheetState();
}

class _EmergencySheetState extends ConsumerState<EmergencySheet> {
  late final Future<bool> _canDial = ref.read(phoneLauncherProvider).canDial();

  /// The phone didn't open its dialler, whatever it gave as the reason.
  bool _notOpened = false;
  final _notice = GlobalKey();

  /// While the phone is opening its dialler, more taps do nothing. Only for
  /// [_tapsIgnoredFor]: a phone that never answers must not leave the button
  /// dead.
  Timer? _dialling;
  static const _tapsIgnoredFor = Duration(seconds: 3);

  Future<void> _dial(String number) async {
    if (_dialling?.isActive ?? false) return;
    final mine = _dialling = Timer(_tapsIgnoredFor, () {});
    try {
      await ref.read(phoneLauncherProvider).openDialler(number);
    } catch (_) {
      mine.cancel();
      if (!mounted) return;
      setState(() => _notOpened = true);
      // At large text the words above the button may be scrolled out of view.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final notice = _notice.currentContext;
        if (notice != null) Scrollable.ensureVisible(notice);
      });
      return;
    }
    mine.cancel();
    // Only this sheet: closed meanwhile (Cancel, or an earlier tap's answer),
    // a pop would take the page underneath.
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _dialling?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    final number = emergencyDialString(widget.dialled);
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
      child: FutureBuilder<bool>(
        future: _canDial,
        builder: (context, snap) {
          final can = snap.connectionState == ConnectionState.done
              ? snap.data == true
              : canDialAtOnce;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The words scroll when they don't fit (large text); the button
              // under them is always in view.
              Flexible(
                child: SingleChildScrollView(child: _words(can, number)),
              ),
              const SizedBox(height: 14),
              if (can == null)
                const SizedBox(height: 58)
              else if (can)
                _CallNowButton(number: number, onPressed: () => _dial(number)),
              if (can != false) const SizedBox(height: 14),
              VpButton(
                label: 'Cancel',
                kind: VpButtonKind.ghost,
                large: false,
                height: VpSize.controlHeight,
                onPressed: () => Navigator.of(context).pop(),
              ),
              const SizedBox(height: 24),
            ],
          );
        },
      ),
    );
  }

  Widget _words(bool? can, String number) {
    final c = context.vp;
    return Column(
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
            icon: VpIcon.siren,
            size: 56,
            radius: 16,
            iconSize: 28,
            background: c.danger100,
            colour: c.statusBad,
          ),
        ),
        const SizedBox(height: 14),
        Semantics(
          header: true,
          child: VpWordSafeText(
            "Emergency calls use your phone's own network",
            style: vpTitle(context, size: 24, line: 30),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'Calls to 000, 112 and 106 go straight through your mobile '
          'network, so they connect even if the internet drops and '
          'emergency services get your location.',
          style: vpMuted(context),
        ),
        if (can == false) ...[
          const SizedBox(height: 14),
          const _NoDialler(),
        ] else if (_notOpened) ...[
          const SizedBox(height: 14),
          _Notice(
            key: _notice,
            // The keypad's own words (offline).
            "For $number, use your phone's own dialler.\n"
            'It works without the app.',
          ),
        ] else if (defaultTargetPlatform == TargetPlatform.iOS) ...[
          const SizedBox(height: 14),
          // iOS asks before it calls, where Android opens the dialler:
          // without this second tap there is no call.
          Text(
            'When your iPhone asks, tap Call.',
            style: VpType.bodyStrong.copyWith(color: c.text),
          ),
        ],
      ],
    );
  }
}

/// The red "Call 000 now": danger-600 with white, Unbounded 800 17 px.
class _CallNowButton extends StatelessWidget {
  const _CallNowButton({required this.number, required this.onPressed});
  final String number;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final label = 'Call $number now';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onPressed,
      child: Material(
        color: VpPalette.danger600,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 58),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const VpSvgIcon(
                  VpIcon.phone,
                  size: 22,
                  colour: VpPalette.white,
                  strokeWidth: 2.2,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontFamily: VpFonts.headline,
                      fontSize: 17,
                      height: 1.2,
                      fontWeight: FontWeight.w800,
                      fontVariations: [FontVariation('wght', 800)],
                      color: VpPalette.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A tablet or a phone with no dialler: say so plainly, offer nothing.
class _NoDialler extends StatelessWidget {
  const _NoDialler();

  @override
  Widget build(BuildContext context) => const _Notice(
    "This device can't make emergency calls. Use a mobile phone or a desk "
    'phone to call 000.',
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.danger100,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: VpType.bodyStrong.copyWith(color: c.text)),
    );
  }
}
