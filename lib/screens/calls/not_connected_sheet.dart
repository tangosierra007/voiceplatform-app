import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../calls/held_answer.dart';
import '../../theme/app_theme.dart';
import '../../widgets/vp_controls.dart';
import '../../widgets/vp_icons.dart';

/// iPhone: the user answered a call that never reached the phone (IOS-75). True for
/// "Open Recents".
Future<bool?> showNotConnectedSheet(BuildContext context) =>
    showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      useSafeArea: true,
      barrierColor: VpPalette.ink900.withValues(alpha: 0.45),
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => const NotConnectedSheet(),
    );

class NotConnectedSheet extends StatelessWidget {
  const NotConnectedSheet({super.key});

  /// "May": the platform writes a call down only once it is over, and a caller may
  /// hide their number.
  static const text =
      'You answered a call, but it never reached this phone. '
      'Recents may show who it was.';

  @override
  Widget build(BuildContext context) {
    final c = context.vp;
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
                icon: VpIcon.phone,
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
                HeldAnswer.didntConnect,
                style: vpTitle(context, size: 24, line: 30),
              ),
            ),
            const SizedBox(height: 14),
            Text(text, style: vpMuted(context)),
            const SizedBox(height: 24),
            VpButton(
              label: 'Open Recents',
              onPressed: () => Navigator.of(context).pop(true),
            ),
            const SizedBox(height: 14),
            VpButton(
              label: 'Close',
              kind: VpButtonKind.ghost,
              large: false,
              height: VpSize.controlHeight,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
