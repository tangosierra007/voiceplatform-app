// The computer's half of `flutter drive`: takes the results and pictures the
// suites send when they finish and writes them to VP_OUT. run.sh sets it.
import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() {
  final out = Platform.environment['VP_OUT'];
  if (out == null || out.isEmpty) {
    stderr.writeln('Set VP_OUT to the folder for the results.');
    exit(64);
  }
  return integrationDriver(
    timeout: const Duration(minutes: 40),
    // The pictures of a run that failed are the ones that matter.
    writeResponseOnFailure: true,
    responseDataCallback: (data) => _write(Directory(out), data ?? const {}),
  );
}

Future<void> _write(Directory out, Map<String, dynamic> data) async {
  final shots = Directory('${out.path}/shots');
  await shots.create(recursive: true);
  if (data['shots'] case final Map<String, dynamic> pictures) {
    for (final MapEntry(:key, :value) in pictures.entries) {
      // The name comes from the phone: a plain file name and nothing else.
      if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(key)) continue;
      await File('${shots.path}/$key.png')
          .writeAsBytes(base64Decode(value as String));
    }
  }
  if (data['results'] case final List<dynamic> results) {
    await File('${out.path}/results.json').writeAsString(jsonEncode(results));
  }
}
