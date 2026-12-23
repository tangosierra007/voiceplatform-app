// Keeps private details out of this public repo (task 3671, after the
// platform's tests/docs/docs-privacy.test.ts). Three checks; a hit is
// reported as file:line and its kind only, never the value.
//
// - Email, in docs: every tracked file under docs/ and every tracked Markdown
//   file may only name example or reserved-name addresses (example.com,
//   example.org, example.net, .example, .test, .invalid, .localhost), GitHub's
//   no-reply addresses, the commit trailer's no-reply address, and the
//   project's own public role address (support, on the project's domain).
// - Private host names, in every tracked text file: lab machine names of the
//   form dev-N, and names under private DNS suffixes (.lan, .internal,
//   .home.arpa, .localdomain, .ts.net). Say "the test host".
// - Edge ban numbers, in every tracked text file (follow-up 478): near a
//   word for the edge's ban, no count of failures or tries, no time window,
//   and no ban-tool settings. Say "the edge bans an address after repeated
//   failed sign-ins". The app's own retry rule (SipRetry) is the app's code
//   and may be described; it never sits next to "ban".
//
// Phone numbers are checked by tool/check_phone_numbers.dart (secret-scan's
// phone-numbers job), IPv4 in docs by test/tool/docs_ipv4_test.dart, keys and
// tokens by gitleaks, and commit identities by secret-scan. Test strings that
// look real are built from parts, and this file doesn't scan itself.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _self = 'test/tool/docs_privacy_test.dart';

bool _isDoc(String path) => path.startsWith('docs/') || path.endsWith('.md');

final _email = RegExp(
    r'(?<![\w.+-])([A-Za-z0-9][\w.+-]*)@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,})(?![\w-])');

const _ownDomain = 'voiceplatform.com.au';
const _ownRoles = {'support'};
// No-reply and Git service addresses, as "local domain".
const _serviceAddresses = {
  'noreply github.com',
  'git github.com',
  'noreply anthropic.com',
};
final _reservedDomain = RegExp(
    r'(^|\.)(example\.(com|org|net)|example|test|invalid|localhost)$');

bool isAllowedDocEmail(String local, String domain) {
  final l = local.toLowerCase();
  final d = domain.toLowerCase();
  if (d == _ownDomain && _ownRoles.contains(l)) return true;
  if (_serviceAddresses.contains('$l $d')) return true;
  if (d == 'users.noreply.github.com') return true;
  return _reservedDomain.hasMatch(d);
}

final _hostName = RegExp(
    r'\b(?:dev-\d+|[a-z0-9-]+\.(?:lan|internal|home\.arpa|localdomain|ts\.net))\b',
    caseSensitive: false);

final _banWord =
    RegExp(r'\b(?:bans?|banned|banning|fail2ban|jail)\b', caseSensitive: false);
const _num = r'(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten|eleven'
    r'|twelve|fifteen|twenty|thirty|sixty)';
final _banNumber = RegExp(
    '\\b$_num\\s+(?:failures?|failed|attempts?|tries|sign-?ins?|refusals?'
    '|minutes?|mins?|hours?|seconds?|secs?)\\b'
    '|\\b$_num\\s+in\\s+$_num\\b'
    '|\\b(?:maxretry|findtime|bantime)\\b',
    caseSensitive: false);
final _banAt = RegExp('\\b(?:bans?|banned|banning)\\s+(?:at|after)\\s+$_num\\b',
    caseSensitive: false);

/// "file:line: kind" for every private detail in [text].
List<String> privacyHits(String path, String text) {
  final hits = <String>[];
  final lines = text.split('\n');
  for (var n = 0; n < lines.length; n++) {
    final line = lines[n];
    final at = '$path:${n + 1}';
    if (_isDoc(path)) {
      for (final m in _email.allMatches(line)) {
        if (!isAllowedDocEmail(m.group(1)!, m.group(2)!)) {
          hits.add('$at: email');
        }
      }
    }
    if (_hostName.hasMatch(line)) hits.add('$at: private host name');
    if (_banAt.hasMatch(line)) {
      hits.add('$at: edge ban number');
      continue;
    }
    for (final m in _banWord.allMatches(line)) {
      final from = m.start < 60 ? 0 : m.start - 60;
      final to = m.end + 60 > line.length ? line.length : m.end + 60;
      if (_banNumber.hasMatch(line.substring(from, to))) {
        hits.add('$at: edge ban number');
        break;
      }
    }
  }
  return hits;
}

