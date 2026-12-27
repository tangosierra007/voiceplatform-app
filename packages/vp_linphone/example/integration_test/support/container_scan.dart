import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Looks for secrets in every file under a folder: the app's own container on a
/// phone. Reports the names of files, never what was found in them.
final class ContainerScan {
  ContainerScan(Map<String, String> secrets) {
    secrets.forEach((name, value) {
      if (value.length < 6) throw ArgumentError('$name is too short to look for');
      _needles[name] = formsOf(value);
    });
  }

  final Map<String, List<List<int>>> _needles = {};

  /// How a value may be written: UTF-8, UTF-16 either way round (binary plists use
  /// it), hex, and base64 at each of the three places it can start in a longer text.
  static List<List<int>> formsOf(String value) {
    final bytes = utf8.encode(value);
    final units = value.codeUnits;
    final hex = [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
    return [
      bytes,
      [
        for (final u in units) ...[u & 0xff, u >> 8],
      ],
      [
        for (final u in units) ...[u >> 8, u & 0xff],
      ],
      ascii.encode(hex),
      ascii.encode(hex.toUpperCase()),
      for (var before = 0; before < 3; before++) ..._base64Inside(bytes, before),
    ];
  }

  /// The characters of the base64 that depend on [bytes] alone, when [before]
  /// other bytes come first.
  static List<List<int>> _base64Inside(List<int> bytes, int before) {
    final text = base64.encode([...List.filled(before, 0), ...bytes]);
    final first = before == 0 ? 0 : before + 1;
    final last = (before + bytes.length) * 8 ~/ 6;
    final part = text.substring(first, last);
    return [ascii.encode(part), ascii.encode(part.replaceAll('+', '-').replaceAll('/', '_'))];
  }

  Future<ScanResult> run(Directory root) async {
    final found = <String>{};
    final unread = <String>[];
    var files = 0;
    // Not followed: a link may lead out of the container.
    final entries = root.list(recursive: true, followLinks: false).handleError((Object e) {
      unread.add(e is FileSystemException ? _short(root, e.path ?? '?') : '?');
    });
    await for (final entry in entries) {
      // The name can carry a secret as well as the contents.
      _look(utf8.encode(_short(root, entry.path)), 'the name of ${_short(root, entry.parent.path)}/...', found);
      if (entry is! File) continue;
      try {
        _look(await entry.readAsBytes(), _short(root, entry.path), found);
        files++;
      } on FileSystemException {
        // Gone since the listing is fine; there and unreadable is not.
        if (entry.existsSync()) unread.add(_short(root, entry.path));
      }
    }
    return ScanResult(files: files, found: found.toList()..sort(), unread: unread);
  }

  void _look(List<int> data, String where, Set<String> found) {
    _needles.forEach((name, forms) {
      if (forms.any((f) => containsBytes(data, f))) found.add('$name in $where');
    });
  }

  static String _short(Directory root, String path) =>
      path.startsWith(root.path) ? '.${path.substring(root.path.length)}' : path;
}

final class ScanResult {
  const ScanResult({required this.files, required this.found, required this.unread});
  final int files;
  final List<String> found;

  /// iOS keeps a few folders of its own in the container that the app can't open.
  final List<String> unread;
}

bool containsBytes(List<int> data, List<int> needle) {
  final d = data is Uint8List ? data : Uint8List.fromList(data);
  final last = d.length - needle.length;
  outer:
  for (var i = 0; i <= last; i++) {
    if (d[i] != needle[0]) continue;
    for (var j = 1; j < needle.length; j++) {
      if (d[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}
