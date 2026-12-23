// Keeps real IPv4 addresses out of the docs (task 3569): every tracked file
// under docs/ and every tracked Markdown file may only name addresses from
// the documentation ranges (RFC 5737: 192.0.2.0/24, 198.51.100.0/24,
// 203.0.113.0/24), loopback (127.0.0.0/8), or the Android emulator's alias
// for its host (10.0.2.2). Use a documentation address or a placeholder such
// as <edge-address> instead. A hit is reported by file:line only, never the
// address.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Dotted quads not inside a longer dotted number (a version such as
// 1.2.3.4.5 is not an address).
final _ipv4 = RegExp(r'(?<![\d.])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?!\.?\d)');

bool _isDoc(String path) => path.startsWith('docs/') || path.endsWith('.md');

/// Null when the four parts are not an IPv4 address (a part over 255).
bool? isAllowedDocIpv4(List<int> o) {
  if (o.length != 4 || o.any((v) => v > 255)) return null;
  final [a, b, c, d] = o;
  if (a == 127) return true; // loopback
  if (a == 192 && b == 0 && c == 2) return true; // TEST-NET-1
  if (a == 198 && b == 51 && c == 100) return true; // TEST-NET-2
  if (a == 203 && b == 0 && c == 113) return true; // TEST-NET-3
  if (a == 10 && b == 0 && c == 2 && d == 2) return true; // emulator host
  return false;
}

/// file:line of every address in [text] that is not allowed.
List<String> docIpv4Hits(String path, String text) {
  final hits = <String>[];
  final lines = text.split('\n');
  for (var n = 0; n < lines.length; n++) {
    for (final m in _ipv4.allMatches(lines[n])) {
      final o = [for (var g = 1; g <= 4; g++) int.parse(m.group(g)!)];
      if (isAllowedDocIpv4(o) == false) hits.add('$path:${n + 1}');
    }
  }
  return hits;
}

List<String> _tracked() {
  final r = Process.runSync('git', ['ls-files', '-z']);
  return (r.stdout as String).split('\x00').where((p) => p.isNotEmpty).toList();
}

void main() {
  test('allows only documentation, loopback and emulator addresses', () {
    expect(docIpv4Hits('a.md', 'see 192.0.2.10 and 198.51.100.7'), isEmpty);
    expect(docIpv4Hits('a.md', 'edge 203.0.113.5:5061, local 127.0.0.1'), isEmpty);
    expect(docIpv4Hits('a.md', 'the emulator reaches 10.0.2.2.'), isEmpty);
    expect(docIpv4Hits('a.md', 'version 1.2.3.4.5 and 999.1.1.1'), isEmpty);
    expect(docIpv4Hits('a.md', 'x\nlab 192.168.1.20'), ['a.md:2']);
    expect(docIpv4Hits('a.md', 'host 10.0.2.3'), ['a.md:1']);
    expect(docIpv4Hits('a.md', 'public 8.8.8.8, then 203.0.114.1'),
        ['a.md:1', 'a.md:1']);
  });

  test('no real IPv4 address in docs/ or any Markdown file', () {
    final bad = <String>[];
    for (final path in _tracked()) {
      if (!_isDoc(path)) continue;
      final f = File(path);
      if (!f.existsSync()) continue;
      final bytes = f.readAsBytesSync();
      if (bytes.take(8192).contains(0)) continue; // binary
      bad.addAll(docIpv4Hits(path, String.fromCharCodes(bytes)));
    }
    expect(bad, isEmpty,
        reason: 'Use a documentation address (RFC 5737) or a placeholder.');
  });
}
