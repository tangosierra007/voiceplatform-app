// The iPhones the layout tests draw on: sizes in points and the
// safe area iOS reports, with where each figure comes from.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class IosDevice {
  const IosDevice(
    this.name,
    this.size, {
    this.dpr = 3,
    this.top = 0,
    this.bottom = 0,
    this.left = 0,
    this.right = 0,
    this.keyboard = 336,
  });

  final String name;
  final Size size;
  final double dpr;

  /// Status bar with the notch or Dynamic Island.
  final double top;

  /// The home indicator; 0 with a Home button.
  final double bottom;
  final double left;
  final double right;

  /// About how much the keyboard covers, home indicator included. Apple
  /// publishes no figure: this is the QWERTY keyboard with its suggestion
  /// bar, the tallest one a field here can bring up in portrait.
  final double keyboard;

  double get width => size.width;
  double get height => size.height;

  @override
  String toString() => name;
}

// Sizes: App Store Connect, "Screenshot specifications" (pixels, divided by
// the scale): https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications
// Safe areas: measured by Use Your Loaf, linked per phone. Apple gives no
// table of them.

/// 4.7 inch, Home button. 375 x 667 as listed at
/// https://useyourloaf.com/blog/iphone-13-screen-sizes/ ; the 20 pt status bar
/// is every Home button device's, as the same site measures on the iPad 9.
const iPhoneSE3 = IosDevice(
  'iPhone SE (3rd gen)',
  Size(375, 667),
  dpr: 2,
  top: 20,
  keyboard: 260,
);

/// https://useyourloaf.com/blog/iphone-13-screen-sizes/
const iPhone13 = IosDevice('iPhone 13', Size(390, 844), top: 47, bottom: 34);

/// https://useyourloaf.com/blog/iphone-16-screen-sizes/
const iPhone16Pro = IosDevice(
  'iPhone 16 Pro',
  Size(402, 874),
  top: 62,
  bottom: 34,
);

/// https://useyourloaf.com/blog/iphone-16-screen-sizes/
const iPhone16ProMax = IosDevice(
  'iPhone 16 Pro Max',
  Size(440, 956),
  top: 62,
  bottom: 34,
  keyboard: 346,
);

// No iPad: the app is for iPhone only (IOS-27). An iPad runs it in a
// phone-sized frame, about 9:16, which [iPhoneSE3] stands in for:
// https://developer.apple.com/forums/thread/817867

// iPhone Duo, the folding iPhone (September 2026). App Store Connect's page
// above gives 1398 x 2034 px outside and 2007 x 2853 px inside: 466 x 678 and
// 669 x 951 points at 3x. (The inner panel itself is 1878 x 2670 px,
// https://www.apple.com/iphone-duo/specs/ ; iOS draws larger and scales.)
//
// Apple publishes no safe area figures for it, only that they are uneven: the
// status bar and camera sit at the side
// (https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo).
// So [duoSide] is a stand-in, not a measurement: it proves that the screens
// keep clear of whatever side inset iOS reports.
const duoSide = 60.0;

const duoOuter = IosDevice(
  'iPhone Duo closed',
  Size(466, 678),
  right: duoSide,
  bottom: 34,
  keyboard: 300,
);
const duoOuterLandscape = IosDevice(
  'iPhone Duo closed, landscape',
  Size(678, 466),
  right: duoSide,
  bottom: 21,
  keyboard: 230,
);
const duoInner = IosDevice(
  'iPhone Duo open',
  Size(669, 951),
  top: 62,
  bottom: 34,
);
const duoInnerLandscape = IosDevice(
  'iPhone Duo open, landscape',
  Size(951, 669),
  right: duoSide,
  bottom: 21,
  keyboard: 300,
);

/// Under 600 pt: the phone layout with the tab bar.
const phones = [iPhoneSE3, iPhone13, iPhone16Pro, iPhone16ProMax, duoOuter];

/// 600 pt and wider, the rail: only a folding iPhone gets there.
const wides = [duoInner, duoInnerLandscape, duoOuterLandscape];

/// Draws on [d], as iOS reports it. With [keyboard], the safe area's bottom
/// goes under the keyboard, as on the phone.
void useDevice(WidgetTester tester, IosDevice d, {bool keyboard = false}) {
  final r = d.dpr;
  FakeViewPadding pad(double bottom) => FakeViewPadding(
    top: d.top * r,
    bottom: bottom * r,
    left: d.left * r,
    right: d.right * r,
  );
  tester.view
    ..devicePixelRatio = r
    ..physicalSize = d.size * r
    ..viewPadding = pad(d.bottom)
    ..padding = pad(keyboard ? 0 : d.bottom)
    ..viewInsets = FakeViewPadding(bottom: keyboard ? d.keyboard * r : 0);
}

void useText(WidgetTester tester, double scale) =>
    tester.platformDispatcher.textScaleFactorTestValue = scale;

void useBrightness(WidgetTester tester, Brightness b) =>
    tester.platformDispatcher.platformBrightnessTestValue = b;

/// Puts back everything the three functions above set.
void resetDevice(WidgetTester tester) {
  tester.view.reset();
  tester.platformDispatcher.clearAllTestValues();
}
