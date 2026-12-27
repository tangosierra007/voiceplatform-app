// tool/ios/handset: choosing the device, reading what xcrun writes, the
// results table, the contact sheet and the check on the suites; and run.sh
// itself, with stand-ins for the Mac's tools.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../integration_test/support/emergency_table.g.dart';
import '../../tool/ios/handset/artboards.dart';
import '../../tool/ios/handset/contact_sheet.dart';
import '../../tool/ios/handset/devices.dart';
import '../../tool/ios/handset/emergency_table.dart';
import '../../tool/ios/handset/results.dart';
import '../../tool/ios/handset/suite_check.dart';

Map<String, Object?> _sim(
  String udid,
  String name, {
  String state = 'Shutdown',
  bool available = true,
}) => {'udid': udid, 'name': name, 'state': state, 'isAvailable': available};

const _runtime = 'com.apple.CoreSimulator.SimRuntime';

String _simctl(Map<String, List<Map<String, Object?>>> runtimes) => jsonEncode({
  'devices': {
    for (final MapEntry(:key, :value) in runtimes.entries)
      '$_runtime.$key': value,
  },
});

final _simulators = _simctl({
  'iOS-26-2': [
    _sim('OLD-16E', 'iPhone 16e'),
    _sim('GONE', 'iPhone 14', available: false),
  ],
  'iOS-27-2': [
    _sim('PRO', 'iPhone 17 Pro'),
    _sim('NEW-16E', 'iPhone 16e'),
    _sim('OPEN', 'iPhone 13', state: 'Booted'),
    _sim('PAD', 'iPad Air'),
  ],
  'watchOS-27-0': [_sim('WATCH', 'iPhone lookalike')],
});

Map<String, Object?> _phone(
  String udid, {
  String type = 'iPhone',
  String pairing = 'paired',
  String tunnel = 'disconnected',
}) => {
  'identifier': 'core-$udid',
  'hardwareProperties': {
    'udid': udid,
    'deviceType': type,
    'marketingName': 'iPhone 16e',
  },
  'deviceProperties': {'name': "Someone's iPhone", 'osVersionNumber': '27.2'},
  'connectionProperties': {'pairingState': pairing, 'tunnelState': tunnel},
};

String _devicectl(Object? result) => jsonEncode({
  'info': {'outcome': 'success'},
  'result': result,
});

String _phones(List<Map<String, Object?>> devices) =>
    _devicectl({'devices': devices});

final Matcher _noDevice = throwsA(isA<NoDevice>());

