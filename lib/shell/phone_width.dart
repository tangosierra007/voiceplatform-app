import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'layout.dart';

/// "Screens without a wide artboard stay centred at phone width, with the
/// canvas colour around them" (APP_DESIGN_SCOPE), on an open folding
/// iPhone (an iPad runs the app in a phone-sized frame). Android's wide screens are as they were: that app is live, and
/// changing them is its own decision.
///
/// The widgets around [child] are the same at every width, so folding and
/// turning keep what was typed.
class PhoneWidth extends StatelessWidget {
  const PhoneWidth({super.key, this.colour, required this.child});

  /// Either side of [child]; the canvas unless given (ink on a call).
  final Color? colour;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.iOS) return child;
    final media = MediaQuery.of(context);
    final wide = isWideLayout(context);
    return ColoredBox(
      color: colour ?? context.vp.canvas,
      child: LayoutBuilder(
        builder: (context, box) {
          final side = wide
              ? math.max(0.0, (box.maxWidth - phonePaneMaxWidth) / 2)
              : 0.0;
          // A side inset (a folding iPhone's camera) falls in the margin.
          EdgeInsets clear(EdgeInsets p) => p.copyWith(
            left: math.max(0, p.left - side),
            right: math.max(0, p.right - side),
          );
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: side),
            child: MediaQuery(
              data: media.copyWith(
                padding: clear(media.padding),
                viewPadding: clear(media.viewPadding),
              ),
              child: child,
            ),
          );
        },
      ),
    );
  }
}
