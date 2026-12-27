// Faults found by the independent review of the shared Dart changes for
// iPhone, all fixed since, and proofs that Android's stored session and the
// emergency rule are as they were on main (cbc5550).
import 'dart:async';
import 'dart:io';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/first_run.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/features/recents/call_safe_audio.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/platform/phone.dart';
import 'package:voiceplatform_app/screens/recents/greeting_screen.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/fakes.dart';

/// The rule as main has it, copied from packages/call_engine at cbc5550.
/// The two must agree, so a change to the rule is made in both.
String? ruleOnMain(String dialled) {
  final kept = dialled.replaceAll(RegExp(r'[^0-9+*#]'), '');
  final prefix = RegExp(r'^(?:[#*]31#|183[12])');
  var rest = kept;
  while (prefix.hasMatch(rest)) {
    rest = rest.replaceFirst(prefix, '');
  }
  var d = rest.replaceAll(RegExp(r'[^0-9]'), '');
  var international = rest.startsWith('+');
  for (final idd in ['0011', '00']) {
    if (d.startsWith('${idd}61')) {
      d = d.substring(idd.length);
      international = true;
      break;
    }
  }
  if (d.startsWith('61')) {
    d = d.substring(2);
    if (international && d == '00') d = '000';
  }
  if (d.length == 4 && d.startsWith('0')) d = d.substring(1);
  return const {'000', '112', '106'}.contains(d) ? d : null;
}

/// Every string of up to four of the characters the rule treats differently,
/// alone and after each prefix it knows, and every number of up to four digits.
Iterable<String> _forms() sync* {
  const chars = ['0', '1', '2', '3', '6', '8', '+', '*', '#', ' ', '\u0660'];
  const prefixes = [
    '', '1831', '1832', '1833', '*31#', '#31#', '61', '+61', '0061', //
    '001161', '+610', '18311832', '1831+61', '#31#0061',
  ];
  var tails = [''];
  for (var n = 0; n <= 4; n++) {
    for (final p in prefixes) {
      for (final t in tails) {
        yield '$p$t';
      }
    }
    if (n < 4) {
      tails = [
        for (final t in tails)
          for (final c in chars) '$t$c',
      ];
    }
  }
  for (var i = 0; i < 10000; i++) {
    yield '$i';
    yield '$i'.padLeft(4, '0');
  }
}

class _Phone implements PhoneLauncher {
  _Phone(this.dial);
  final Future<void> Function() dial;

  @override
  Future<bool> canDial() async => true;

  @override
  Future<void> openDialler(String number) => dial();

  @override
  Future<void> openUrl(String url) async {}

  @override
  Future<bool> openTestFlight() async => false;
}

/// The emergency sheet over a page, over the first page.
Future<void> _openSheet(WidgetTester tester, PhoneLauncher phone) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [phoneLauncherProvider.overrideWithValue(phone)],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: Text('first page')),
      ),
    ),
  );
  final nav = tester.state<NavigatorState>(find.byType(Navigator));
  unawaited(
    nav.push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showEmergencySheet(context, '000'),
            child: const Text('dial'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('dial'));
  await tester.pumpAndSettle();
}

/// The keychain fails once for a reason other than a locked phone.
class _FailsOnce extends MemorySessionStore {
  _FailsOnce() : super(const StoredSession(deviceId: 'd1', refreshToken: 'r'));
  int reads = 0;

  @override
  Future<StoredSession?> read() async {
    if (reads++ == 0) {
      throw PlatformException(code: 'Unexpected security result code');
    }
    return session;
  }
}

/// A recorder whose microphone opens only when [open] completes, as
/// DeviceGreetingRecorder does: it finds the folder first.
class _SlowRecorder implements GreetingRecorder {
  final open = Completer<void>();
  bool recording = false;

  @override
  Future<void> start() async {
    await open.future;
    recording = true;
  }

  @override
  Future<File?> stop() async {
    recording = false;
    return null;
  }

  @override
  Future<void> cancel() async => recording = false;

  @override
  Future<void> dispose() async => recording = false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('emergency rule, exactly main\'s', () {
    test('the shared rule and the sheet', () {
      var emergency = 0;
      for (final f in _forms()) {
        final want = ruleOnMain(f);
        if (want != null) emergency++;
        if (emergencyNumberIn(f) != want ||
            isEmergencyNumber(f) != (want != null) ||
            emergencyDialString(f) != (want ?? '000')) {
          fail('"$f" differs from main');
        }
      }
      expect(emergency, greaterThan(500));
    });

    test('no second list of emergency numbers in the Dart code', () {
      final literal = RegExp('''['"](000|112|106)['"]''');
      final found = <String>{};
      for (final dir in [
        'lib',
        'packages/vp_linphone/lib',
        'packages/call_engine/lib',
      ]) {
        for (final f in Directory(dir).listSync(recursive: true)) {
          if (f is! File || !f.path.endsWith('.dart')) continue;
          if (literal.hasMatch(f.readAsStringSync())) found.add(f.path);
        }
      }
      expect(found, {
        // The rule; its fallback; "is there a dialler?".
        'packages/call_engine/lib/call_engine.dart',
        'lib/emergency/emergency.dart',
        'lib/platform/phone.dart',
      });
    });
  });

