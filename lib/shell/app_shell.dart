import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../auth/auth.dart' show wrongClockProvider;
import '../auth/version.dart';
import '../calls/directory.dart';
import '../calls/me_state.dart';
import '../emergency/emergency.dart' show emergencyOpenProvider;
import '../engine/full_screen_access.dart';
import '../features/recents/greetings.dart';
import '../net/api.dart';
import '../net/live_events.dart';
import '../screens/signin/update_screen.dart';
import 'full_screen_sheet.dart';
import 'layout.dart';
import 'me_failed_banner.dart';
import 'phone_prompts.dart';
import 'shell_status.dart';
import 'vp_nav_rail.dart';
import 'vp_tab_bar.dart';

/// The tabbed part of the app: the current tab's screen with the tab bar
/// below it, or, at 600 dp and wider ([isWideLayout]), the navigation rail
/// on its left. Branch indexes follow [AppTab] order whether or not Messages
/// is visible.
///
/// Folding, unfolding or rotating only moves the bar to the rail and back:
/// go_router keeps the [StatefulNavigationShell] and its branch navigators
/// under its own keys, so their state (open tab, pushed pages, scroll
/// positions, half-typed text) carries over wherever the shell sits.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.shell});

  final StatefulNavigationShell shell;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  StatefulNavigationShell get shell => widget.shell;

  @override
  void initState() {
    super.initState();
    // Full-screen access, asked over the tabs: after sign-in, or after a
    // call that rang while it was denied (one that may have ended before
    // the tabs came back).
    ref.listenManual(fullScreenPromptProvider, (_, show) {
      if (show) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _fullScreen());
      }
    }, fireImmediately: true);
    ref.listenManual(emergencyOpenProvider, (_, open) {
      if (!open) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _fullScreen());
      }
    });
    // A greeting lost to a call: said here once the call screens have gone.
    ref.listenManual(greetingCutProvider, (_, cut) {
      if (cut != null) {
        WidgetsBinding.instance
          ..addPostFrameCallback((_) => _greetingCut())
          ..ensureVisualUpdate();
      }
    }, fireImmediately: true);
  }

  void _greetingCut() {
    if (!mounted) return;
    final cut = ref.read(greetingCutProvider);
    if (cut == null) return;
    ref.read(greetingCutProvider.notifier).set(null);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(switch (cut) {
          GreetingCut.recording =>
            "A call stopped your recording, so the greeting wasn't saved. "
                'Record it again.',
          GreetingCut.unsaved =>
            'A call came in before you saved your greeting. Record it again.',
        }),
      ),
    );
  }

  Future<void> _fullScreen() async {
    if (!mounted || !ref.read(fullScreenPromptProvider)) return;
    // Never over the emergency sheet: once that has closed.
    if (ref.read(emergencyOpenProvider)) return;
    // Asked a moment ago, perhaps before a trip to Settings: check again.
    final allowed = await ref.read(fullScreenAccessProvider.notifier).check();
    if (!mounted || !ref.read(fullScreenPromptProvider)) return;
    if (allowed) {
      ref.read(fullScreenPromptProvider.notifier).skip();
      return;
    }
    unawaited(ref.read(fullScreenPromptProvider.notifier).shown());
    unawaited(showFullScreenSheet(context));
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(shellStatusProvider);
    var current = AppTab.values[shell.currentIndex];
    final tabs = status.tabs;
    if (!tabs.contains(current)) {
      // Messages went away (last SMS line removed): fall back to Keypad.
      current = AppTab.keypad;
      WidgetsBinding.instance.addPostFrameCallback((_) => shell.goBranch(0));
    }
    ref.watch(meRetryOnResumeProvider);
    ref.watch(addressBookRefreshOnResumeProvider);
    // Back online with `GET /me` still failed: ask again (Riverpod's own
    // retries stop after about a minute).
    ref.listen(offlineProvider, (was, offline) {
      if (was == true && !offline && ref.read(shellStatusProvider).meFailed) {
        ref.invalidate(meProvider);
      }
    });
    // Presence polling (the stream's fallback) runs only while Contacts is
    // open; Transfer (4.3) sets the same flag.
    final live = ref.read(liveEventsProvider);
    final onContacts = current == AppTab.contacts;
    if (live.presenceVisible != onContacts) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => live.presenceVisible = onContacts,
      );
    }
    // On Keypad while offline, AppOffline's own banner already says it.
    final meBanner =
        ref.watch(wrongClockProvider) ||
        (status.meFailed &&
            !(current == AppTab.keypad && ref.watch(offlineProvider)));
    final updateBanner = ref.watch(updateBannerProvider);
    final badges = {
      AppTab.recents: status.recentsBadge,
      AppTab.messages: status.messagesBadge,
    };
    void select(AppTab t) {
      final index = AppTab.values.indexOf(t);
      shell.goBranch(index, initialLocation: index == shell.currentIndex);
    }

    final wide = isWideLayout(context);
    // In a low window (a phone on its side, large text) the banners scroll in
    // half of it, or in what leaves the tab 160: they never take all of it.
    Widget screens = LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          if (updateBanner || meBanner)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: math.max(box.maxHeight / 2, box.maxHeight - 160),
              ),
              child: SafeArea(
                bottom: false,
                left: !wide,
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      // Between minimum and recommended versions, once a day.
                      if (updateBanner) const UpdateBanner(),
                      if (meBanner) MeFailedBanner(status: status),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeTop: updateBanner || meBanner,
              child: PhonePromptsHost(tab: current, child: shell),
            ),
          ),
        ],
      ),
    );
    if (!wide) {
      return Scaffold(
        body: screens,
        bottomNavigationBar: VpTabBar(
          tabs: tabs,
          current: current,
          badges: badges,
          onSelect: select,
        ),
      );
    }
    // Wide: the rail takes the left inset; the screens keep the rest. With
    // no tab bar under them, they keep clear of the bottom inset themselves.
    screens = MediaQuery.removePadding(
      context: context,
      removeLeft: true,
      child: SafeArea(top: false, left: false, right: false, child: screens),
    );
    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          VpNavRail(
            tabs: tabs,
            current: current,
            badges: badges,
            onSelect: select,
          ),
          Expanded(child: screens),
        ],
      ),
    );
  }
}
