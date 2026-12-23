import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'layout.dart';

/// Phones stay upright; folding phones (unfolded) and tablets turn freely
/// (TJ, 23 Dec 2026, for 1.0.10: on a phone turned sideways the keypad ran
/// off the screen). Decided by the window's shorter side in dp, never the
/// device model, as the rest of `layout.dart` is: under [portraitLockBelow]
/// the app asks for portrait only; from it up, for no lock at all. A folding
/// phone moves between the two as it folds and unfolds.
///
/// The manifest keeps no lock, so the large-screen rules still hold: Android
/// ignores an app's orientation request in multi-window and, from Android 16,
/// on screens 600 dp and wider, which is where this rule leaves it free.
///
/// Null while the window has no size yet (nothing is asked then). This file
/// is the only place the app asks for an orientation.
List<DeviceOrientation>? orientationsFor(Size window) {
  if (window.isEmpty) return null;
  return window.shortestSide < portraitLockBelow
      ? const [DeviceOrientation.portraitUp]
      : const [];
}

/// Asks once before the first frame, from the first window size, so a phone
/// held sideways opens upright rather than turning after the app has drawn.
/// Call it after `WidgetsFlutterBinding.ensureInitialized()`.
Future<void> askStartOrientation() async {
  final v = WidgetsBinding.instance.platformDispatcher.implicitView;
  if (v == null || v.devicePixelRatio <= 0) return;
  final wanted = orientationsFor(v.physicalSize / v.devicePixelRatio);
  if (wanted != null) await _ask(wanted);
}

Future<void> _ask(List<DeviceOrientation> orientations) async {
  try {
    await SystemChrome.setPreferredOrientations(orientations);
  } on MissingPluginException {
    // No platform side to ask (widget tests with no handler).
  }
}

/// Keeps [orientationsFor] in step with the window: at start, on fold and
/// unfold, and when the window is resized. Asks only when the answer
/// changes, so turning a tablet or an unfolded phone asks nothing.
class OrientationLock extends StatefulWidget {
  const OrientationLock({super.key, required this.child});

  final Widget child;

  @override
  State<OrientationLock> createState() => _OrientationLockState();
}

class _OrientationLockState extends State<OrientationLock> {
  /// Whether portrait only was asked last; null before the first ask.
  bool? _upright;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final wanted = orientationsFor(MediaQuery.sizeOf(context));
    if (wanted == null || wanted.isNotEmpty == _upright) return;
    _upright = wanted.isNotEmpty;
    unawaited(_ask(wanted));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
