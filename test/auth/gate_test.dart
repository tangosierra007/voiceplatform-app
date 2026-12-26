import 'dart:io';

import 'package:call_engine/call_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/links.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/nav/routes.dart';

import '../support/fakes.dart';

void main() {
  String? go(
    String at,
    AuthState auth, {
    bool update = false,
    bool pending = false,
  }) => gateRedirect(
    location: at,
    auth: auth,
    updateRequired: update,
    hasPendingEmail: pending,
  );

  const signedIn = SignedIn('d');
  const signedOut = NotSignedIn();
  const basic = LicenceRefused(warehouseRefusal);

  test(
    'below the minimum version, every route goes to AppUpdate and stays',
    () {
      for (final at in [
        Routes.keypad,
        Routes.signIn,
        Routes.signInCode,
        Routes.me,
        '/in-call/x',
      ]) {
        for (final a in [signedIn, signedOut, basic, const AuthStarting()]) {
          expect(go(at, a, update: true), Routes.update, reason: '$at $a');
        }
      }
      expect(go(Routes.update, signedIn, update: true), isNull);
    },
  );

  group('below the minimum version with a call up', () {
    String? at(String where, String? call, [AuthState auth = signedIn]) =>
        gateRedirect(
          location: where,
          auth: auth,
          updateRequired: true,
          hasPendingEmail: false,
          liveCallRoute: call,
        );

    test('its screens stay, transfer too; everywhere else goes to it', () {
      expect(at('/in-call/x', '/in-call/x'), isNull);
      expect(at('/in-call/x/transfer', '/in-call/x'), isNull);
      expect(at('/incoming/x', '/incoming/x'), isNull);
      for (final where in [Routes.keypad, Routes.me, Routes.update]) {
        expect(at(where, '/in-call/x'), '/in-call/x', reason: where);
      }
      // A push opened the app: the session is still loading.
      expect(at('/in-call/x', '/in-call/x', const AuthStarting()), isNull);
    });

    test('ended: AppUpdate', () {
      expect(at('/in-call/x', null), Routes.update);
    });

    test('nobody signed in: AppUpdate, whatever the engine still holds', () {
      expect(at(Routes.signIn, '/in-call/x', signedOut), Routes.update);
      expect(at('/in-call/x', '/in-call/x', signedOut), Routes.update);
    });
  });

  test('starting waits on the blank canvas', () {
    expect(go(Routes.keypad, const AuthStarting()), Routes.starting);
    expect(go(Routes.starting, const AuthStarting()), isNull);
  });

  test(
    'signed out: only the sign-in routes; the code screen needs a request',
    () {
      expect(go(Routes.keypad, signedOut), Routes.signIn);
      expect(go(Routes.starting, signedOut), Routes.signIn);
      expect(go(Routes.signIn, signedOut), isNull);
      expect(go(Routes.signInQr, signedOut), isNull);
      expect(go(Routes.signInCode, signedOut), Routes.signIn);
      expect(go(Routes.signInCode, signedOut, pending: true), isNull);
      expect(go(Routes.signInBasic, signedOut), Routes.signIn);
      expect(go(Routes.update, signedOut), Routes.starting);
    },
  );

  test('licence refused: AppBasic only', () {
    expect(go(Routes.signIn, basic), Routes.signInBasic);
    expect(go(Routes.keypad, basic), Routes.signInBasic);
    expect(go(Routes.signInBasic, basic), isNull);
  });

  test('signed in: sign-in routes go to Keypad; tabs and calls stay', () {
    expect(go(Routes.signIn, signedIn), Routes.keypad);
    expect(go(Routes.signInCode, signedIn), Routes.keypad);
    expect(go(Routes.starting, signedIn), Routes.keypad);
    expect(go(Routes.contacts, signedIn), isNull);
    expect(go('/incoming/x', signedIn), isNull);
  });

  test('versions compare as numbers', () {
    expect(compareVersions('1.0.10', '1.0.9'), 1);
    expect(compareVersions('1.0.0', '1.0.0'), 0);
    expect(compareVersions('0.9.9', '1.0.0'), -1);
    expect(compareVersions('1.0.2+7', '1.0.2'), 0);
    expect(compareVersions('1.1', '1.0.5'), 1);
  });

  group('links', () {
    test('the email link', () {
      final l = parseSignInLink(
        Uri.parse('https://portal.voiceplatform.com.au/app/signin/r-1/tok-2'),
      );
      expect(l, isA<EmailSignInLink>());
      final e = l! as EmailSignInLink;
      expect(e.requestId, 'r-1');
      expect(e.linkToken, 'tok-2');
    });

    test('the QR', () {
      expect(qrSignInToken('vpapp://signin/abc'), 'abc');
      // Read by the in-app scanner only: as a link it does nothing.
      expect(parseSignInLink(Uri.parse('vpapp://signin/abc')), isNull);
      expect(qrSignInToken('vpapp://other/abc'), isNull);
      expect(qrSignInToken('https://example.com/abc'), isNull);
      expect(qrSignInToken('vpapp://signin/'), isNull);
    });

    test('anything else is ignored', () {
      expect(
        parseSignInLink(
          Uri.parse('https://portal.voiceplatform.com.au/app/other/a/b'),
        ),
        isNull,
      );
      expect(parseSignInLink(Uri.parse('tel:000')), isNull);
    });
  });

  test('the manifest has no vpapp intent filter (QR only via the scanner)', () {
    final m = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(m, isNot(contains('android:scheme="vpapp"')));
    expect(m, contains('android:autoVerify="true"'));
  });

  test('backups are off and shared storage permissions removed', () {
    final m = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(m, contains('android:allowBackup="false"'));
    expect(
      m,
      contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
    );
    for (final p in ['READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE']) {
      expect(
        m,
        contains('android.permission.$p" tools:node="remove"'),
        reason: p,
      );
    }
  });

  group('backup and transfer rules exclude every domain (3887 FX4)', () {
    // Every domain Android's backup and data extraction rules can name.
    const domains = {
      'root',
      'file',
      'database',
      'sharedpref',
      'external',
      'device_root',
      'device_file',
      'device_database',
      'device_sharedpref',
    };
    String readXml(String name) => File(
      'android/app/src/main/res/xml/$name.xml',
    ).readAsStringSync().replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
    String section(String xml, String tag) {
      final found = RegExp(
        '<$tag(?:\\s[^>]*)?>(.*?)</$tag>',
        dotAll: true,
      ).allMatches(xml).toList();
      expect(found, hasLength(1), reason: '<$tag> once');
      return found.single.group(1)!;
    }

    void expectAllExcluded(String body, String where) {
      final excluded = [
        for (final m in RegExp(
          r'<exclude\s+domain="([a-z_]+)"\s+path="\."\s*/>',
        ).allMatches(body))
          m.group(1)!,
      ];
      expect(excluded, unorderedEquals(domains), reason: where);
      expect(
        '<exclude'.allMatches(body).length,
        domains.length,
        reason: '$where: every exclude is whole-domain',
      );
      expect(body, isNot(contains('<include')), reason: where);
    }

    test('data_extraction_rules.xml: cloud backup and device transfer', () {
      final x = readXml('data_extraction_rules');
      expect(
        RegExp(r'<data-extraction-rules[\s>]').allMatches(x),
        hasLength(1),
      );
      for (final tag in ['cloud-backup', 'device-transfer']) {
        expectAllExcluded(section(x, tag), tag);
      }
    });

    test('fullBackupContent, if present, excludes every domain too', () {
      final m = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(m, contains('android:allowBackup="false"'));
      final ref = RegExp(
        r'android:fullBackupContent="@xml/(\w+)"',
      ).firstMatch(m);
      if (ref == null) {
        // None today: allowBackup="false" already stops Auto Backup and adb
        // backup on Android 11 and below. Only an @xml rules file may be added.
        expect(m, isNot(contains('fullBackupContent')));
      } else {
        expectAllExcluded(
          section(readXml(ref.group(1)!), 'full-backup-content'),
          'full-backup-content',
        );
      }
    });

    test('no build type manifest turns backups back on', () {
      final manifests = Directory('android/app/src')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('AndroidManifest.xml'))
          .toList();
      expect(manifests.length, greaterThanOrEqualTo(3));
      for (final f in manifests) {
        final path = f.path.replaceAll(r'\', '/');
        final m = f.readAsStringSync();
        expect(m, isNot(contains('android:allowBackup="true"')), reason: path);
        expect(m, isNot(contains('android:backupAgent')), reason: path);
        if (!path.endsWith('/main/AndroidManifest.xml')) {
          expect(m, isNot(contains('dataExtractionRules')), reason: path);
          expect(m, isNot(contains('fullBackupContent')), reason: path);
          expect(m, isNot(contains('allowBackup')), reason: path);
        }
      }
    });
  });

  group('a cold start with a call (the full-screen intent opened the app)', () {
    String? goWith(String at, AuthState auth, String? call) => gateRedirect(
      location: at,
      auth: auth,
      updateRequired: false,
      hasPendingEmail: false,
      liveCallRoute: call,
    );

    test('a call route shows while sign-in is still loading', () {
      expect(
        goWith('/incoming/c1', const AuthStarting(), '/incoming/c1'),
        isNull,
      );
      expect(
        goWith('/in-call/c1', const AuthStarting(), '/in-call/c1'),
        isNull,
      );
      // Nothing else does.
      expect(
        goWith(Routes.keypad, const AuthStarting(), '/incoming/c1'),
        Routes.starting,
      );
    });

    test('signed in from the start screen with a ringing call opens AppIncoming, not the keypad', () {
      expect(goWith(Routes.starting, signedIn, '/incoming/c1'), '/incoming/c1');
      expect(goWith(Routes.starting, signedIn, '/in-call/c1'), '/in-call/c1');
      expect(goWith(Routes.starting, signedIn, null), Routes.keypad);
      // Already on the call: stays.
      expect(goWith('/incoming/c1', signedIn, '/incoming/c1'), isNull);
    });

    test('signed out, a call route still goes to sign-in', () {
      expect(goWith('/incoming/c1', signedOut, '/incoming/c1'), Routes.signIn);
    });

    CallSnapshot call(String id, CallState s) => CallSnapshot(
      id: id,
      direction: CallDirection.incoming,
      state: s,
      remoteNumber: '0491570737',
      startedAt: DateTime.utc(2026, 11, 2),
    );

    test('the live call route: ringing first, then a call that is up', () {
      expect(liveCallRoute(const []), isNull);
      expect(liveCallRoute([call('a', CallState.incoming)]), '/incoming/a');
      expect(
        liveCallRoute([
          call('a', CallState.connected),
          call('b', CallState.incoming),
        ]),
        '/incoming/b',
      );
      expect(liveCallRoute([call('a', CallState.connected)]), '/in-call/a');
      expect(liveCallRoute([call('a', CallState.ended)]), isNull);
    });
  });
}
