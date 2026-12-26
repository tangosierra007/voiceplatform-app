import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vp_linphone/src/licenses.dart';

import '../tool/ios_linphone_notice.dart' as ios_notice;

/// Serves the licenses/ folder the way the APK's asset bundle does.
class _DiskBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    const prefix = 'packages/vp_linphone/';
    if (!key.startsWith(prefix)) throw FlutterError('not an asset of this package: $key');
    final bytes = File(key.substring(prefix.length)).readAsBytesSync();
    return ByteData.view(Uint8List.fromList(bytes).buffer);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final onDisk = [
    for (final f in Directory('licenses').listSync(recursive: true).whereType<File>())
      f.path.replaceAll(r'\', '/').substring('licenses/'.length),
  ]..sort();
  final all = [...bundledLicences, ...iosBundledLicences];
  final listed = {for (final l in all) ...l.files}.toList()..sort();
  final notice = File('../../NOTICE').readAsStringSync();
  final iosStart = notice.indexOf(ios_notice.begin);

  test('every licence file is listed, and every listed file exists and is not empty', () {
    expect(listed, onDisk);
    for (final f in onDisk) {
      expect(File('licenses/$f').lengthSync(), greaterThan(100), reason: f);
    }
  });

  test('every licences/ folder is a declared asset', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('    - licenses/\n'));
    for (final f in onDisk) {
      expect(
        f,
        matches(RegExp(r'^LICENSE\.[a-z0-9+-]+$')),
        reason: 'named LICENSE.<component> for the Play track guard: $f',
      );
    }
  });

  test('NOTICE names every component and every licence file', () {
    expect(iosStart, greaterThan(0));
    // Whole words, so LICENSE.bv16-lgpl doesn't stand in for LICENSE.bv16.
    Set<String> named(String text) => {
      for (final m in RegExp(r'packages/vp_linphone/licenses/(LICENSE\.[a-z0-9+-]+)').allMatches(text)) m[1]!,
    };
    expect(named(notice.substring(0, iosStart)), {for (final l in bundledLicences) ...l.files});
    expect(named(notice.substring(iosStart)), {for (final l in iosBundledLicences) ...l.files});
    for (final l in bundledLicences.where((l) => l.files.isEmpty)) {
      expect(notice, contains(l.name.split(' (').first), reason: l.name);
    }
  });

  test('addVpLinphoneLicenses puts one entry per component in the LicenseRegistry', () async {
    LicenseRegistry.reset();
    addVpLinphoneLicenses(bundle: _DiskBundle());
    final entries = await LicenseRegistry.licenses.toList();
    expect(entries.length, bundledLicences.length);
    final opus = entries.firstWhere((e) => e.packages.first.startsWith('opus'));
    expect(opus.paragraphs.map((p) => p.text).join(' '), contains('Redistribution and use in source and binary forms'));
    String text(String prefix) =>
        entries.firstWhere((e) => e.packages.first.startsWith(prefix)).paragraphs.map((p) => p.text).join(' ');
    expect(text('GSM'), contains('Technische Universitaet Berlin'));
    expect(text('aom'), contains('Alliance for Open Media Patent License 1.0'));
    expect(text('decaf'), contains('The MIT License (MIT)'));
    expect(text('WebRTC'), contains('The WebRTC project authors'));
    expect(text('WebRTC'), contains('Additional IP Rights Grant (Patents)'));
    expect(text('BroadVoice16'), contains('could not be obtained'));
  });

  test('only BroadVoice16 is still without a licence text', () {
    expect([for (final l in bundledLicences.where((l) => l.files.isEmpty)) l.name], ['BroadVoice16']);
  });

  test('an iPhone lists what the iOS frameworks hold, not what Android has', () async {
    LicenseRegistry.reset();
    addVpLinphoneLicenses(bundle: _DiskBundle(), platform: TargetPlatform.iOS);
    final entries = await LicenseRegistry.licenses.toList();
    expect(entries.length, iosBundledLicences.length);
    expect(iosBundledLicences.where((l) => l.files.isEmpty), isEmpty);
    String text(String prefix) =>
        entries.firstWhere((e) => e.packages.first.startsWith(prefix)).paragraphs.map((p) => p.text).join(' ');
    expect(text('BroadVoice16'), contains('Copyright 2000-2012 Broadcom Corporation'));
    expect(text('BroadVoice16'), contains('GNU LESSER GENERAL PUBLIC LICENSE'));
    expect(text('Matroska'), allOf(contains('CoreCodec, Inc.'), contains('Matroska (non-profit organisation)')));
    expect(text('dns.c'), contains('William Ahern'));
    expect(text('GSM'), contains('Berkeley/Bremen'));
    expect(text('Mozilla'), contains('Mozilla Public License Version 2.0'));
    for (final absent in ['aom', 'dav1d', 'libvpx', 'libyuv', 'ZXing', 'msaaudio', 'LLVM']) {
      expect(iosBundledLicences.where((l) => l.name.startsWith(absent)), isEmpty, reason: absent);
    }
  });

  // The generated section is the record of which SDK was audited. A new version
  // or framework in Package.swift must bring a new audit with it.
  test('NOTICE describes the liblinphone version and frameworks Package.swift pins', () {
    final section = notice.substring(iosStart, notice.indexOf(ios_notice.end));
    final (:version, :frameworks) = ios_notice.pinned(File(ios_notice.packageSwift).readAsStringSync());
    expect(section, contains('linphone-sdk-swift-ios $version,'));
    final trees = section.substring(section.indexOf('source trees each was built from'));
    for (final name in frameworks.keys) {
      expect(trees, contains('\n    - $name: '), reason: name);
    }
  });

  test('every source tree in the iOS frameworks is in the hand-kept list', () {
    final section = notice.substring(iosStart, notice.indexOf(ios_notice.end));
    final byHand = notice.substring(notice.indexOf(ios_notice.end));
    const names = {
      'external/openldap': 'OpenLDAP',
      'external/soci': 'SOCI',
      'external/mbedtls': 'Mbed TLS',
      'external/xerces-c': 'Xerces-C++',
      'external/srtp': 'libsrtp',
      'external/bv16-floatingpoint': 'BroadVoice16',
      'external/gsm': 'GSM 06.10',
      'ortp': 'oRTP',
    };
    final trees = {
      for (final m in RegExp(r'((?:external/)?[a-z0-9-]+) \(\d+\)').allMatches(section.replaceAll(RegExp(r'\s+'), ' ')))
        m[1]!,
    };
    expect(trees.length, greaterThan(15));
    for (final t in trees) {
      expect(byHand, contains(names[t] ?? t.split('/').last), reason: t);
    }
  });

  test('the vendored LinphoneWrapper.swift is the file NOTICE records', () {
    final hash = sha256.convert(File(ios_notice.wrapper).readAsBytesSync()).toString();
    expect(notice.substring(iosStart), contains('SHA-256 $hash'));
  });

  test('source trees are read from a dSYM\'s strings, each file once', () {
    final dwarf = ascii.encode(
      '\x00../../../external/opus/src/opus.c\x00../../../external/opus/src/opus.c\x00'
      '../../../mediastreamer2/src/voip/ice.c\x00../../../mediastreamer2/include/a.h\x00'
      'x../../../external/other/a.c\x00',
    );
    expect(ios_notice.sourceTrees(dwarf), {'external/opus': 1, 'mediastreamer2': 1});
  });
}
