import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/recents/media_player.dart';

/// Tells the player as its page is left: by Back, for another tab, which leaves
/// the page where it is, or for a call ([MediaOwnerNotifier.leave]).
class LeavingStopsPlayer extends ConsumerStatefulWidget {
  const LeavingStopsPlayer({
    super.key,
    required this.whose,
    required this.child,
  });

  /// `recording` or `greeting`.
  final String whose;
  final Widget child;

  @override
  ConsumerState<LeavingStopsPlayer> createState() => _LeavingStopsPlayerState();
}

class _LeavingStopsPlayerState extends ConsumerState<LeavingStopsPlayer> {
  late final _owner = ref.read(mediaOwnerProvider.notifier);
  bool _shows = true;

  @override
  void initState() {
    super.initState();
    _owner;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shows = TickerMode.valuesOf(context).enabled;
    if (shows == _shows) return;
    _shows = shows;
    if (!shows) _release();
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  void _release() =>
      unawaited(_owner.leave(widget.whose).catchError((Object _) {}));

  @override
  Widget build(BuildContext context) => widget.child;
}
