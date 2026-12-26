import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth/app_lock.dart';
import 'auth/links.dart';
import 'auth/version.dart';
import 'diagnostics/refusal_diagnostic.dart';
import 'engine/alerts.dart';
import 'engine/engine_provider.dart';
import 'engine/full_screen_access.dart';
import 'engine/push_handler.dart';
import 'features/auto_refresh.dart';
import 'features/recents/greetings.dart';
import 'nav/call_flow.dart';
import 'nav/routes.dart';
import 'net/live_events.dart';
import 'shell/ipad_corner.dart';
import 'shell/keyboard_dismiss.dart';
import 'shell/orientation_lock.dart';
import 'theme/app_theme.dart';
import 'theme/theme_preference.dart';

class VoicePlatformApp extends ConsumerStatefulWidget {
  const VoicePlatformApp({super.key});

  @override
  ConsumerState<VoicePlatformApp> createState() => _VoicePlatformAppState();
}

class _VoicePlatformAppState extends ConsumerState<VoicePlatformApp> {
  @override
  void initState() {
    super.initState();
    // Minimum and recommended versions (APP7); quiet when offline.
    ref.read(appConfigProvider.notifier).check();
    // A greeting recording the app was killed during.
    unawaited(ref.read(greetingLeftoversProvider)());
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    // Registers the engine while signed in (SIP credentials into register()).
    ref.watch(engineSessionProvider);
    // Licence refusal diagnostics 7 days old go, on start and each wake
    // (Q364-1).
    ref.watch(refusalDiagnosticPurgeProvider);
    // Recents, voicemail and Messages follow calls, wakes and badge events.
    ref.watch(autoRefreshProvider);
    // Data pushes: a text, a voicemail, signed out, new config.
    ref.watch(pushHandlerProvider);
    // iPhone: the token for ordinary notices, and the number on the icon.
    ref.watch(alertLinkProvider);
    // Kept listening across call screens, so a call that rang while
    // full-screen access was denied is noticed when it ends.
    ref.listen(fullScreenPromptProvider, (_, _) {});
    // Kept listening, so the audio routes are known when a call screen opens.
    ref.watch(audioStateProvider);
    final preference = ref.watch(themePreferenceProvider);
    return MaterialApp.router(
      title: 'VoicePlatform',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: preference.mode,
      routerConfig: router,
      // MaterialApp sets the status bar text once per theme. The call screens
      // set their own, so the theme's is kept here for when they close.
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: Theme.of(context).brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        // Phones upright; folding phones unfolded and tablets turn (1.0.10).
        child: OrientationLock(
          // On an iPad, room for iPadOS's own buttons over the app.
          child: IpadCorner(
            child: SignInLinkListener(
              child: LiveEventsLifecycle(
                child: CallFlow(
                  child: AppLock(
                    moves: router.routerDelegate,
                    location: () =>
                        topLocation(router.routerDelegate.currentConfiguration),
                    child: KeyboardDismiss(
                      child: child ?? const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
