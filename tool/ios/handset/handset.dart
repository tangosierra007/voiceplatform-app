// What run.sh asks of Dart: choosing the device, reading what xcrun wrote, and
// writing the results. dart: libraries only, so `dart tool/ios/handset/...`
// runs without a build.
//
//   check-suites                              refuse a suite that could dial
//   pick-simulator <devices.json> [name|udid] print a device as shell variables
//   pick-iphone <devices.json> [udid]
//   app-installed <apps.json> <bundle id>     print yes or no
//   crash-logs <files.json>                   print the app's crash logs
//   report <out dir> <started>                results.md, contact-sheet.html
//   emergency-table                           write the suites' copy of it
import 'dart:convert';
import 'dart:io';

import 'contact_sheet.dart';
import 'devices.dart';
import 'emergency_table.dart';
import 'results.dart';
import 'suite_check.dart';

void main(List<String> args) {
  try {
    exitCode = _run(args);
  } on NoDevice catch (e) {
    stderr.writeln(e);
    exitCode = 3;
  } on FileSystemException catch (e) {
    stderr.writeln(e);
    exitCode = 3;
  } on FormatException catch (e) {
    stderr.writeln('Not what was expected: ${e.message}');
    exitCode = 3;
  }
}

int _run(List<String> args) {
  String read(String path) => File(path).readAsStringSync();
  switch (args) {
    case ['check-suites']:
      final wrong = checkSuites(Directory('integration_test'));
      wrong.forEach(stderr.writeln);
      return wrong.isEmpty ? 0 : 1;
    case ['pick-simulator', final file, ...final want]:
      _printDevice(pickSimulator(read(file), want: want.firstOrNull));
    case ['pick-iphone', final file, ...final want]:
      _printDevice(pickIphone(read(file), want: want.firstOrNull));
    case ['app-installed', final file, final id]:
      stdout.writeln(appInstalled(read(file), id) ? 'yes' : 'no');
    case ['crash-logs', final file]:
      crashLogs(read(file)).forEach(stdout.writeln);
    case ['report', final out, final started]:
      return _report(Directory(out), started);
    case ['emergency-table']:
      File(emergencyTableDart)
          .writeAsStringSync(emergencyTableAsDart(read(emergencyTableSource)));
    default:
      stderr.writeln(
        'Unknown: ${args.join(' ')}. See the top of handset.dart.',
      );
      return 64;
  }
  return 0;
}

/// For `eval` in run.sh. Everything is quoted: a simulator can have any name.
void _printDevice(HandsetDevice d) {
  String quoted(String s) => "'${s.replaceAll("'", r"'\''")}'";
  stdout
    ..writeln('UDID=${quoted(d.udid)}')
    ..writeln('DEVICE_NAME=${quoted(d.name)}')
    ..writeln('DEVICE_OS=${quoted(d.os)}')
    ..writeln('BOOTED=${d.booted ? 1 : 0}')
    ..writeln('DEVICE_JSON=${quoted(jsonEncode(d.toJson()))}');
}

/// From what the driver and run.sh left in [out]: results.json, shots/,
/// device.json and crashes/. Exit code 1 unless everything passed.
int _report(Directory out, String started) {
  File inOut(String name) => File('${out.path}/$name');
  final results = <SuiteResult>[];
  String? failure;
  if (inOut('results.json').existsSync()) {
    final list = jsonDecode(inOut('results.json').readAsStringSync()) as List;
    results.addAll([
      for (final r in list) SuiteResult.fromJson(r as Map<String, Object?>),
    ]);
    if (results.isEmpty) failure = 'No suite reported.';
  } else {
    failure = 'The suites sent no results. See flutter.log.';
  }
  List<String> names(String dir) {
    final d = Directory('${out.path}/$dir');
    return d.existsSync()
        ? (d.listSync().map((f) => f.uri.pathSegments.last).toList()..sort())
        : [];
  }

  String git(List<String> args) =>
      '${Process.runSync('git', args).stdout}'.trim();
  final version = RegExp(
    r'^version:\s*(\S+)',
    multiLine: true,
  ).firstMatch(File('pubspec.yaml').readAsStringSync());
  final crashes = names('crashes');
  final changed = git(['status', '--porcelain', '--untracked-files=no']);
  inOut('results.md').writeAsStringSync(
    resultsMarkdown(
      results: results,
      device: HandsetDevice.fromJson(
        jsonDecode(inOut('device.json').readAsStringSync())
            as Map<String, Object?>,
      ),
      appVersion: version?[1] ?? '?',
      commit:
          '${git(['rev-parse', '--short', 'HEAD'])}'
          '${changed.isEmpty ? '' : ' with local changes'}',
      date: started,
      crashes: crashes,
      runFailure: failure,
    ),
  );
  inOut('contact-sheet.html')
      .writeAsStringSync(contactSheetHtml(names('shots')));
  final failed = results.where((r) => !r.passed).length;
  stdout.writeln(
    failure ?? '${results.length - failed} passed, $failed failed.',
  );
  return failure == null && failed == 0 && crashes.isEmpty ? 0 : 1;
}
