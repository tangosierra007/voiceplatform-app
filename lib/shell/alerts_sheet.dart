import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/alerts.dart';
import '../theme/app_theme.dart';
import '../widgets/vp_controls.dart';
import '../widgets/vp_icons.dart';
import 'shell_status.dart';

/// iPhone: the offer to turn on notifications, at the first visit to Recents or
/// Messages (docs/ios/NOTIFICATIONS.md, section 6; the words are approved).
/// iOS shows its own prompt only once ever, so it comes after "Turn on" only.
Future<void> showAlertsSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      useSafeArea: true,
      barrierColor: VpPalette.ink900.withValues(alpha: 0.45),
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => const AlertsSheet(),
    );

class AlertsSheet extends ConsumerWidget {
  const AlertsSheet({super.key});

  static const withMessages =
      'They tell you about new voicemail and messages when the app is closed. '
      "They never show who it's from or what it says. Calls ring either way.";
  static const voicemailOnly =
      'They tell you about new voicemail when the app is closed. '
      "They never show who it's from. Calls ring either way.";

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.vp;
    final messages = ref.watch(
      shellStatusProvider.select((s) => s.hasSmsLine),
    );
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
                icon: VpIcon.voicemail,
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
                'Turn on notifications?',
                style: vpTitle(context, size: 24, line: 30),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              messages ? withMessages : voicemailOnly,
              style: vpMuted(context),
            ),
            const SizedBox(height: 24),
            VpButton(
              label: 'Turn on',
              onPressed: () {
                final status = ref.read(alertStatusProvider.notifier);
                Navigator.of(context).pop();
                unawaited(status.turnOn());
              },
            ),
            const SizedBox(height: 14),
            VpButton(
              label: 'Not now',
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
