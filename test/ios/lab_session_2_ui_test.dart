// What the second lab session's UI tests may do (ios/LabUITests), read from their
// source: they run on somebody's own phone, on the Mac, where these can't.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  final source = _read('ios/LabUITests/LabSession2Tests.swift');
  final code = source
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('//'))
      .join('\n');
  final steps = RegExp(r'func testStep(\d+[ab]?)').allMatches(code);

  test('no number is written in them', () {
    for (final text in [code, _read('ios/LabUITests/LabNumber.swift')]) {
      for (final m in RegExp('"([^"\\n]*)"').allMatches(text)) {
        expect(
          m[1],
          isNot(matches(RegExp(r'\d{3,}|[*#+]\d'))),
          reason: 'a number in a text',
        );
      }
    }
  });

  test('every dialled or transferred number is a LabNumber', () {
    for (final f in ['call', 'enter', 'pickTransferTarget']) {
      expect(code, contains('func $f(_ number: LabNumber)'));
    }
    // The three places that press the keypad or type.
    expect(RegExp(r'typeText\(').allMatches(code).length, 1);
    expect(code, contains('field.typeText(number.digits)'));
    expect(RegExp(r'\bkey\(digit\)').allMatches(code).length, 1);
    expect(code, contains('for digit in number.digits { key(digit).tap() }'));
    expect(RegExp(r'anything\("Call"\)').allMatches(code).length, 1);
  });

  test('none signs in, opens a link, or taps a row in Recents', () {
    for (final never in [
      ...[
        'LAB_EMAIL',
        'LAB_CODE',
        'signIn()',
        'enterCode',
        'XCUIApplication()',
      ],
      ...['.open(', 'URL(', 'launch(', 'To voicemail', 'com.apple.mobilephone'],
    ]) {
      expect(code, isNot(contains(never)), reason: never);
    }
    final recents = code.substring(
      code.indexOf('func testStep19'),
      code.indexOf('func testStep20'),
    );
    expect(RegExp(r'\.tap\(\)').allMatches(recents).length, 2);
    expect(recents, contains('tab("Recents").tap()'));
    expect(recents, contains('tab("Keypad").tap()'));
  });

  test("the app's own guard is compiled into them", () {
    final project = _read('ios/Runner.xcodeproj/project.pbxproj');
    final sources = RegExp(
      r'A1D0C0DE00000000000001A5 /\* Sources \*/ = \{.*?\};',
      dotAll: true,
    ).firstMatch(project)![0]!;
    for (final file in [
      ...['LabSession2Tests', 'LabNumber', 'EngineDialOnly'],
      ...['EmergencyNumbers', 'Rules', 'Seams'],
    ]) {
      expect(sources, contains('$file.swift in Sources'));
    }
  });

  test('every step has its test, but for signing in, which is the first', () {
    expect(steps.map((m) => m[1]!.replaceFirst(RegExp('^0'), '')).toList(), [
      for (var n = 2; n <= 14; n++) '$n',
      ...['15a', '15b'],
      for (var n = 16; n <= 20; n++) '$n',
    ]);
  });
}
