// One HTML page with each screenshot beside its artboard's file name, light
// and dark next to each other. It loads nothing from the network.
import 'dart:convert';

import 'artboards.dart';

/// [files] are the PNG names in [shotsDir], which is relative to the page.
String contactSheetHtml(Iterable<String> files, {String shotsDir = 'shots'}) {
  final rows = <(String, String?), ({String? light, String? dark})>{};
  final other = <String>[];
  for (final f in files.toList()..sort()) {
    if (!f.endsWith('.png')) continue;
    final s = ShotName.parse(f.substring(0, f.length - 4));
    if (s == null) {
      other.add(f);
      continue;
    }
    final key = (s.screen, s.detail);
    final row = rows[key] ?? (light: null, dark: null);
    rows[key] = s.dark
        ? (light: row.light, dark: f)
        : (light: f, dark: row.dark);
  }
  final order = [...artboards, ...screensWithoutArtboard];
  final keys = rows.keys.toList()
    ..sort((a, b) {
      final i = order.indexOf(a.$1).compareTo(order.indexOf(b.$1));
      return i != 0 ? i : (a.$2 ?? '').compareTo(b.$2 ?? '');
    });
  final missing = artboards.where((a) => !rows.containsKey((a, null)));

  const esc = HtmlEscape(
    HtmlEscapeMode(escapeLtGt: true, escapeQuot: true, escapeApos: true),
  );
  String image(String? file) {
    if (file == null) return '<p class="none">Not taken</p>';
    final src = esc.convert('$shotsDir/${Uri.encodeComponent(file)}');
    return '<a href="$src"><img src="$src" alt="${esc.convert(file)}" '
        'loading="lazy"></a>';
  }

  String board(String screen, {required bool dark}) {
    final s = ShotName(screen, dark: dark);
    final file = s.artboardFile;
    if (file == null) return 'No artboard';
    return '<code>${esc.convert(file)}</code>'
        '${s.lightArtboardOnly ? ' (drawn in light only)' : ''}';
  }

  String figure(String screen, String? file, {required bool dark}) =>
      '<figure class="${dark ? 'dark' : 'light'}"><figcaption>'
      '${dark ? 'Dark' : 'Light'}: ${board(screen, dark: dark)}</figcaption>'
      '${image(file)}</figure>';

  return [
    '<!DOCTYPE html>',
    '<html lang="en-AU"><head><meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width, initial-scale=1">',
    '<title>iPhone screenshots and artboards</title>',
    '<style>',
    'body{font:15px/1.4 system-ui,sans-serif;margin:24px;background:#fff;color:#14110f}',
    'main{display:grid;grid-template-columns:repeat(auto-fill,minmax(520px,1fr));gap:24px}',
    'section{border:1px solid #d9d3cd;border-radius:12px;padding:16px}',
    'h2{font-size:17px;margin:0 0 12px}',
    '.pair{display:grid;grid-template-columns:1fr 1fr;gap:12px}',
    'figure{margin:0;padding:10px;border-radius:8px}',
    '.light{background:#f3efeb}.dark{background:#14110f;color:#f3efeb}',
    'figcaption{margin-bottom:8px;min-height:3em}',
    'img{width:100%;height:auto;display:block}',
    '.none{padding:40px 0;text-align:center}',
    '</style></head><body>',
    '<h1>iPhone screenshots and artboards</h1>',
    '<p>The artboards are in <code>design/app-screens</code>, 390 x 844.</p>',
    if (missing.isNotEmpty)
      '<p><strong>No screenshot of:</strong> ${missing.join(', ')}</p>',
    '<main>',
    for (final (screen, detail) in keys)
      '<section><h2>${esc.convert(screen)}'
          '${detail == null ? '' : ', ${esc.convert(detail.replaceAll('-', ' '))}'}'
          '</h2><div class="pair">'
          '${figure(screen, rows[(screen, detail)]!.light, dark: false)}'
          '${figure(screen, rows[(screen, detail)]!.dark, dark: true)}'
          '</div></section>',
    for (final f in other)
      '<section><h2>${esc.convert(f)}</h2>${image(f)}</section>',
    '</main></body></html>',
    '',
  ].join('\n');
}
