import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../calls/held_answer.dart';
import '../emergency/emergency.dart' show emergencyOpenProvider;
import '../engine/alerts.dart';
import '../engine/engine_provider.dart';
import '../features/recents/recents_data.dart';
import '../nav/routes.dart';
import '../screens/calls/microphone_sheet.dart';
import '../screens/calls/not_connected_sheet.dart';
import 'alerts_sheet.dart';
import 'vp_tab_bar.dart';

/// Around the tabs: shows the iPhone's sheets ([PhonePrompts]) when the app
/// opens and when a tab does, one at a time. A call that comes takes the tabs'
/// place, and an open sheet goes with them.
class PhonePromptsHost extends ConsumerStatefulWidget {
  const PhonePromptsHost({super.key, required this.tab, required this.child});
  final AppTab tab;
  final Widget child;

  @override
  ConsumerState<PhonePromptsHost> createState() => _PhonePromptsHostState();
}

class _PhonePromptsHostState extends ConsumerState<PhonePromptsHost> {
  final _subs = <StreamSubscription<void>>[];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _subs.add(ref.read(appResumesProvider).listen((_) => _look()));
    final needed = ref.read(alertsProvider)?.microphoneNeeded;
    if (needed != null) {
      _subs.add(
        // Behind the lock screen it waits in Swift until the app opens: iOS
        // may end the app first, and a request is handed out only once.
        needed.listen((_) => _lookInFront()),
      );
    }
    ref.listenManual(heldAnswerLostProvider, (_, lost) {
      if (lost) _lookInFront();
    });
    // The other call ended while the user was on the tabs (Add call).
    ref.listenManual(activeCallsProvider, (_, _) {
      if (_lostIsDue) _lookInFront();
    });
    ref.listenManual(emergencyOpenProvider, (_, open) {
      if (!open && _owed) unawaited(_look());
    });
    unawaited(_look());
  }

  @override
  void didUpdateWidget(PhonePromptsHost old) {
    super.didUpdateWidget(old);
    if (old.tab != widget.tab) unawaited(_look());
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  void _lookInFront() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) _look();
  }

  /// A call that the user answered never came. Not said during another.
  bool get _lostIsDue =>
      ref.read(heldAnswerLostProvider) &&
      ref.read(heldAnswerProvider) == null &&
      !callUp(ref.read(callEngineProvider));

  Future<void> _sayNotConnected() async {
    // Not while the page is being built.
    await Future<void>.value();
    if (!mounted || !_lostIsDue || ref.read(emergencyOpenProvider)) return;
    ref.read(heldAnswerLostProvider.notifier).set(false);
    if (await showNotConnectedSheet(context) != true || !mounted) return;
    // All of them: one that went on to voicemail isn't among the missed.
    ref.read(recentsFilterProvider.notifier).set(RecentsFilter.all);
    ref.read(pickedRecentProvider.notifier).pick(null);
    ref.invalidate(historyProvider);
    context.go(Routes.recents);
  }

  /// The emergency sheet was open: nothing goes over it.
  bool _owed = false;

  Future<void> _look() async {
    if (_busy) return;
    if (ref.read(emergencyOpenProvider)) {
      _owed = true;
      return;
    }
    _owed = false;
    _busy = true;
    try {
      if (_lostIsDue) return await _sayNotConnected();
      PhonePrompt? prompt;
      AppTab tab;
      do {
        tab = widget.tab;
        prompt = await ref.read(phonePromptsProvider).next(tab);
        // Another tab opened while Swift was asked: that visit counts too.
      } while (mounted && prompt == null && tab != widget.tab);
      if (!mounted) return;
      switch (prompt) {
        case PhonePrompt.microphone:
          await showLostAnswerSheet(context);
        case PhonePrompt.alerts:
          await showAlertsSheet(context);
        case null:
          break;
      }
    } finally {
      _busy = false;
      // It became due while Swift was asked.
      if (mounted && _lostIsDue) _lookInFront();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
