// The phone artboards and how a screenshot is named after one. Used by the
// suites (integration_test/), which take the screenshots, and by the contact
// sheet, which puts them beside the artboard's name. dart: libraries only.

/// The phone artboards in design/app-screens (not in this repo), without
/// `.dc.html`. Only those with a dark version have a second file.
const artboards = {
  'AppSignIn',
  'AppCode',
  'AppBasic',
  'AppUpdate',
  'AppEmergency',
  'AppKeypad',
  'AppIncoming',
  'AppInCall',
  'AppTransfer',
  'AppRecents',
  'AppVoicemail',
  'AppContacts',
  'AppMessages',
  'AppThread',
  'AppMe',
  'AppOffline',
  'AppMicrophone',
  'AppSignedOut',
};

const darkArtboards = {
  'AppKeypad',
  'AppRecents',
  'AppMessages',
  'AppThread',
  'AppMe',
};

/// Screens the app has and the canvas doesn't.
const screensWithoutArtboard = {'AppContactDetail'};

/// A screenshot's name: `AppKeypad_light`, or `AppKeypad_light_caller-ids`
/// for a state of that screen the artboard doesn't draw.
class ShotName {
  const ShotName(this.screen, {required this.dark, this.detail});

  final String screen;
  final bool dark;
  final String? detail;

  static final _name = RegExp(
    r'^(App[A-Za-z]+)_(light|dark)(?:_([a-z0-9]+(?:-[a-z0-9]+)*))?$',
  );

  /// Null when [name] isn't a screenshot of a known screen.
  static ShotName? parse(String name) {
    final m = _name.firstMatch(name);
    if (m == null) return null;
    final screen = m[1]!;
    if (!artboards.contains(screen) &&
        !screensWithoutArtboard.contains(screen)) {
      return null;
    }
    return ShotName(screen, dark: m[2] == 'dark', detail: m[3]);
  }

  /// The artboard to hold the screenshot against, or null when there is none.
  /// A dark screenshot of a screen drawn only in light gets the light one.
  String? get artboardFile {
    if (!artboards.contains(screen)) return null;
    return dark && darkArtboards.contains(screen)
        ? '${screen}Dark.dc.html'
        : '$screen.dc.html';
  }

  /// The colours can't be held against the artboard, only the layout.
  bool get lightArtboardOnly => dark && !darkArtboards.contains(screen);

  @override
  String toString() =>
      '${screen}_${dark ? 'dark' : 'light'}${detail == null ? '' : '_$detail'}';
}
