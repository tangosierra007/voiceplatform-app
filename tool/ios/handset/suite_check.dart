// Reads the suites' source before anything is built. The tests' own guard
// (integration_test/support/launcher_guard.dart) works while they run; this
// one stops a suite that would go round it.
import 'dart:io';

/// Only the harness starts the app, because only it puts the recording
/// launcher in. The guard names the real channels to block them.
const _allowed = {
  'VoicePlatformApp(': {'support/real_app.dart'},
  'tel:': {'support/launcher_guard.dart', 'launcher_guard_test.dart'},
};

final _never = {
  'the app\'s own main()': RegExp(r'''voiceplatform_app/main\.dart'''),
  'a real launcher': RegExp(r'\b(Android|Ios|IOS)PhoneLauncher\b'),
  'the launcher provider': RegExp(r'\bphoneLauncherProvider\b'),
  'a link opener': RegExp(r'\b(url_launcher|android_intent_plus|launchUrl)\b'),
  'the real engine': RegExp(r'\bVpLinphoneEngine\b'),
};

const _neverAllowedIn = {
  'the launcher provider': {'support/real_app.dart'},
  // Their channel names, to block them.
  'a link opener': {'support/launcher_guard.dart'},
};

/// What is wrong with the suites in [dir], one line each; empty when nothing.
List<String> checkSuites(Directory dir) {
  final out = <String>[];
  final files = dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'));
  if (files.isEmpty) return ['${dir.path}: no suites'];
  for (final f in files) {
    final name = f.path.substring(dir.path.length + 1).replaceAll(r'\', '/');
    // Comments may name what the code may not use.
    final code = f
        .readAsLinesSync()
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');
    for (final MapEntry(key: text, value: files) in _allowed.entries) {
      if (code.contains(text) && !files.contains(name)) {
        out.add('$name: "$text" belongs in ${files.join(' or ')} only');
      }
    }
    for (final MapEntry(key: what, value: re) in _never.entries) {
      if (re.hasMatch(code) && !(_neverAllowedIn[what] ?? {}).contains(name)) {
        out.add('$name: uses $what');
      }
    }
  }
  return out;
}
