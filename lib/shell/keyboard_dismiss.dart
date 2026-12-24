import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Puts an iPhone's keyboard away on a tap beside the field or a scroll with
/// the finger. iOS has no Back button for it, and its number pad no Done key.
///
/// Only a tap nothing else takes counts, so Send keeps the keyboard up. On
/// Android Back does this already: nothing changes there.
class KeyboardDismiss extends StatelessWidget {
  const KeyboardDismiss({super.key, required this.child});
  final Widget child;

  /// For a control that takes a tap and finds it wasn't meant for it.
  static void putAway() {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    final focus = FocusManager.instance.primaryFocus;
    if (focus?.context?.findAncestorWidgetOfExactType<EditableText>() != null) {
      focus!.unfocus();
    }
  }

  static bool _scrolled(ScrollUpdateNotification n) {
    // Not a long text scrolled inside its own field, nor a row of filters.
    if (n.dragDetails != null &&
        n.metrics.axis == Axis.vertical &&
        n.context?.findAncestorWidgetOfExactType<EditableText>() == null) {
      putAway();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.iOS) return child;
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: _scrolled,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        onTap: putAway,
        child: child,
      ),
    );
  }
}