  group('Android, as on main', () {
    test(
      'the stored session is read and written with the same options',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        const channel = MethodChannel(
          'plugins.it_nomads.com/flutter_secure_storage',
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final sent = <Object?>[];
        messenger.setMockMethodCallHandler(channel, (c) async {
          sent.add([c.method, c.arguments]);
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        const session = StoredSession(deviceId: 'd1', refreshToken: 'r1');
        Future<List<Object?>> all(SessionStore s) async {
          sent.clear();
          await s.write(session);
          await s.read();
          await s.clear();
          return [...sent];
        }

        final now = await all(SecureSessionStore());
        expect(now, isNotEmpty);
        // main's: SecureSessionStore with a plain FlutterSecureStorage(), but
        // for deleting everything when the Keystore fails.
        expect(
          now,
          await all(
            SecureSessionStore(
              const FlutterSecureStorage(
                aOptions: AndroidOptions(resetOnError: false),
              ),
            ),
          ),
        );
      },
    );
  });

  group('emergency sheet', () {
    testWidgets('Android: the dialler did not open, the sheet says what to '
        'do', (tester) async {
      // android_intent_plus: startActivity throws, for example with the
      // dialler disabled between the check and the tap.
      await _openSheet(
        tester,
        _Phone(() async => throw PlatformException(code: 'error')),
      );
      await tester.tap(find.text('Call 000 now'));
      await tester.pumpAndSettle();
      expect(find.byType(EmergencySheet), findsOneWidget);
      expect(
        find.textContaining("use your phone's own dialler"),
        findsOneWidget,
      );
    });

    testWidgets('two quick taps close only the sheet', (tester) async {
      // The phone takes a moment to answer.
      await _openSheet(
        tester,
        _Phone(() => Future.delayed(const Duration(milliseconds: 200))),
      );
      final at = tester.getCenter(find.text('Call 000 now'));
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(at);
      await tester.pumpAndSettle();
      expect(find.byType(EmergencySheet), findsNothing);
      expect(find.text('dial'), findsOneWidget);
    });
  });

  testWidgets('iPhone: a keychain that fails once with the app already in '
      'front does not leave the start screen up for good', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      SharedPreferences.setMockInitialValues({installedKey: true});
      final sp = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(_FailsOnce()),
          pendingSignOutStoreProvider.overrideWithValue(
            MemoryPendingSignOutStore(),
          ),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        ],
      );
      c.read(authProvider);
      await tester.pump(const Duration(minutes: 1));
      expect(c.read(authProvider), isA<SignedIn>());
      c.dispose();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  group('iPhone: recording a greeting against a call', () {
    late FakeCallEngine engine;
    setUp(() async {
      engine = FakeCallEngine(registerAfter: Duration.zero);
      await engine.start();
    });

    test('a call that comes while the recorder is starting: the microphone '
        'stays off', () async {
      addTearDown(() => engine.dispose());
      final inner = _SlowRecorder();
      final r = CallSafeGreetingRecorder(
        inner,
        engine,
        take: () async {},
        release: () async {},
      );
      final started = r.start().then((_) => true, onError: (_) => false);
      await pumpEventQueue();
      engine.simulateIncoming(remoteNumber: '0355501200');
      await pumpEventQueue();
      inner.open.complete();
      await started;
      await pumpEventQueue();
      expect(inner.recording, isFalse);
    });

    testWidgets('cut short by a call: the sheet stops saying Recording', (
      tester,
    ) async {
      final inner = _SlowRecorder()..open.complete();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            callEngineProvider.overrideWithValue(engine),
            greetingRecorderProvider.overrideWith(
              (ref) => CallSafeGreetingRecorder(
                inner,
                engine,
                take: () async {},
                release: () async {},
              ),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: RecordGreetingSheet(kind: GreetingKind.unavailable),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(inner.recording, isTrue);
      final call = engine.simulateIncoming(remoteNumber: '0355501200');
      await tester.pump(const Duration(seconds: 1));
      expect(inner.recording, isFalse);
      expect(find.text('Stop'), findsNothing);
      expect(
        find.textContaining('Recording stopped because of a call.'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(RegExp('^Recording,')), findsNothing);
      // Again during the call: still off, and it still says why.
      await tester.tap(find.text('Record again'));
      await tester.pump();
      await tester.pump();
      expect(inner.recording, isFalse);
      expect(
        find.textContaining('Recording stopped because of a call.'),
        findsOneWidget,
      );
      // Once the call is over it records.
      engine.remoteHangup(call);
      await tester.pump();
      await tester.tap(find.text('Record again'));
      await tester.pump();
      await tester.pump();
      expect(inner.recording, isTrue);
      expect(find.text('Stop'), findsOneWidget);
      expect(find.textContaining('because of a call'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await engine.dispose();
      await tester.pump(const Duration(minutes: 3));
    });
  });
}
