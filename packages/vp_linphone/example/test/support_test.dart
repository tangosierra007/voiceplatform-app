// The integration tests' own helpers, which need no phone.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/support/container_scan.dart';
import '../integration_test/support/emergency_forms.dart';

void main() {
  test('the emergency forms are the shared table, all of it', () {
    final table = [
      for (final line in File('../test/fixtures/emergency_numbers.txt').readAsLinesSync())
        if (line.startsWith('E\t')) line.substring(2),
    ];
    expect(table, isNotEmpty);
    expect(emergencyForms, table);
  });

  group('container scan', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('scan'));
    tearDown(() => root.deleteSync(recursive: true));

    const secret = 'pä55-word/+x';
    final scan = ContainerScan({'the password': secret});

    test('finds every form, wherever it starts', () async {
      final utf16 = [
        for (final u in secret.codeUnits) ...[u >> 8, u & 0xff],
      ];
      final forms = <String, List<int>>{
        'plain': utf8.encode('x=$secret;'),
        'utf16be': [7, ...utf16],
        'utf16le': [
          for (final u in secret.codeUnits) ...[u & 0xff, u >> 8],
        ],
        'hex': utf8.encode([for (final b in utf8.encode(secret)) b.toRadixString(16).padLeft(2, '0')].join()),
        for (var i = 0; i < 6; i++) 'base64-$i': utf8.encode(base64.encode(utf8.encode('${'u' * i}$secret:tail'))),
        for (var i = 0; i < 6; i++) 'url-$i': utf8.encode(base64Url.encode(utf8.encode('${'u' * i}$secret:tail'))),
      };
      for (final MapEntry(key: name, value: bytes) in forms.entries) {
        final file = File('${root.path}/deep/$name')..createSync(recursive: true);
        file.writeAsBytesSync(bytes);
        expect((await scan.run(root)).found, ['the password in ./deep/$name'], reason: name);
        file.deleteSync();
      }
    });

    test('says nothing about other files, and never prints the secret', () async {
      File('${root.path}/other').writeAsStringSync('pä55-word');
      File('${root.path}/x-$_marker').createSync();
      expect((await scan.run(root)).found, isEmpty);
      final byName = await ContainerScan({'a marker': _marker}).run(root);
      expect(byName.found, hasLength(1));
      expect(byName.found.single, isNot(contains(_marker)));
      expect(byName.files, 2);
    });

    test('refuses a secret too short to mean anything', () {
      expect(() => ContainerScan({'pin': '1234'}), throwsArgumentError);
    });
  });
}

const _marker = 'marker-7f3k9q';
