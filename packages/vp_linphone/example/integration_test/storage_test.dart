// What the engine leaves on the phone and in the log it exports:
// tool/ios/call_tests.sh runs these.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/bench.dart';
import 'support/container_scan.dart';
import 'support/phone.dart';

void main() => benchSuite((phone) {
  const callerId = '+61355501234';

  /// The password, and what digest sign-in makes of it, which is as good as it.
  Map<String, String> secrets() {
    final bench = phone().bench;
    return {
      'the password': bench.password,
      'its digest': '${md5.convert(utf8.encode('${bench.user}:${bench.domain}:${bench.password}'))}',
    };
  }

  Future<ScanResult> scan(Map<String, String> what) async {
    // UserDefaults reach the disk a moment later.
    await Future<void>.delayed(const Duration(seconds: 2));
    final home = (await phone().facts())['home']! as String;
    final result = await ContainerScan(what).run(Directory(home));
    // ignore: avoid_print
    print(
      'container: ${result.files} files read, ${result.unread.length} closed to the app: ${result.unread.join(', ')}',
    );
    return result;
  }

  Future<String> exportedLog() async => utf8.decode(gzip.decode(await phone().engine.exportLastCallLog()));

  benchTest('the scan finds what it looks for', () async {
    const marker = 'scan-marker-7f3k9q';
    final file = File('${Directory.systemTemp.path}/scan_marker.bin');
    for (final form in ContainerScan.formsOf(marker)) {
      file.writeAsBytesSync([1, 2, ...form, 3], flush: true);
      expect((await ContainerScan({'the marker': marker}).run(Directory.systemTemp)).found, hasLength(1));
    }
    file.deleteSync();
  });

  benchTest('signed in and after a call, no credential is on disk', () async {
    expect((await phone().facts())['accountStored'], isTrue, reason: 'the keychain has the account, for a push to use');
    final id = await phone().connect(Dial.callerIdBack, callerId: callerId);
    await phone().audioFlows();
    expect((await scan(secrets())).found, isEmpty, reason: 'during the call');
    await phone().engine.hangup(id);
    await phone().hangUpAll();
    // The call's log goes on for 3 s after it.
    await Future<void>.delayed(const Duration(seconds: 4));
    final result = await scan(secrets());
    expect(result.files, greaterThan(0));
    expect(result.found, isEmpty);
  });

  benchTest('after a call liblinphone has left no file of its own', () async {
    await phone().connect(Dial.echo);
    await phone().audioFlows();
    await phone().hangUpAll();
    await Future<void>.delayed(const Duration(seconds: 2));
    final home = (await phone().facts())['home']! as String;
    final files = [
      await for (final e in Directory(home).list(recursive: true, followLinks: false).handleError((Object _) {}))
        if (e is File) e.path.substring(home.length),
    ]..sort();
    // ignore: avoid_print
    print('files in the container:\n${files.join('\n')}');
    // Its databases (core.cpp), the echo canceller's state, and its own folders.
    final its = RegExp(
      r'/(linphone\.db|call-history\.db|friends\.db|zrtp-secrets\.db|x3dh[^/]*|\.linphone[^/]*)[^/]*$|/linphone/',
    );
    expect(files.where(its.hasMatch), isEmpty);
  });

  benchTest('the exported log has the call and no secret or full number', () async {
    final id = await phone().connect(Dial.callerIdBack, callerId: callerId);
    await phone().audioFlows();
    await phone().engine.sendDtmf(id, '159');
    await phone().hangUpAll();
    final log = await exportedLog();

    // It is a real log, of this call.
    expect(log, contains('outgoing'));
    expect(log, contains('media encryption SRTP, AES_CM_128_HMAC_SHA1_80'));

    for (final MapEntry(key: name, value: secret) in secrets().entries) {
      for (final form in ContainerScan.formsOf(secret)) {
        expect(containsBytes(utf8.encode(log), form), isFalse, reason: '$name is in the log');
      }
    }
    // Not matched by value: the bench removes keys from its trace, so the test never has one.
    expect(RegExp(r'inline:(?!\[scrubbed\])').hasMatch(log), isFalse, reason: 'an SRTP key is in the log');
    expect(RegExp(r'Authorization:\s*Digest', caseSensitive: false).hasMatch(log), isFalse);
    expect(log.contains(Bench.push.prid), isFalse, reason: 'the push token is in the log');
    // A timestamp or an address has no run this long.
    expect(RegExp(r'\d{6,}').hasMatch(log), isFalse, reason: 'a number with 6 or more digits is in the log');
  });

  benchTest('an incoming caller is not in the exported log', () async {
    final id = await phone().rung(Incoming.withHeaders);
    await phone().engine.answer(id);
    await phone().audioFlows();
    await phone().hangUpAll();
    final log = await exportedLog();
    for (final number in [SentHeaders.number, SentHeaders.called]) {
      expect(log.contains(number.substring(1)), isFalse, reason: 'a full number is in the log');
    }
  });

  benchTest('after sign-out nothing of the account or its calls is left', () async {
    await phone().connect(Dial.echo);
    await phone().hangUpAll();
    await phone().engine.unregister();
    expect((await phone().facts())['accountStored'], isFalse, reason: 'the keychain item is gone');
    final result = await scan({
      ...secrets(),
      'the account': '${phone().bench.user}@${phone().bench.domain}',
      'the push token': Bench.push.prid,
    });
    expect(result.found, isEmpty);
    expect(await phone().engine.exportLastCallLog(), isEmpty, reason: 'the call log is gone');
  });

  phoneOnly('nothing in a backup or a sysdiagnose', 'item 12: needs the release build on a phone');
  phoneOnly('the keychain item after a restart, before the first unlock', 'C8');
});
