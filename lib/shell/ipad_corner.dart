import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../platform/device_model.dart';

/// How far up from the bottom of the window our own controls start on an iPad.
/// iPadOS lays its round buttons over the bottom right of every iPhone app: 49
/// points across, 20 from the edges, up to 69 from the bottom (measured on an
/// iPad Pro 11 inch, iOS 27.3). A tap there never reaches the app.
const double ipadCornerHeight = 74;

/// How much taller the top inset is on an iPad. iPadOS lays its three window
/// dots over the top left, 20 to 63 points from the left edge. Their lower end
/// moves with the window's own top inset: at 66 under the iPad's status bar, at
/// 44 in a small window in the middle of the screen (the same iPad).
const double ipadDotsHeight = 36;

/// The least the top inset is, for a window with hardly any of its own.
const double ipadDotsEnd = 48;

/// On an iPad, taller insets at the top and bottom for the whole app, so that
/// a page's title, its back arrow, the tab bar, the last button and every sheet
/// keep clear of iPadOS's own buttons (IOS-72). Everything that keeps clear of
/// the status bar and the home bar follows by itself. Full screen has no dots,
/// and then there is only some room too much.
///
/// By the model iOS gives ([knownIpad]), never the window: an iPhone, a folding
/// one open included, and Android get [child] and nothing else.
class IpadCorner extends StatefulWidget {
  const IpadCorner({super.key, required this.child});
  final Widget child;

  @override
  State<IpadCorner> createState() => _IpadCornerState();
}

class _IpadCornerState extends State<IpadCorner> {
  /// Asked once: main() has the answer before the first screen. One that came
  /// later would rebuild everything under this, and lose what was typed.
  final _ipad =
      defaultTargetPlatform == TargetPlatform.iOS && knownIpad == true;

  @override
  Widget build(BuildContext context) {
    if (!_ipad) return widget.child;
    final media = MediaQuery.of(context);
    final bottom = math.max(media.viewPadding.bottom, ipadCornerHeight);
    double top(double inset) => math.max(inset + ipadDotsHeight, ipadDotsEnd);
    return MediaQuery(
      data: media.copyWith(
        viewPadding: media.viewPadding.copyWith(
          top: top(media.viewPadding.top),
          bottom: bottom,
        ),
        // As Flutter has it: the keyboard takes the inset's place.
        padding: media.padding.copyWith(
          top: top(media.padding.top),
          bottom: math.max(0, bottom - media.viewInsets.bottom),
        ),
      ),
      child: widget.child,
    );
  }
}
