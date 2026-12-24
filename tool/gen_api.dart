// Regenerates the API client in lib/api/ from contracts/app-api.openapi.yaml.
//
//   dart run tool/gen_api.dart
//
// 1. Reads the contract and names its inline enum parameters (see
//    [normaliseContract]); writes the result to .dart_tool/vp_api/ as JSON.
// 2. swagger_parser (options in tool/api/swagger_parser.yaml) writes the
//    Retrofit clients and json_serializable models.
// 3. build_runner writes their .g.dart parts.
//
// Never edit lib/api/ by hand; change the contract (through mobile-lead) and
// run this again. Hand-written code that uses the client lives in lib/net/.
import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

const contractPath = 'contracts/app-api.openapi.yaml';
const normalisedPath = '.dart_tool/vp_api/app-api.openapi.json';
const configPath = 'tool/api/swagger_parser.yaml';

Future<void> main() async {
  final contract = loadYaml(File(contractPath).readAsStringSync());
  final normalised = normaliseContract(
    _plain(contract) as Map<String, Object?>,
  );
  File(normalisedPath)
    ..createSync(recursive: true)
    ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(normalised));

  final api = Directory('lib/api');
  if (api.existsSync()) api.deleteSync(recursive: true);
  await _run(['run', 'swagger_parser', '-f', configPath]);
  await _run(['run', 'build_runner', 'build', '--delete-conflicting-outputs']);
  _silenceGeneratorWarnings(api);
  _passErrorLogger(api);
  await _readEachEntry(api);
}

/// Lists of entries are read with `readEach` (lib/net/read_each.dart): one entry
/// the app can't read is left out and the rest stay. The generators read a list
/// in one go and have no option for this. Lists of plain values (a waveform, the
/// devices that ring) stay whole: with one left out they would be wrong.
Future<void> _readEachEntry(Directory api) async {
  final inModel = RegExp(
    r"\((json\['\w+'\] as List<dynamic>)(\??)\)\s*\??\.map\(\s*"
    r'\((\w+)\) =>\s*(\w+)\.fromJson\(\s*\3 as Map<String, dynamic>,?\s*\),?\s*'
    r'\)\s*\.toList\(\)',
  );
  final inClient = RegExp(
    r'(_result\.data!)\s*\.map\(\s*'
    r'\(dynamic (\w+)\) =>\s*(\w+)\.fromJson\(\s*\2 as Map<String, dynamic>,?\s*\),?\s*'
    r'\)\s*\.toList\(\)',
  );
  final changed = <String>[];
  for (final f in api.listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.g.dart')) continue;
    final src = f.readAsStringSync();
    final out = src
        .replaceAllMapped(
          inModel,
          (m) => m[2]!.isEmpty
              ? 'readEach(${m[1]}, ${m[4]}.fromJson)'
              : 'readEachIfSent(${m[1]}?, ${m[4]}.fromJson)',
        )
        .replaceAllMapped(
          inClient,
          (m) => 'readEach(${m[1]}, ${m[3]}.fromJson)',
        );
    if (out == src) continue;
    f.writeAsStringSync(out);
    changed.add(f.path);
    // The .g.dart is a part of this one, whose imports it shares.
    final library = File(f.path.replaceFirst('.g.dart', '.dart'));
    final lines = library.readAsStringSync();
    final last = RegExp(r"import 'package:[^\n]*\n").allMatches(lines).last;
    library.writeAsStringSync(
      lines.replaceRange(
        last.end,
        last.end,
        "\nimport '../../net/read_each.dart';\n",
      ),
    );
  }
  if (changed.isEmpty) {
    stderr.writeln('no list found to read entry by entry: _readEachEntry');
    exit(1);
  }
  await _run(['format', ...changed]);
}

