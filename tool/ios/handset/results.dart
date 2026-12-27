// A run's results table, as the Results section of
// docs/mobile-ios-handset-tests.md asks: item, time, pass or fail, evidence.
import 'devices.dart';

class SuiteResult {
  const SuiteResult({
    required this.item,
    required this.name,
    required this.at,
    required this.passed,
    this.shots = const [],
    this.error,
  });

  /// The handset script's item, for example `6` or `F1`.
  final String item;
  final String name;

  /// When it started, `HH:MM:SS`.
  final String at;
  final bool passed;
  final List<String> shots;

  /// The failure's first line.
  final String? error;

  static final _title = RegExp(r'^\[([A-Z]?\d{1,2})\] (.+)$');

  /// `[6] Hold and resume` as (`6`, `Hold and resume`). flutter_test adds
  /// ` (variant: ...)` to the names of some tests; it goes.
  static (String, String)? splitTitle(String title) {
    final m = _title.firstMatch(
      title.replaceFirst(RegExp(r' \(variant: [^)]*\)$'), ''),
    );
    return m == null ? null : (m[1]!, m[2]!);
  }

  static SuiteResult fromJson(Map<String, Object?> j) {
    final title = j['title'];
    final split = title is String ? splitTitle(title) : null;
    if (split == null) throw FormatException('Not a suite result: $title');
    return SuiteResult(
      item: split.$1,
      name: split.$2,
      at: j['at'] as String? ?? '--:--:--',
      // Anything but a clear pass is a fail.
      passed: j['passed'] == true,
      shots: [...?(j['shots'] as List?)?.cast<String>()],
      error: j['error'] as String?,
    );
  }
}

/// 1 to 20, then the lettered sections.
int compareItems(String a, String b) {
  (String, int) key(String s) => (
    s.replaceAll(RegExp(r'\d'), ''),
    int.parse(s.replaceAll(RegExp(r'\D'), '')),
  );
  final (al, an) = key(a);
  final (bl, bn) = key(b);
  return al != bl ? al.compareTo(bl) : an.compareTo(bn);
}

String _cell(String s) =>
    s.replaceAll(RegExp(r'\s+'), ' ').replaceAll('|', r'\|').trim();

/// What the script automates against the mock server, and what it leaves.
const coverageNote =
    'Run against the mock server and the fake engine, in a debug build. A '
    "pass is a quick check of the app's own screens and never replaces the "
    'TestFlight run: no real call, push, sound, sign-in link or permission '
    'prompt was tested. Not covered at all: 2 (the link), 4, 5, 16, 19, 20, '
    'F, M, N, R1, R3 to R6 and C.';

String resultsMarkdown({
  required List<SuiteResult> results,
  required HandsetDevice device,
  required String appVersion,
  required String commit,
  required String date,
  required List<String> crashes,
  String? runFailure,
}) {
  final rows = [...results]
    ..sort((a, b) {
      final i = compareItems(a.item, b.item);
      return i != 0 ? i : a.at.compareTo(b.at);
    });
  final failed = rows.where((r) => !r.passed).length;
  return [
    '# iPhone handset run, $date',
    '',
    '- **App:** $appVersion, commit $commit, debug build',
    '- **Phone:** ${_cell(device.name)}${device.simulator ? ' simulator' : ''}',
    '- **iOS:** ${device.os}',
    '- **Platform:** the mock server in tool/mock_server',
    '- **Apple push service:** none',
    '- **Result:** ${rows.length - failed} passed, $failed failed'
        '${runFailure == null ? '' : '. **The run did not finish:** ${_cell(runFailure)}'}',
    '- **Crash logs:** ${crashes.isEmpty ? 'none' : crashes.map(_cell).join(', ')}',
    '',
    coverageNote,
    '',
    '| Item | Test | Time | Result | Evidence |',
    '|---|---|---|---|---|',
    for (final r in rows)
      '| ${r.item} | ${_cell(r.name)} | ${r.at} | '
          '${r.passed ? 'Pass' : '**Fail**'} | '
          '${[if (r.error != null) _cell(r.error!), ...r.shots].join('<br>')} |',
    '',
  ].join('\n');
}
