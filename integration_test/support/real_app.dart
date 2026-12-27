// The real app for the suites: its own sign-in, API client, live events,
// routes and screens, against the repo's mock server running inside the test
// (real HTTP on this device's own loopback), with FakeCallEngine for calls.
//
// Replaced, because a test may not or can't use the real one: the phone's
// dialler and links, the engine, the device key, the keychain, the microphone,
// contacts and Face ID prompts, and audio playback.
import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;
import 'dart:io' as io show Platform;
import 'dart:ui' as ui;

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/common.dart' show Failure;
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/app.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/links.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/engine/phone_extras.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/platform/phone.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../test/support/call_fakes.dart';
import '../../test/support/fakes.dart';
import '../../tool/ios/handset/artboards.dart';
import '../../tool/mock_server/fixtures.dart';
import '../../tool/mock_server/server.dart';
import 'launcher_guard.dart';

/// `flutter test` on a computer, with no phone: tool/ios/handset/on_host.dart.
final onHost = io.Platform.environment.containsKey('FLUTTER_TEST');

/// Set for on_host.dart: the pictures go straight here. Without it, as on a
/// phone, they are sent to tool/ios/handset/driver.dart.
const _outDir = String.fromEnvironment('VP_OUT');

/// Every number the engine was asked to call, refused ones included.
class RecordingEngine extends FakeCallEngine {
  RecordingEngine({super.clock})
    : super(outgoing: OutgoingScript.manual, registerAfter: Duration.zero);

  final asked = <({String number, String? callerId})>[];

  @override
  Future<String> call(String number, {String? callerId}) {
    asked.add((number: number, callerId: callerId));
    return super.call(number, callerId: callerId);
  }
}

late final IntegrationTestWidgetsFlutterBinding _binding;
var _ready = false;
final _started = <String, String>{};
final _shots = <String, List<String>>{};

/// Once per run, however many suites it has.
void _setUp() {
  if (_ready) return;
  _ready = true;
  _binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // A tap that lands on something else is a failure, not a line in a log.
  WidgetController.hitTestWarningShouldBeFatal = true;
  if (onHost) setUpAll(_loadFonts);
  tearDownAll(_report);
}

/// flutter_test draws with its box font unless the app's are loaded.
Future<void> _loadFonts() async {
  for (final (family, file) in const [
    ('Unbounded', 'assets/fonts/unbounded/Unbounded-Variable.ttf'),
    ('Manrope', 'assets/fonts/manrope/Manrope-Variable.ttf'),
    ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
  ]) {
    await (FontLoader(family)..addFont(rootBundle.load(file))).load();
  }
}

String _title(String description) =>
    description.replaceFirst(RegExp(r' \(variant: [^)]*\)$'), '');

Future<void> _report() async {
  final results = [
    for (final MapEntry(:key, :value) in _binding.results.entries)
      {
        'title': _title(key),
        'at': _started[_title(key)],
        'passed': value is! Failure,
        'shots': _shots[_title(key)] ?? const <String>[],
        if (value is Failure) 'error': _firstLines(value.details),
      },
  ];
  _binding.reportData = {...?_binding.reportData, 'results': results};
  if (_outDir.isNotEmpty) {
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/results.json').writeAsString(jsonEncode(results));
  }
}

/// The part of a failure that says what went wrong, without the framework's
/// words around it and the stack.
String _firstLines(String? details) => (details ?? 'Failed')
    .split('\n')
    .map((l) => l.trim())
    .where((l) => l.isNotEmpty && !l.startsWith('══'))
    .takeWhile((l) => !l.startsWith('When the exception was thrown'))
    .where((l) => !l.endsWith('was thrown running a test:'))
    .take(4)
    .join(' ');

