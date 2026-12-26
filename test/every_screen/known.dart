// Faults the walk finds that are not fixed: each with why. A new one fails.
import 'checks.dart' show Fault, Finding;

class KnownFault {
  const KnownFault(this.kind, this.what, this.why, {this.screen = ''});
  final String kind;

  /// Patterns for what is found and the screen's name.
  final String what;
  final String why;
  final String screen;

  bool covers(String name, Finding f) =>
      f.kind == kind &&
      RegExp(what).hasMatch(f.what) &&
      RegExp(screen).hasMatch(name);
}

const knownFaults = <KnownFault>[
  KnownFault(
    Fault.broken,
    '^VoicePlatform',
    "Flutter's own licence page.",
    screen: '^Open source',
  ),
  KnownFault(
    Fault.broken,
    '^Konstantinopoulos',
    'A 17 letter name: broken rather than smaller than ordinary text.',
  ),
  KnownFault(
    Fault.short,
    '^Sent a picture message',
    "The list's one line of the last message, at 200% on a tablet.",
  ),
  KnownFault(
    Fault.small,
    '^Calls show',
    'Offline it only takes a long press, and only in a debug build.',
    screen: '^Keypad',
  ),
  KnownFault(
    Fault.order,
    '^(For 000|Mine only > Greeting|Service mobile > New message)',
    'Side by side on a wide window: one is read before what is beside it.',
  ),
  KnownFault(
    Fault.order,
    '^HD > ENCRYPTED',
    'Tags of one line that wrap; each reads by itself.',
  ),
  KnownFault(
    Fault.twice,
    '^Missed, left voicemail',
    'Two calls of the test data in the same minute.',
  ),
];