/// Retrofit's clients tell a [ParseErrorLogger] of an answer they can't read,
/// but swagger_parser's factories and root client have no way to give them one
/// (lib/net/api_log.dart).
void _passErrorLogger(Directory api) {
  const type = 'ParseErrorLogger? errorLogger';
  for (final f in api.listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
    final src = f.readAsStringSync();
    final out = f.path.endsWith('app_api.dart')
        ? src
              .replaceFirst(
                "import 'package:dio/dio.dart';\n",
                "import 'package:dio/dio.dart';\n"
                    "import 'package:retrofit/retrofit.dart';\n",
              )
              .replaceFirst(
                '    String? baseUrl,\n  })  : _dio = dio,\n',
                '    String? baseUrl,\n    $type,\n  })  : _dio = dio,\n'
                    '        _errorLogger = errorLogger,\n',
              )
              .replaceFirst(
                '  final String? _baseUrl;\n',
                '  final String? _baseUrl;\n'
                    '  final ParseErrorLogger? _errorLogger;\n',
              )
              .replaceAll(
                'baseUrl: _baseUrl)',
                'baseUrl: _baseUrl, errorLogger: _errorLogger)',
              )
        : src.replaceAllMapped(
            RegExp(r'(factory \w+Client\(Dio dio, \{String\? baseUrl)\}'),
            (m) => '${m[1]}, $type}',
          );
    if (out != src) f.writeAsStringSync(out);
  }
}

/// swagger_parser names an inline enum parameter after the parameter alone,
/// so `GET /voicemail/messages?status=` became a `Status` enum that replaced
/// the contract's `Status` schema. Each inline enum parameter is given a
/// component schema named after its path and parameter instead (for example
/// `VoicemailMessagesStatus`). Only names change; the wire format is the same.
Map<String, Object?> normaliseContract(Map<String, Object?> doc) {
  final components = (doc['components'] as Map<String, Object?>?) ?? {};
  final schemas = (components['schemas'] as Map<String, Object?>?) ?? {};
  final byValues = <String, String>{};
  final paths = doc['paths'] as Map<String, Object?>;
  for (final MapEntry(key: path, value: item) in paths.entries) {
    for (final op in (item as Map<String, Object?>).values) {
      if (op is! Map<String, Object?>) continue;
      for (final p in (op['parameters'] as List<Object?>?) ?? const []) {
        if (p is! Map<String, Object?>) continue;
        final schema = p['schema'];
        if (schema is! Map<String, Object?> || schema['enum'] == null) continue;
        final key = '${p['name']}:${jsonEncode(schema['enum'])}';
        final name = byValues[key] ??= _pascal([
          for (final seg in path.split('/'))
            if (seg.isNotEmpty && !seg.startsWith('{')) seg,
          p['name'] as String,
        ]);
        final defaultValue = schema['default'];
        schemas.putIfAbsent(name, () => {...schema}..remove('default'));
        p['schema'] = {
          r'$ref': '#/components/schemas/$name',
          'default': ?defaultValue,
        };
      }
    }
  }
  components['schemas'] = schemas;
  doc['components'] = components;
  return doc;
}

String _pascal(List<String> words) => words
    .expand((w) => w.split(RegExp(r'[-_]')))
    .where((w) => w.isNotEmpty)
    .map((w) => w[0].toUpperCase() + w.substring(1))
    .join();

Object? _plain(Object? y) => switch (y) {
  YamlMap m => {for (final e in m.entries) '${e.key}': _plain(e.value)},
  YamlList l => [for (final v in l) _plain(v)],
  _ => y,
};

/// swagger_parser's enums carry casts the analyzer flags; its own
/// `ignore_for_file` line covers lints only, so the warning is added to it.
void _silenceGeneratorWarnings(Directory api) {
  const marker = '// ignore_for_file: type=lint';
  for (final f in api.listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.dart')) continue;
    final src = f.readAsStringSync();
    if (src.contains(marker) && !src.contains('unnecessary_cast')) {
      f.writeAsStringSync(
        src.replaceFirst(marker, '$marker, unnecessary_cast'),
      );
    }
  }
}

Future<void> _run(List<String> args) async {
  final p = await Process.start(
    Platform.resolvedExecutable,
    args,
    mode: ProcessStartMode.inheritStdio,
  );
  final code = await p.exitCode;
  if (code != 0) {
    stderr.writeln('dart ${args.join(' ')} failed with $code');
    exit(code);
  }
}
