// Faults the walk finds that are not fixed: each with why. A new one fails.
import 'package:flutter/foundation.dart';

import '../ios_layout/ios_checks.dart' show Finding;
import 'checks.dart' show Fault;

class KnownFault {
  const KnownFault(this.kind, this.what, this.why, {this.screen = '', this.on});
  final String kind;

  /// Patterns for what is found and the screen's name.
  final String what;
  final String why;
  final String screen;

  /// Null: both.
  final TargetPlatform? on;

  bool covers(TargetPlatform p, String name, Finding f) =>
      f.kind == kind &&
      (on == null || on == p) &&
      RegExp(what).hasMatch(f.what) &&
      RegExp(screen).hasMatch(name);
}

const _long =
    'One long word in running text at 310% on a 320 wide phone: broken, and '
    'all of it there.';

const knownFaults = <KnownFault>[
  KnownFault(
    Fault.broken,
    '^(VoicePlatform|Microphone|notification|emergency|phonebook|COMMERCIAL|'
    'MANAGEMENT|message)',
    _long,
    on: TargetPlatform.iOS,
  ),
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
    '^Name, extension or number',
    "The search box's hint at 310% on 320. A screen reader says it whole.",
    on: TargetPlatform.iOS,
  ),
  KnownFault(
    Fault.broken,
    '^(Westgate|Supplies|Alexandria)',
    'The same, in the panel beside a call on an unfolded iPhone.',
    screen: '^In call',
    on: TargetPlatform.iOS,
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
    on: TargetPlatform.android,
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
