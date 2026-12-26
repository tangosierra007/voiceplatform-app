// Fixed facts of the bench app's Xcode project, checked without a Mac.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final project = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
  final info = File('ios/Runner/Info.plist').readAsStringSync();
  List<String> settings(String key) => [for (final m in RegExp('\\b$key = "?([^;"]+)"?;').allMatches(project)) m[1]!];

  test('has its own bundle ID, so it never replaces the real app', () {
    expect(settings('PRODUCT_BUNDLE_IDENTIFIER').toSet(), {
      'au.com.voiceplatform.vp-linphone-example',
      'au.com.voiceplatform.vp-linphone-example.RunnerTests',
      'au.com.voiceplatform.vp-linphone-example.HandsetUITests',
    });
  });

  test('needs iOS 17.0', () => expect(settings('IPHONEOS_DEPLOYMENT_TARGET'), everyElement('17.0')));

  test('has no entitlements, so no push, and no Team ID', () {
    expect(project, isNot(contains('CODE_SIGN_ENTITLEMENTS')));
    expect(project, isNot(contains('DEVELOPMENT_TEAM')));
    final files = Directory('ios').listSync(recursive: true).map((f) => f.path);
    expect(files.where((f) => f.endsWith('.entitlements')), isEmpty);
  });

  test('may play audio in the background and says why it wants the microphone', () {
    expect(
      info,
      matches(RegExp(r'<key>UIBackgroundModes</key>\s*<array>\s*<string>audio</string>\s*<string>voip</string>')),
    );
    expect(RegExp(r'<key>(NS\w+UsageDescription)</key>').allMatches(info).map((m) => m[1]), [
      'NSMicrophoneUsageDescription',
    ]);
    expect(info, isNot(contains('VPTestCa')), reason: 'only a debug build gets it, from the build phase');
  });

  test('the test CA comes from the app project\'s own debug-only build phase', () {
    const script = '../../../../tool/ios/debug_info_plist.sh';
    expect(project, contains('\$SRCROOT/$script'));
    // SRCROOT is ios/.
    expect(File('ios/$script').existsSync(), isTrue);
  });

  test('Firebase stays out of the iPhone build (IOS-5)', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    for (final name in ['no_firebase_core_ios', 'no_firebase_messaging_ios']) {
      expect(pubspec, contains('path: ../../../ios/stand_ins/$name'));
      expect(File('../../../ios/stand_ins/$name/pubspec.yaml').existsSync(), isTrue);
    }
  });

  test('every Swift file is in the project', () {
    for (final folder in ['Runner', 'RunnerTests', 'HandsetUITests']) {
      for (final f in Directory('ios/$folder').listSync().whereType<File>().where((f) => f.path.endsWith('.swift'))) {
        expect(project, contains('/* ${f.uri.pathSegments.last} in Sources */,'), reason: f.path);
      }
    }
  });

  test('tests never run on a cloned simulator, which may not use the microphone', () {
    final scheme = File('ios/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme').readAsStringSync();
    expect(scheme, contains('parallelizable = "NO"'));
    expect(scheme, isNot(contains('parallelizable = "YES"')));
  });

  // They run on somebody's own phone, with nobody watching.
  group('the UI tests on a real iPhone', () {
    // Without comments, which name what is never touched.
    final code = {
      for (final f in Directory('ios/HandsetUITests').listSync().whereType<File>())
        f.uri.pathSegments.last: f.readAsStringSync().replaceAll(RegExp(r'^\s*//.*$', multiLine: true), ''),
    };
    final all = code.values.join('\n');
    int count(String what, String text) => what.allMatches(text).length;

    test("look at the test app, iOS's questions and the call screen, and no other app", () {
      expect(RegExp(r'com\.apple\.\w+').allMatches(all).map((m) => m[0]).toSet(), {
        'com.apple.springboard',
        'com.apple.InCallService',
      });
      expect(count('XCUIApplication(', all), 1, reason: 'made in one place, from the list in Safety.swift');
      expect(code['Phone.swift'], contains('XCUIApplication(bundleIdentifier: place.rawValue)'));
      expect(count('.launch()', all), 1);
      expect(count('.activate()', all), 1);
    });

    test('open no link and press nothing outside Phone.swift, which asks Safety first', () {
      for (final never in ['tel:', 'telprompt', 'URL(', 'openURL', '.open(', 'Siri', 'typeText', 'volume']) {
        expect(all, isNot(contains(never)), reason: never);
      }
      for (final MapEntry(key: file, value: text) in code.entries) {
        if (file == 'Phone.swift') continue;
        for (final press in ['.tap()', 'forDuration', 'XCUIDevice', 'coordinate(']) {
          expect(text, isNot(contains(press)), reason: file);
        }
      }
      expect(code['Phone.swift'], contains('guard Safety.mayDial(number)'));
    });

    test('can ask iOS to mute, hold or end a call, never to make or answer one', () {
      final actions = File('ios/Runner/CallKitActions.swift').readAsStringSync();
      expect(RegExp(r'CX\w+Action\(').allMatches(actions).map((m) => m[0]).toSet(), {
        'CXSetMutedCallAction(', 'CXSetHeldCallAction(', 'CXEndCallAction(', //
      });
      expect(actions, startsWith('#if DEBUG\n'));
    });

    test('are in a scheme of their own, where Xcode takes no pictures of the screen', () {
      String scheme(String name) =>
          File('ios/Runner.xcodeproj/xcshareddata/xcschemes/$name.xcscheme').readAsStringSync();
      expect(scheme('HandsetUITests'), contains('systemAttachmentLifetime = "keepNever"'));
      expect(scheme('HandsetUITests'), contains('preferredScreenCaptureFormat = "screenshots"'));
      expect(scheme('HandsetUITests'), contains('parallelizable = "NO"'));
      expect(scheme('Runner'), isNot(contains('HandsetUITests')));
    });
  });
}