/// One test of the handset script's [item] (docs/mobile-ios-handset-tests.md).
/// On a computer it runs as an iPhone would.
void handsetTest(
  String item,
  String name,
  Future<void> Function(RealApp app) body, {
  Duration timeout = const Duration(minutes: 3),
}) {
  _setUp();
  final title = '[$item] $name';
  testWidgets(
    title,
    (tester) async {
      final now = DateTime.now();
      _started[title] = [
        now.hour,
        now.minute,
        now.second,
      ].map((n) => '$n'.padLeft(2, '0')).join(':');
      final app = RealApp._(tester, title);
      try {
        await body(app);
      } catch (_) {
        await app._shotOfFailure(item);
        rethrow;
      } finally {
        await app._stop();
      }
      app.guard.verify();
    },
    timeout: Timeout(timeout),
    variant: onHost
        ? TargetPlatformVariant.only(TargetPlatform.iOS)
        : const DefaultTestVariant(),
  );
}

/// The sample data's day in Melbourne, 3:40 pm, running from there.
final _sampleNow = DateTime.utc(2026, 10, 27, 4, 40);

class RealApp {
  RealApp._(this.tester, this._name);

  final WidgetTester tester;
  final String _name;

  final launcher = RecordingLauncher();
  final guard = LauncherGuard();
  final store = MemorySessionStore();
  final player = FakeMediaPlayer();
  final _running = Stopwatch();
  final _picture = GlobalKey();

  late MockServer server;
  late RecordingEngine engine;
  late FakeMic mic;
  late FixedPhoneContacts contacts;
  ProviderContainer? _container;
  bool _dark = false;

  DateTime now() => _sampleNow.add(_running.elapsed);

  T read<T>(ProviderListenable<T> p) => _container!.read(p);

  /// What the app would use outside a test. Never call it.
  static PhoneLauncher get shippedLauncher {
    final c = ProviderContainer();
    try {
      return c.read(phoneLauncherProvider);
    } finally {
      c.dispose();
    }
  }

