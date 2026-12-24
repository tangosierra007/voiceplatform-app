import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// iOS's swipe back for a page drawn inside a tab rather than pushed: a
/// contact's page. A pushed page has the system's own (nav/routes.dart). The
/// page follows a finger from the left edge, over what it goes [back] to.
///
/// Android has its Back button and gesture: there this is only [child].
class EdgeSwipeBack extends StatefulWidget {
  const EdgeSwipeBack({
    super.key,
    required this.onBack,
    required this.behind,
    required this.child,
  });

  final VoidCallback onBack;

  /// The page underneath, built only while a swipe shows it.
  final WidgetBuilder behind;
  final Widget child;

  @override
  State<EdgeSwipeBack> createState() => _EdgeSwipeBackState();
}

class _EdgeSwipeBackState extends State<EdgeSwipeBack>
    with SingleTickerProviderStateMixin {
  /// How far across the page is: 0 in place, 1 gone.
  late final _across = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
  );

  @override
  void dispose() {
    _across.dispose();
    super.dispose();
  }

  Future<void> _release(double widthsPerSecond) async {
    // As iOS's own: a flick decides, otherwise which half it was let go in.
    final go = widthsPerSecond.abs() >= 1
        ? widthsPerSecond > 0
        : _across.value > 0.5;
    if (!go) {
      _across.animateBack(0, curve: Curves.easeOut);
      return;
    }
    // Cancelled (touched again, or the page has gone): not a back.
    await _across
        .animateTo(1, curve: Curves.easeOut)
        .orCancel
        .catchError((_) {});
    if (mounted && _across.value == 1) widget.onBack();
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.iOS) return widget.child;
    // The same strip as a pushed page's.
    final edge = math.max(20.0, MediaQuery.paddingOf(context).left);
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        return AnimatedBuilder(
          animation: _across,
          builder: (context, page) => Stack(
            fit: StackFit.expand,
            children: [
              if (_across.value > 0)
                ExcludeSemantics(
                  child: IgnorePointer(child: widget.behind(context)),
                ),
              Transform.translate(
                key: const ValueKey('page'),
                offset: Offset(_across.value * width, 0),
                child: page,
              ),
              Positioned(
                key: const ValueKey('edge'),
                left: 0,
                top: 0,
                bottom: 0,
                width: edge,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  excludeFromSemantics: true,
                  onHorizontalDragUpdate: (d) =>
                      _across.value += d.primaryDelta! / width,
                  onHorizontalDragEnd: (d) =>
                      _release(d.primaryVelocity! / width),
                  onHorizontalDragCancel: () {
                    if (_across.value > 0) _release(0);
                  },
                ),
              ),
            ],
          ),
          child: ColoredBox(color: context.vp.canvas, child: widget.child),
        );
      },
    );
  }
}
