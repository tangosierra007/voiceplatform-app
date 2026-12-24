// Faults found on iOS that are not fixed yet, by their number in
// docs/ios/SCREENS.md. The tests pass with these and fail with any other.
// Once one is fixed the run prints so: take its line out here, or the tests
// can't tell if it comes back.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ios_checks.dart';

class KnownFault {
  const KnownFault(this.id, this.kind, this.what, {this.screen = ''});

  /// The number in SCREENS.md.
  final String id;
  final String kind;

  /// Patterns for [Finding.what] and the screen's name.
  final String what;
  final String screen;

  bool covers(String name, Finding f) =>
      f.kind == kind &&
      RegExp(what).hasMatch(f.what) &&
      RegExp(screen).hasMatch(name);
}

const knownLayoutFaults = <KnownFault>[
  KnownFault('S15', Kind.unsafe, r'^Me$'),
];

String? knownLayoutFault(String screen, Finding f) =>
    knownLayoutFaults.where((k) => k.covers(screen, f)).firstOrNull?.id;

/// The same for how a screen behaves (behaviour_test.dart).
const knownBehaviourFaults = <String>{'S16'};

/// Checks [body], which fails today if [id] is a known fault. Once it passes,
/// says so without failing: the fixes land on other branches.
Future<void> unlessKnown(String id, FutureOr<void> Function() body) async {
  if (!knownBehaviourFaults.contains(id)) return await body();
  try {
    await body();
  } on TestFailure {
    return;
  }
  sayFixed(id);
}

void sayFixed(String id) => printOnce(
  '$id passes here: if it does everywhere, take it out of known_faults.dart '
  'and docs/ios/SCREENS.md.',
);

final _said = <String>{};
void printOnce(String line) {
  if (_said.add(line)) debugPrint(line);
}