  /// Opens the app. [signedIn] false starts it as on a fresh install;
  /// otherwise it has Ava's session from an earlier start, or a session with
  /// [refreshToken]. [launcher] is for the guard's own test.
  Future<void> start({
    bool signedIn = true,
    String? refreshToken,
    ThemePreference theme = ThemePreference.light,
    String minimumVersion = '1.0.0',
    FakeMic? mic,
    FixedPhoneContacts? contacts,
    PhoneLauncher? launcher,
  }) async {
    guard.install(tester.binding.defaultBinaryMessenger);
    _running.start();
    this.mic = mic ?? FakeMic();
    this.contacts = contacts ?? FixedPhoneContacts(const []);
    engine = RecordingEngine(clock: now);
    server = await MockServer.start(
      port: 0,
      now: now,
      // Nothing changes under a test by itself.
      presenceEvery: const Duration(hours: 1),
      minimumVersion: minimumVersion,
    );
    if (refreshToken != null) {
      store.session = StoredSession(
        deviceId: uid(0x6, 1),
        refreshToken: refreshToken,
      );
    } else if (signedIn) {
      store.session = await _earlierSession();
    }
    _dark = theme == ThemePreference.dark;
    // The device's own setting too: signing out forgets the one in Me.
    tester.platformDispatcher.platformBrightnessTestValue = _dark
        ? Brightness.dark
        : Brightness.light;
    SharedPreferences.setMockInitialValues({
      ThemePreferenceNotifier.storageKey: theme.name,
    });
    final prefs = await SharedPreferences.getInstance();

    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        phoneLauncherProvider.overrideWithValue(launcher ?? this.launcher),
        sharedPreferencesProvider.overrideWithValue(prefs),
        callEngineProvider.overrideWithValue(engine),
        clockProvider.overrideWithValue(now),
        sessionStoreProvider.overrideWithValue(store),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        biometricsProvider.overrideWithValue(FakeBiometrics()),
        micPermissionProvider.overrideWithValue(this.mic),
        phoneContactsSourceProvider.overrideWithValue(this.contacts),
        phoneExtrasProvider.overrideWithValue(FakeExtras()),
        mediaPlayerProvider.overrideWithValue(player),
        incomingLinksProvider.overrideWithValue(const Stream.empty()),
        apiConfigProvider.overrideWithValue(
          ApiConfig(
            baseUrl: '${server.baseUri}',
            platform: ApiConfig.platformName(defaultTargetPlatform),
            appVersion: '1.0.0',
            deviceModel: 'Test phone',
          ),
        ),
      ],
    );
    _container = container;
    // Before anything is drawn, so before anything can be tapped.
    LauncherGuard.requireFake(container.read(phoneLauncherProvider));

    if (onHost) {
      // The artboards' phone, with an iPhone's status bar and home bar.
      tester.view
        ..devicePixelRatio = 2
        ..physicalSize = const Size(390, 844) * 2
        ..padding = const FakeViewPadding(top: 47 * 2, bottom: 34 * 2)
        ..viewPadding = const FakeViewPadding(top: 47 * 2, bottom: 34 * 2);
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(key: _picture, child: const VoicePlatformApp()),
      ),
    );
    if (signedIn && refreshToken == null && minimumVersion == '1.0.0') {
      await until(
        () => engine.registrationState == RegistrationState.ok,
        'the app to sign in and register',
      );
      await see(find.byType(VpTabBar));
      await settle();
    }
  }

  /// Signs in over the mock's API, as an earlier run of the app would have.
  Future<StoredSession> _earlierSession() async {
    final http = HttpClient();
    try {
      Future<Map<String, Object?>> post(String path, Object body) async {
        final r = await http.postUrl(Uri.parse('${server.baseUri}$path'));
        r.headers
          ..contentType = ContentType.json
          ..set('X-VP-App', 'ios/99.0.0');
        r.write(jsonEncode(body));
        final answer = await r.close();
        final text = await utf8.decodeStream(answer);
        if (answer.statusCode >= 300) {
          throw StateError('The mock refused $path: ${answer.statusCode}');
        }
        return jsonDecode(text) as Map<String, Object?>;
      }

      const device = {
        'platform': 'ios',
        'model': 'Test phone',
        'appVersion': '99.0.0',
      };
      final asked = await post('/auth/email-requests', {
        'email': SignInFixtures.advancedEmail,
        'requestSecret': 'suite',
        'device': device,
      });
      final session = await post(
        '/auth/email-requests/${asked['requestId']}/complete',
        {
          'code': SignInFixtures.code,
          'requestSecret': 'suite',
          'devicePublicKey': FakeDeviceKeys.key.publicKey,
          'device': device,
        },
      );
      return StoredSession(
        deviceId: session['deviceId']! as String,
        refreshToken: session['refreshToken']! as String,
      );
    } finally {
      http.close(force: true);
    }
  }

  Future<void> _stop() async {
    final c = _container;
    if (c != null) {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await engine.dispose();
      await server.close();
    }
    LauncherGuard.remove(tester.binding.defaultBinaryMessenger);
    tester.platformDispatcher.clearPlatformBrightnessTestValue();
    if (onHost) tester.view.reset();
  }

  // --------------------------------------------------------------- waiting

  /// Real time passes here, on a phone and on a computer: answers come over
  /// HTTP. The call screens never stop moving, so nothing waits for stillness.
  Future<void> until(
    bool Function() done,
    String what, {
    Duration within = const Duration(seconds: 30),
  }) async {
    final waited = Stopwatch()..start();
    while (!done()) {
      if (waited.elapsed > within) {
        fail('Waited ${within.inSeconds} s for $what.');
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> see(Finder f) =>
      until(() => f.evaluate().isNotEmpty, f.describeMatch(Plurality.one));

  Future<void> gone(Finder f) =>
      until(() => f.evaluate().isEmpty, 'no ${f.describeMatch(Plurality.one)}');

  /// Lets a page or sheet finish moving.
  Future<void> settle() => tester.pump(const Duration(milliseconds: 500));

  // --------------------------------------------------------------- driving

  Finder label(Pattern p) => find.bySemanticsLabel(p);

  Future<void> tap(Finder f) async {
    await see(f);
    await tester.ensureVisible(f.first);
    await tester.pump();
    await tester.tap(f.first);
    await settle();
  }

  Future<void> tapText(String text) => tap(find.text(text));
  Future<void> tapLabel(Pattern p) => tap(label(p));

  Future<void> tab(String name) => tap(
    find.descendant(of: find.byType(VpTabBar), matching: find.text(name)),
  );

  Future<void> enter(String text) async {
    await see(find.byType(TextField));
    await tester.enterText(find.byType(TextField).first, text);
    await settle();
  }

  /// The keypad's key, not the number above it, which reads the same.
  Finder _key(String digit) {
    final name = switch (digit) {
      '*' => 'Star',
      '#' => 'Hash',
      _ => digit,
    };
    final label = RegExp('^$name( |,|\$)');
    return find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.button == true &&
          label.hasMatch(w.properties.label ?? ''),
      description: 'the $name key',
    );
  }

  /// Presses the keypad's keys. Hold 0 for a plus.
  Future<void> dial(String digits) async {
    for (final d in digits.split('')) {
      if (d == '+') {
        await tester.longPress(_key('0'));
      } else {
        await tester.tap(_key(d));
      }
      await tester.pump();
    }
  }

  /// AppIncoming's caller.
  String ringAsArtboard() => engine.simulateIncoming(
    remoteNumber: '+61355501987',
    remoteName: 'Westgate Supplies',
    info: IncomingInfo(
      calledNumber: '+61355501201',
      calledLabel: 'Sales group',
      alsoRinging: const ["Mia's desk phone"],
      repeatCount: 3,
      lastAnsweredBy: 'Tom Walsh',
      lastAnsweredAt: now().subtract(const Duration(minutes: 38)),
    ),
  );

  /// AppInCall's call: Jordan Price on the Sales line, answered.
  Future<String> answerJordan() async {
    final id = engine.simulateIncoming(
      remoteNumber: '+61491570737',
      info: const IncomingInfo(
        calledNumber: '+61355501201',
        calledLabel: 'Sales',
      ),
    );
    await tapLabel('Answer');
    await see(label('Hang up'));
    return id;
  }

  CallSnapshot? call(String id) =>
      engine.activeCalls.where((c) => c.id == id).firstOrNull;

  // -------------------------------------------------------------- pictures

  /// Takes a picture named after [screen]'s artboard, [detail] for a state the
  /// artboard doesn't draw.
  Future<void> shot(String screen, [String? detail]) async {
    final name = '${ShotName(screen, dark: _dark, detail: detail)}';
    if (ShotName.parse(name) == null) {
      throw ArgumentError.value(name, 'name', 'not a screenshot name');
    }
    await settle();
    final theme = Theme.of(tester.element(find.byType(Navigator).first));
    expect(
      theme.brightness,
      _dark ? Brightness.dark : Brightness.light,
      reason: 'the theme of $name',
    );
    return _take(name);
  }

  void wentDark() => _dark = true;

  Future<void> _take(String name) async {
    await settle();
    final file = '$name.png';
    final taken = _binding.reportData?['shots'] as Map<String, String>? ?? {};
    if (taken.containsKey(name)) throw StateError('Two pictures called $name');
    final box =
        _picture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    // Drawn by the app itself, the same way on every device. iOS's status bar
    // isn't in it.
    final image = await box.toImage(pixelRatio: 2);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    final bytes = png!.buffer.asUint8List();
    (_shots[_name] ??= []).add(file);
    if (_outDir.isEmpty) {
      taken[name] = base64Encode(bytes);
    } else {
      taken[name] = '';
      final f = File('$_outDir/shots/$file');
      await f.parent.create(recursive: true);
      await f.writeAsBytes(bytes);
    }
    _binding.reportData = {...?_binding.reportData, 'shots': taken};
  }

  Future<void> _shotOfFailure(String item) async {
    if (_container == null) return;
    final slug = _name.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-');
    try {
      await _take('failed$slug');
    } catch (_) {
      // The failure itself is what matters.
    }
  }
}
