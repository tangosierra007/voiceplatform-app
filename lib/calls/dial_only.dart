import 'package:call_engine/call_engine.dart' show isEmergencyNumber;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A test build for a session on a lab platform:
/// `--dart-define=VP_DIAL_ONLY=*43,202` calls those numbers and refuses every
/// other, and sends no push token anywhere.
///
/// Off in every build without the define, and always in a release build: the
/// constant is empty there, and `tool/ios/release` refuses the define. On an
/// iPhone the engine holds the same list (`EngineDialOnly.swift`), for calls
/// and transfers that don't start on our screens.
const dialOnlyDefine = 'VP_DIAL_ONLY';

const _built = kReleaseMode ? '' : String.fromEnvironment(dialOnlyDefine);

/// The only numbers this build may call; null when it isn't restricted.
final dialOnlyProvider = Provider<Set<String>?>((_) => parseDialOnly(_built));

/// A list that names no number allows nothing: a typing mistake must not turn
/// the restriction off. Nor may one widen it, so a list with a single entry
/// that is [neverDialled] allows nothing either.
Set<String>? parseDialOnly(String list) {
  if (list.isEmpty) return null;
  final entries = list.split(',').where((n) => n.isNotEmpty);
  if (entries.any(neverDialled)) return {};
  return {
    for (final n in entries)
      if (_dialled(n) case final d when d.isNotEmpty) d,
  };
}

/// Asked after the emergency check, never before it, and never instead of it.
bool mayDial(Set<String>? only, String number) =>
    only == null || (!neverDialled(number) && only.contains(_dialled(number)));

/// What no list can allow: calls stay inside the lab, never to an emergency
/// number, and never to 201, which is reserved there.
/// So it has to look like an extension: up to five digits, no 0 or + in front,
/// and no caller-ID prefix. The same rule as Swift's `EngineDialOnly.isNever`
/// and `tool/ios/dial_list.sh`.
bool neverDialled(String entry) {
  final kept = entry.replaceAll(RegExp(r'\s'), '');
  if (isEmergencyNumber(kept) || kept.contains(RegExp('[^0-9*#]'))) return true;
  final digits = kept.replaceAll(RegExp('[*#]'), '');
  return digits.startsWith('0') ||
      digits == _reservedExtension ||
      digits.length > 5 ||
      kept.startsWith(RegExp(r'183[12]|[#*]31#'));
}

const _reservedExtension = '201';

/// As the engine dials it: digits, `*`, `#` and a leading plus.
String _dialled(String number) {
  final kept = number.trim().replaceAll(RegExp('[^0-9*#+]'), '');
  if (kept.isEmpty) return '';
  return kept[0] + kept.substring(1).replaceAll('+', '');
}