void main() {
  group('picking a simulator', () {
    test('only available iPhones, with their iOS version', () {
      expect(simulators(_simulators).map((d) => d.udid), [
        'OLD-16E',
        'PRO',
        'NEW-16E',
        'OPEN',
      ]);
      expect(simulators(_simulators).first.os, '26.2');
    });

    test("the artboards' size, then the newest iOS, never one in use", () {
      final d = pickSimulator(_simulators);
      expect(d.udid, 'NEW-16E');
      expect(d.os, '27.2');
      expect(d.booted, isFalse);
    });

    test('iOS 27.10 is newer than 27.9', () {
      final json = _simctl({
        'iOS-27-9': [_sim('A', 'iPhone 17')],
        'iOS-27-10': [_sim('B', 'iPhone 17')],
      });
      expect(pickSimulator(json).udid, 'B');
    });

    test('by name or UDID, one in use included', () {
      expect(pickSimulator(_simulators, want: 'iPhone 17 Pro').udid, 'PRO');
      expect(pickSimulator(_simulators, want: 'iPhone 16e').udid, 'NEW-16E');
      expect(pickSimulator(_simulators, want: 'OPEN').booted, isTrue);
      expect(() => pickSimulator(_simulators, want: 'iPhone 4'), _noDevice);
      expect(() => pickSimulator(_simulators, want: 'GONE'), _noDevice);
    });

    test('nothing usable says so', () {
      for (final json in [
        'Install Started',
        '[]',
        '{}',
        _simctl({}),
        _simctl({
          'iOS-27-2': [_sim('OPEN', 'iPhone 16e', state: 'Booted')],
        }),
      ]) {
        expect(() => pickSimulator(json), _noDevice, reason: json);
      }
    });
  });

  group('picking an iPhone', () {
    test('the one that is paired and reachable', () {
      final json = _phones([
        _phone('PAD', type: 'iPad'),
        _phone('STRANGER', pairing: 'unpaired'),
        _phone('AWAY', tunnel: 'unavailable'),
        _phone('HERE'),
      ]);
      final d = pickIphone(json);
      expect(d.udid, 'HERE');
      expect(d.os, '27.2');
    });

    test("its owner's name for it is never kept", () {
      final d = pickIphone(_phones([_phone('HERE')]));
      expect(d.name, 'iPhone 16e');
      expect(jsonEncode(d.toJson()), isNot(contains('Someone')));
    });

    test('two need a choice; none, a wrong UDID or odd output say so', () {
      final two = _phones([_phone('A'), _phone('B')]);
      expect(() => pickIphone(two), _noDevice);
      expect(pickIphone(two, want: 'B').udid, 'B');
      expect(() => pickIphone(two, want: 'C'), _noDevice);
      expect(() => pickIphone(_phones([])), _noDevice);
      expect(() => pickIphone(_devicectl(null)), _noDevice);
      expect(() => pickIphone(''), _noDevice);
      expect(() => pickIphone(_phones([{}])), _noDevice);
    });
  });

  group('the app on the device', () {
    test('yes, no, and never a guess', () {
      const id = 'au.com.voiceplatform.app';
      expect(
        appInstalled(
          _devicectl({
            'apps': [
              {'bundleIdentifier': id},
            ],
          }),
          id,
        ),
        isTrue,
      );
      expect(appInstalled(_devicectl({'apps': <Object>[]}), id), isFalse);
      expect(
        appInstalled(
          _devicectl({
            'apps': [
              {'bundleIdentifier': '$id.other'},
            ],
          }),
          id,
        ),
        isFalse,
      );
      expect(() => appInstalled(_devicectl({}), id), _noDevice);
    });

    test("only the app's crash logs, each once", () {
      final json = _devicectl({
        'files': [
          {'name': 'Runner-2026-12-22-101500.ips'},
          {'path': 'Retired/Runner-2026-12-20-090000.ips'},
          {'name': 'Runner-2026-12-20-090000.ips'},
          {'name': 'SpringBoard-2026-12-22.ips'},
          {'name': 'RunnerTests.txt'},
          {'name': 'TrailRunner-2026-12-22.ips'},
        ],
      });
      expect(crashLogs(json), {
        'Runner-2026-12-22-101500.ips',
        'Retired/Runner-2026-12-20-090000.ips',
      });
    });
  });

  group('results', () {
    test('a title gives its item and name', () {
      expect(SuiteResult.splitTitle('[6] Hold and resume'), (
        '6',
        'Hold and resume',
      ));
      expect(
        SuiteResult.splitTitle('[R2] A label (variant: TargetPlatform.iOS)'),
        ('R2', 'A label'),
      );
      expect(SuiteResult.splitTitle('No item'), isNull);
      expect(
        () => SuiteResult.fromJson({'title': 'No item'}),
        throwsFormatException,
      );
    });

    test('only a clear pass is a pass', () {
      expect(SuiteResult.fromJson({'title': '[1] A'}).passed, isFalse);
      expect(
        SuiteResult.fromJson({'title': '[1] A', 'passed': 'true'}).passed,
        isFalse,
      );
      expect(
        SuiteResult.fromJson({'title': '[1] A', 'passed': true}).passed,
        isTrue,
      );
    });

    test('items sort as in the script', () {
      final items = ['R2', '10', '2', 'F1', '1', 'C10', 'C2']
        ..sort(compareItems);
      expect(items, ['1', '2', '10', 'C2', 'C10', 'F1', 'R2']);
    });

    const device = HandsetDevice(
      udid: 'SECRET-UDID',
      name: 'iPhone 16e',
      os: '27.2',
      booted: false,
      simulator: true,
    );

    test('the table', () {
      final md = resultsMarkdown(
        results: const [
          SuiteResult(
            item: '10',
            name: 'Signed out',
            at: '10:02:00',
            passed: false,
            shots: ['failed-10-signed-out.png'],
            error: 'Expected: one | none\n  Actual: two',
          ),
          SuiteResult(
            item: '2',
            name: 'Sign in',
            at: '10:01:00',
            passed: true,
            shots: ['AppSignIn_light.png', 'AppCode_light.png'],
          ),
        ],
        device: device,
        appVersion: '1.0.7+8',
        commit: 'abc1234',
        date: '2026-12-22 10:00:00',
        crashes: const [],
      );
      expect(md.split('\n').where((l) => l.startsWith('| ')).toList(), [
        '| Item | Test | Time | Result | Evidence |',
        '| 2 | Sign in | 10:01:00 | Pass | '
            'AppSignIn_light.png<br>AppCode_light.png |',
        '| 10 | Signed out | 10:02:00 | **Fail** | '
            r'Expected: one \| none Actual: two<br>failed-10-signed-out.png |',
      ]);
      expect(md, contains('- **Result:** 1 passed, 1 failed\n'));
      expect(md, contains('never replaces the TestFlight run'));
      expect(md, isNot(contains('SECRET-UDID')));
    });

    test('a run with no results says it did not finish', () {
      final md = resultsMarkdown(
        results: const [],
        device: device,
        appVersion: '1',
        commit: 'a',
        date: 'd',
        crashes: const ['Runner-1.ips'],
        runFailure: 'No suite reported.',
      );
      expect(md, contains('**The run did not finish:** No suite reported.'));
      expect(md, contains('- **Crash logs:** Runner-1.ips'));
    });
  });

  group('screenshots and the contact sheet', () {
    test('a name gives its artboard file', () {
      expect(
        ShotName.parse('AppKeypad_light')!.artboardFile,
        'AppKeypad.dc.html',
      );
      expect(
        ShotName.parse('AppKeypad_dark')!.artboardFile,
        'AppKeypadDark.dc.html',
      );
      final basic = ShotName.parse('AppBasic_dark_asked')!;
      expect(basic.artboardFile, 'AppBasic.dc.html');
      expect(basic.lightArtboardOnly, isTrue);
      expect(basic.detail, 'asked');
      expect('$basic', 'AppBasic_dark_asked');
      expect(ShotName.parse('AppContactDetail_light')!.artboardFile, isNull);
      for (final bad in [
        'AppNothing_light',
        'AppKeypad',
        'AppKeypad_grey',
        '../AppKeypad_light',
      ]) {
        expect(ShotName.parse(bad), isNull, reason: bad);
      }
    });

    test('light and dark side by side, in canvas order, gaps shown', () {
      final html = contactSheetHtml([
        'AppMe_light.png',
        'AppSignIn_dark.png',
        'AppSignIn_light.png',
        'AppMe_dark_until-when.png',
        'failed-6-hold.png',
        'notes.txt',
      ]);
      expect(RegExp('<h2>([^<]*)</h2>').allMatches(html).map((m) => m[1]), [
        'AppSignIn',
        'AppMe',
        'AppMe, until when',
        'failed-6-hold.png',
      ]);
      expect(html, contains('<code>AppMeDark.dc.html</code>'));
      expect(
        html,
        contains('<code>AppSignIn.dc.html</code> (drawn in light only)'),
      );
      expect('Not taken'.allMatches(html), hasLength(2));
      expect(html, contains('src="shots/AppSignIn_light.png"'));
      expect(html, contains('No screenshot of:</strong> AppCode, AppBasic'));
      expect(html, isNot(contains('notes.txt')));
      expect(html, isNot(contains('http')));
    });

    test('a file name can put no markup in the page', () {
      final html = contactSheetHtml(['<b>"x".png']);
      expect(html, isNot(contains('<b>')));
      expect(html, isNot(contains('"x"')));
    });
  });

  group('the emergency table', () {
    test("the suites' copy is the shared table", () {
      final shared = File(emergencyTableSource).readAsStringSync();
      final table = parseEmergencyTable(shared);
      expect(emergencyForms, [
        for (final (emergency, form) in table)
          if (emergency) form,
      ]);
      expect(otherForms, [
        for (final (emergency, form) in table)
          if (!emergency) form,
      ]);
      expect(
        File(emergencyTableDart).readAsStringSync(),
        emergencyTableAsDart(shared),
      );
    });

    test('a line it cannot read is an error, never skipped', () {
      expect(() => parseEmergencyTable('E 000'), throwsFormatException);
      expect(() => parseEmergencyTable('X\t000'), throwsFormatException);
    });
  });

  group('the check on the suites', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('suites'));
    tearDown(() => dir.deleteSync(recursive: true));

    List<String> check(String name, String code) {
      File('${dir.path}/$name')
        ..createSync(recursive: true)
        ..writeAsStringSync(code);
      return checkSuites(dir);
    }

    test('the suites in this repo pass', () {
      expect(checkSuites(Directory('integration_test')), isEmpty);
    });

    test('a suite that could dial is refused', () {
      for (final code in [
        "import 'package:voiceplatform_app/main.dart';",
        'pumpWidget(const VoicePlatformApp());',
        'phoneLauncherProvider.overrideWithValue(x);',
        'const AndroidPhoneLauncher().openDialler(n);',
        'const IosPhoneLauncher().openDialler(n);',
        "launchUrl(Uri.parse(x));",
        "open('tel:' + n);",
        'VpLinphoneEngine();',
      ]) {
        expect(check('a_test.dart', code), isNotEmpty, reason: code);
      }
      expect(check('a_test.dart', '// Never opens a tel: link.'), isEmpty);
    });

    test('an empty folder is not a pass', () {
      expect(checkSuites(dir), isNotEmpty);
    });
  });

  group('run.sh', () {
    late Directory dir;
    late File calls;
    final out = Directory('build/ios-handset/test-$pid');

    // Stand-ins: each writes down how it was called. The help is what the
    // script looks for; the rest is what the real tools write.
    void tool(String name, String body) {
      final f = File('${dir.path}/bin/$name')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '#!/bin/bash\necho "$name \$*" >>"${calls.path}"\n$body\n',
        );
      Process.runSync('chmod', ['+x', f.path]);
    }

    setUp(() {
      dir = Directory.systemTemp.createTempSync('handset');
      calls = File('${dir.path}/calls')..createSync();
      File('${dir.path}/sims.json').writeAsStringSync(_simulators);
      File('${dir.path}/phones.json')
          .writeAsStringSync(_phones([_phone('HERE')]));
      File('${dir.path}/home/x').createSync(recursive: true);
      tool('uname', 'echo Darwin');
      tool('flutter', r'''
[ "$1" = drive ] || exit 9
echo '[{"title":"[2] Sign in","at":"10:00:00","passed":true,"shots":["AppSignIn_light.png"]}]' >"$VP_OUT/results.json"
echo x >"$VP_OUT/shots/AppSignIn_light.png"
''');
      tool('xcrun', '''
dir=${dir.path}
json=; prev=
for a in "\$@"; do [ "\$prev" = --json-output ] && json=\$a; prev=\$a; done
case "\$*" in
  *' help'*) echo "Usage: list boot bootstatus shutdown get_app_container uninstall --json --json-output --timeout --device --bundle-id --source --destination --domain-type" ;;
  'simctl list'*) cat "\$dir/sims.json" ;;
  'simctl get_app_container'*) [ -e "\$dir/installed" ] ;;
  'devicectl list devices'*) cp "\$dir/phones.json" "\$json" ;;
  'devicectl device info apps'*)
    if [ -e "\$dir/installed" ]; then
      echo '{"result":{"apps":[{"bundleIdentifier":"au.com.voiceplatform.app"}]}}'
    else echo '{"result":{"apps":[]}}'; fi >"\$json" ;;
  'devicectl device info files'*) echo '{"result":{"files":[]}}' >"\$json" ;;
esac
''');
    });
    tearDown(() {
      dir.deleteSync(recursive: true);
      if (out.existsSync()) out.deleteSync(recursive: true);
    });

    ProcessResult run(List<String> args) => Process.runSync(
      'bash',
      ['tool/ios/handset/run.sh', ...args, '--out', out.path],
      environment: {
        'PATH': '${dir.path}/bin:${Platform.environment['PATH']}',
        'HOME': '${dir.path}/home',
      },
    );
    List<String> called(String start) =>
        calls.readAsLinesSync().where((l) => l.startsWith(start)).toList();
    final noIos = Directory('ios').existsSync()
        ? false
        : 'needs the ios/ folder (ios/scaffold)';

    test('a simulator: started, run, reported, and shut down again', () {
      final r = run(['--simulator']);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(called('xcrun simctl boot '), ['xcrun simctl boot NEW-16E']);
      expect(called('xcrun simctl shutdown'), [
        'xcrun simctl shutdown NEW-16E',
      ]);
      expect(called('xcrun simctl uninstall'), isEmpty);
      expect(called('flutter').single, contains('--device-id=NEW-16E'));
      expect(
        called('flutter').single,
        contains('--target=integration_test/all_test.dart'),
      );
      final md = File('${out.path}/results.md').readAsStringSync();
      expect(md, contains('| 2 | Sign in | 10:00:00 | Pass |'));
      expect(File('${out.path}/contact-sheet.html').existsSync(), isTrue);
    }, skip: noIos);

    test('a simulator already open is left open', () {
      final r = run(['--simulator', 'OPEN', '--suite', 'calls']);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(called('xcrun simctl boot '), isEmpty);
      expect(called('xcrun simctl shutdown'), isEmpty);
      expect(called('flutter').single, contains('calls_test.dart'));
    }, skip: noIos);

    test('an app that is there already is never touched', () {
      File('${dir.path}/installed').createSync();
      for (final device in ['--simulator', '--iphone']) {
        final r = run([device]);
        expect(r.exitCode, 1, reason: device);
        expect('${r.stderr}', contains('--replace-app'));
        out.deleteSync(recursive: true);
      }
      expect(called('flutter'), isEmpty);
      expect(called('xcrun simctl uninstall'), isEmpty);
      expect(called('xcrun devicectl device uninstall'), isEmpty);
    }, skip: noIos);

    test('a stopped run removes the app it put there', () {
      tool('flutter', 'touch "${dir.path}/installed"; exit 1');
      final r = run(['--iphone']);
      expect(r.exitCode, 1);
      expect(called('xcrun devicectl device uninstall'), [
        'xcrun devicectl device uninstall app --device HERE '
            'au.com.voiceplatform.app',
      ]);
      expect(
        File('${out.path}/results.md').readAsStringSync(),
        contains('**The run did not finish:**'),
      );
    }, skip: noIos);

    test('a tool whose help lacks a flag stops it before anything starts', () {
      tool('xcrun', 'echo "Usage: list boot shutdown get_app_container uninstall"');
      final r = run(['--simulator']);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains("doesn't mention bootstatus"));
      expect(called('flutter'), isEmpty);
    }, skip: noIos);

    test('a wrong option or suite is refused', () {
      expect(run(['--nothing']).exitCode, 64);
      final r = run(['--suite', '../main']);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains('no suite called'));
      expect(called('flutter'), isEmpty);
    });
  });
}
