// The signature that keeps a phone signed in, against the contract's words: a
// server that checks it and finds a different format signs the phone out at the
// first refresh.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/mock_server/es256.dart';

typedef _Signed = ({String by, String key, String message, String signature});

/// One from each maker: the iPhone's own Swift, the Java calls Android's
/// DeviceKeyStore.kt makes, and OpenSSL. Keys made for this and thrown away.
List<_Signed> get _fixtures => [
  for (final f in jsonDecode(
    File('test/fixtures/device_signatures.json').readAsStringSync(),
  ) as List)
    (
      by: f['by'] as String,
      key: f['publicKey'] as String,
      message: f['message'] as String,
      signature: f['signature'] as String,
    ),
];

String _text(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
List<int> _bytes(String text) => base64Url.decode(base64Url.normalize(text));

void main() {
  for (final f in _fixtures) {
    test('${f.by}: ${f.message.split('.').first}', () {
      final key = Es256PublicKey.parse(f.key)!;
      expect(_bytes(f.key), hasLength(91));
      expect(key.verify(f.message, f.signature), isTrue);

      expect(key.verify('${f.message} ', f.signature), isFalse);
      final other = Es256PublicKey.parse(Es256TestKey('other').publicKey)!;
      expect(other.verify(f.message, f.signature), isFalse);

      // The same r and s in every other dress.
      final der = _bytes(f.signature);
      final rLength = der[3];
      List<int> fixed(List<int> n) {
        final v = n.skipWhile((b) => b == 0).toList();
        return [...List.filled(32 - v.length, 0), ...v];
      }

      final raw = [
        ...fixed(der.sublist(4, 4 + rLength)),
        ...fixed(der.sublist(6 + rLength)),
      ];
      expect(raw, hasLength(64));
      final padded = [
        0x30, der[1] + 1, 0x02, rLength + 1, 0, ...der.sublist(4), //
      ];
      for (final wrong in {
        'raw r and s': _text(raw),
        'padding': '${f.signature}==',
        'hex': [for (final b in der) b.toRadixString(16).padLeft(2, '0')]
            .join(),
        'a byte after it': _text([...der, 0]),
        'a longer form of r': _text(padded),
        'nothing': '',
      }.entries) {
        expect(key.verify(f.message, wrong.value), isFalse, reason: wrong.key);
      }
    });
  }

  test('only an SPKI public key is taken', () {
    final good = Es256TestKey('phone').publicKey;
    final der = _bytes(good);
    expect(Es256PublicKey.parse(good), isNotNull);
    for (final wrong in {
      'the point alone, as x963Representation': _text(der.sublist(26)),
      'x and y alone, as rawRepresentation': _text(der.sublist(27)),
      'PEM': '-----BEGIN PUBLIC KEY-----\n${base64.encode(der)}\n',
      'padding': base64Url.encode(der),
      'not on the curve': _text([...der.sublist(0, 90), der[90] ^ 1]),
      'words': 'spki',
    }.entries) {
      expect(Es256PublicKey.parse(wrong.value), isNull, reason: wrong.key);
    }
  });

  test('ordinary base64 is refused', () {
    // One that needs a letter the two alphabets write differently.
    final key = Es256TestKey('phone');
    final (message, signature) = [
      for (var i = 0; i < 40; i++) ('m$i', key.sign('m$i')),
    ].firstWhere((s) => s.$2.contains(RegExp('[-_]')));
    final public = Es256PublicKey.parse(key.publicKey)!;
    expect(public.verify(message, signature), isTrue);
    final ordinary = signature.replaceAll('-', '+').replaceAll('_', '/');
    expect(public.verify(message, ordinary), isFalse);
  });

  test(
    'the iPhone\'s DeviceKeyStore.swift signs as the contract says',
    () async {
      final dir = Directory.systemTemp.createTempSync('vp-device-key');
      addTearDown(() => dir.deleteSync(recursive: true));
      final built = await Process.run('xcrun', [
        'swiftc',
        'ios/Runner/Keys/DeviceKeyStore.swift',
        'test/ios/device_signature/main.swift',
        '-o',
        '${dir.path}/sign',
      ]);
      expect(built.exitCode, 0, reason: '${built.stderr}');
      const ids =
          '0b5e7a52-6d0c-4d8e-9a43-5f1c2b7d9e10.made-up-refresh-token_-'
          '.2026-12-22T11:30:00.123456Z';
      // Enough that r and s both come up short, and with a high first bit.
      final run = await Process.run('${dir.path}/sign', [
        ids,
        'sign-out.$ids',
        for (var i = 0; i < 100; i++) '$i.$ids',
      ]);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      final all = (jsonDecode(run.stdout as String) as List)
          .cast<Map<String, Object?>>();
      expect(all, hasLength(102));
      for (final s in all) {
        final key = Es256PublicKey.parse(s['publicKey']! as String);
        expect(key, isNotNull);
        expect(
          key!.verify(s['message']! as String, s['signature']! as String),
          isTrue,
          reason: '$s',
        );
      }
      // For test/fixtures/device_signatures.json.
      // ignore: avoid_print
      print(jsonEncode(all.take(2).toList()));
    },
    skip: Platform.isMacOS ? false : 'needs a Mac',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