List<String> _tracked() {
  final r = Process.runSync('git', ['ls-files', '-z']);
  return (r.stdout as String).split('\x00').where((p) => p.isNotEmpty).toList();
}

void main() {
  test('emails in docs: only example, reserved, no-reply and our role address',
      () {
    expect(privacyHits('a.md', 'mail someone@example.com or x@y.example'),
        isEmpty);
    expect(privacyHits('a.md', 'a@b.test, c@d.invalid and e@f.localhost'),
        isEmpty);
    expect(privacyHits('a.md', 'Co-Authored-By: X <noreply@' 'anthropic.com>'),
        isEmpty);
    expect(privacyHits('a.md', '1+x@users.noreply.github.com'), isEmpty);
    expect(privacyHits('a.md', 'Contact support@$_ownDomain.'), isEmpty);
    expect(privacyHits('a.md', 'x\nsomeone@' 'outlook.com'), ['a.md:2: email']);
    expect(privacyHits('a.md', 'a.person@$_ownDomain'), ['a.md:1: email']);
    // Code isn't a doc: Kotlin's this@Label and scrubber fixtures pass.
    expect(privacyHits('A.kt', 'this@' 'LinphoneEngine.log(m)'), isEmpty);
  });

  test('private host names anywhere', () {
    expect(privacyHits('a.md', 'runs on the test host'), isEmpty);
    expect(privacyHits('a.dart', 'devices, dev-ops, my.lane'), isEmpty);
    expect(privacyHits('a.md', 'ssh to dev-' '3'), ['a.md:1: private host name']);
    expect(privacyHits('a.kt', '// on box.' 'home.arpa'),
        ['a.kt:1: private host name']);
    expect(privacyHits('a.md', 'build.' 'lan and box.' 'internal'),
        ['a.md:1: private host name']);
  });

  test('edge ban numbers anywhere (follow-up 478)', () {
    expect(
        privacyHits('a.md',
            'the edge bans an address after repeated failed sign-ins'),
        isEmpty);
    expect(privacyHits('a.dart', 'at most two refusals in any 30 minutes'),
        isEmpty);
    expect(
        privacyHits('a.kt',
            '"one at 0, then one a minute: enough for the edge to ban it"'),
        isEmpty);
    expect(privacyHits('a.md', 'a banner shows'), isEmpty);
    expect(privacyHits('a.md', 'the edge bans after 7 failed ' 'sign-ins'),
        ['a.md:1: edge ban number']);
    expect(privacyHits('a.md', 'banned for nine ' 'hours'),
        ['a.md:1: edge ban number']);
    expect(privacyHits('a.md', "edge's 3 in 20 means a " 'ban'),
        ['a.md:1: edge ban number']);
    expect(privacyHits('a.md', 'the edge bans at ' 'four'),
        ['a.md:1: edge ban number']);
    expect(privacyHits('a.kt', '// fail2ban: max' 'retry = 4'),
        ['a.kt:1: edge ban number']);
  });

  test('no private detail in this public repo', () {
    final bad = <String>[];
    for (final path in _tracked()) {
      if (path == _self) continue;
      final f = File(path);
      if (!f.existsSync()) continue;
      final bytes = f.readAsBytesSync();
      if (bytes.take(8192).contains(0)) continue; // binary
      bad.addAll(privacyHits(path, utf8.decode(bytes, allowMalformed: true)));
    }
    expect(bad, isEmpty,
        reason: 'Use an example address, "the test host", or "the edge bans '
            'an address after repeated failed sign-ins".');
  });
}
