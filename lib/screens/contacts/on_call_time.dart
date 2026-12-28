import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/auth.dart';
import '../../features/recents/recents_format.dart';
import '../../net/api.dart';

/// "On a call · 1:37" for somebody else's [presence]. [builder] is called again
/// as those words change, once a second, and only while they can be seen: the
/// tabs keep a page when another one is opened. It is given null when they are
/// on no call, or on one whose start isn't known.
class OnCallTime extends ConsumerStatefulWidget {
  const OnCallTime({super.key, required this.presence, required this.builder});

  final PresenceEntry presence;
  final Widget Function(BuildContext context, String? onCall) builder;

  @override
  ConsumerState<OnCallTime> createState() => _OnCallTimeState();
}

class _OnCallTimeState extends ConsumerState<OnCallTime> {
  late final AppLifecycleListener _lifecycle;
  Timer? _tick;

  /// On the screen: not on another tab or under another page.
  bool _shows = false;

  /// In front, or in half of a split screen (inactive).
  late bool _inFront = switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden ||
    AppLifecycleState.paused ||
    AppLifecycleState.detached => false,
    _ => true,
  };

  DateTime? get _since => widget.presence.presence == Presence.onCall
      ? widget.presence.since
      : null;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () {
        _inFront = false;
        _wait();
      },
      // Draws the time as it is now, too.
      onShow: () => setState(() => _inFront = true),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shows = TickerMode.valuesOf(context).enabled;
  }

  /// Until the words change next: at each whole second of the call.
  void _wait() {
    _tick?.cancel();
    _tick = null;
    final since = _since;
    if (!_shows || !_inFront || since == null) return;
    const second = Duration(seconds: 1);
    final on = ref.read(clockProvider)().difference(since);
    // Before its start, by a clock that is behind, it says 0:00.
    final next = on.isNegative
        ? second - on
        : second - Duration(microseconds: on.inMicroseconds % 1000000);
    // A timer leaves out the part of a millisecond, and would come too soon.
    _tick = Timer(next + const Duration(milliseconds: 1), () {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _wait();
    final now = ref.watch(clockProvider)();
    final since = _since;
    return widget.builder(
      context,
      since == null
          ? null
          : 'On a call · ${minutesSeconds(now.difference(since).inSeconds)}',
    );
  }
}
