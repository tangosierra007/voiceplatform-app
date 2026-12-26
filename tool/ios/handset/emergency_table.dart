// The shared emergency-number table as Dart, for the suites: a phone can't
// read the repo's files. The table itself stays the one in vp_linphone.
//
//   dart tool/ios/handset/handset.dart emergency-table
const emergencyTableSource =
    'packages/vp_linphone/test/fixtures/emergency_numbers.txt';
const emergencyTableDart = 'integration_test/support/emergency_table.g.dart';

/// (is it an emergency number, how it was written) for each line.
List<(bool, String)> parseEmergencyTable(String text) => [
  for (final line in text.split(RegExp(r'\r?\n')))
    if (line.isNotEmpty && !line.startsWith('#'))
      switch (line.split('\t')) {
        ['E', final form] => (true, form),
        ['N', final form] => (false, form),
        _ => throw FormatException('Not a line of the emergency table', line),
      },
];

String _literal(String s) {
  final out = StringBuffer("'");
  for (final r in s.runes) {
    out.write(
      r >= 0x20 && r < 0x7f && r != 0x27 && r != 0x24 && r != 0x5c
          ? String.fromCharCode(r)
          : '\\u{${r.toRadixString(16)}}',
    );
  }
  return (out..write("'")).toString();
}

String emergencyTableAsDart(String text) {
  final table = parseEmergencyTable(text);
  String list(bool emergency) => [
    for (final (e, form) in table)
      if (e == emergency) '  ${_literal(form)},',
  ].join('\n');
  return '''
// Generated from $emergencyTableSource.
// Don't edit: dart tool/ios/handset/handset.dart emergency-table
// dart format off

const emergencyForms = [
${list(true)}
];

const otherForms = [
${list(false)}
];
''';
}
