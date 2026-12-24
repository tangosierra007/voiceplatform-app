import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/auth.dart';
import '../../widgets/vp_controls.dart';

/// Nothing while the stored session is read (a few milliseconds). When the
/// phone's storage goes on failing, what happened and a way to try again.
class StartingScreen extends ConsumerWidget {
  const StartingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authProvider);
    if (auth is! AuthStarting || !auth.unreadable) {
      return const SizedBox.shrink();
    }
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final phone = ios ? 'iPhone' : 'phone';
    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                    header: true,
                    child: VpWordSafeText(
                      "The app couldn't finish opening",
                      textAlign: TextAlign.center,
                      style: vpTitle(context),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    "It couldn't read the sign-in saved on this $phone. You "
                    "haven't been signed out. If trying again doesn't help, "
                    'restart your $phone${ios ? '' : ', or sign in again'}.',
                    textAlign: TextAlign.center,
                    style: vpMuted(context),
                  ),
                  const SizedBox(height: 24),
                  VpButton(
                    label: 'Try again',
                    onPressed: () => unawaited(
                      ref.read(authProvider.notifier).restoreAgain(),
                    ),
                  ),
                  if (!ios) ...[
                    const SizedBox(height: 10),
                    VpButton(
                      label: 'Sign in again',
                      kind: VpButtonKind.ghost,
                      onPressed: () => unawaited(
                        ref.read(authProvider.notifier).startOver(),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  // No keypad here. The update screen's words.
                  Text(
                    "For emergencies, use your phone's dialler.",
                    textAlign: TextAlign.center,
                    style: vpMuted(context, size: 12, line: 22),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
