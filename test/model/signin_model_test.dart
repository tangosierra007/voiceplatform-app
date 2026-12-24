// A random evening of signing in: codes right, wrong and late, links old and
// new, QR codes, answers that are slow or never come, storage that refuses, the
// app ended in the middle, and push tokens that change or don't come. Whoever
// has signed in stays signed in as themselves, nobody is left on a page with
// nothing to read or tap, one tap sends one request, a push token goes to the
// platform for the person who is signed in, and no log has a code, a token or an
// address in it. A failure prints its seed and what was done.
import 'dart:async';
import 'dart:io' as io;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/flutter_zxing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/app.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/links.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/engine/alerts.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/kept_account.dart';
import 'package:voiceplatform_app/engine/phone_extras.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/api_log.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/platform/phone.dart';
import 'package:voiceplatform_app/screens/signin/code_screen.dart';
import 'package:voiceplatform_app/screens/signin/qr_screen.dart';
import 'package:voiceplatform_app/screens/signin/sign_in_screen.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
import 'package:voiceplatform_app/widgets/vp_controls.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../support/app_harness.dart' show quietLiveEvents;
import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';
import '../support/phone.dart';
import 'phone_engine.dart';
import 'platform.dart';

/// As in calls_model_test.dart.
final _runs =
    int.tryParse(io.Platform.environment['VP_MODEL_RUNS'] ?? '') ?? 10;
final _from = int.tryParse(io.Platform.environment['VP_MODEL_FROM'] ?? '') ?? 1;

final _bothPhones = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

class _Broken implements Exception {
  _Broken(this.rule);
  final String rule;
}

/// The phone's own storage, which can refuse for a while.
class _Store extends MemorySessionStore {
  bool refuses = false;
  void _may() {
    if (refuses) throw PlatformException(code: 'storage');
  }

  @override
  Future<StoredSession?> read() async {
    _may();
    return session;
  }

  @override
  Future<void> write(StoredSession s) async {
    _may();
    session = s;
  }

  @override
  Future<void> clear() async {
    _may();
    session = null;
  }

  @override
  Future<void> checkOpen() async => _may();
}

/// Android's token, from Firebase.
class _Fcm implements PushTokenSource {
  String? token;
  final _new = StreamController<String>.broadcast();
  @override
  Future<String?> currentToken() async => token;
  @override
  Stream<String> get tokenRefresh => _new.stream;
}

/// What any failure may say, beside the platform's own words.
const _general = [
  SignInFailure.offline,
  SignInFailure.unexpected,
  SignInFailure.notThisPhone,
  SignInFailure.signInAgain,
  'This sign-in has expired. Start again.',
  'Enter your work email address.',
  "That isn't a VoicePlatform sign-in code.",
];

class _Phone {
  _Phone(this.t, int seed, {required this.ios})
    : random = Random(seed),
      platform = MemoryPlatform(Random(seed ^ 0x5bd1e995)) {
    platform
      ..now = now
      ..pushParam = ios
          ? 'ABCDE12345.com.example.app.voip'
          : 'voiceplatform-app'
      ..onRequest = _seen;
  }

  final WidgetTester t;
  final bool ios;
  final Random random;
  final MemoryPlatform platform;
  final List<String> done = [];
  final loose = <String>[];
  final store = _Store();
  final signOuts = MemoryPendingSignOutStore();
  final fcm = _Fcm();
  final links = StreamController<Uri>.broadcast();
  final log = <String>[];
  late SharedPreferences sp;
  PhoneEngine? _engine;
  PhoneEngine get engine => _engine!;
  late FakeExtras extras;
  late ProviderContainer c;

  DateTime now() => t.binding.clock.now();
  bool chance(int oneIn) => random.nextInt(oneIn) == 0;
  T pick<T>(List<T> from) => from[random.nextInt(from.length)];
  Never _broken(String rule) => throw _Broken(rule);

  // --------------------------------------------------------- push tokens

  /// The phone's, by kind; an iPhone has two.
  final tokens = <String, String>{};
  int _tokens = 0;

  String _newToken() =>
      ios ? 'abc${++_tokens}'.padRight(64, '0') : 'fcm-token-${++_tokens}';

  static const _channel = MethodChannel(PushKitTokenSource.channelName);

  Map<String, Object?>? _apns(String kind) => switch (tokens[kind]) {
    final token? => {'token': token, 'environment': 'production', 'kind': kind},
    null => null,
  };

  Future<Object?> _native(MethodCall call) async => switch (call.method) {
    'voipToken' => _apns('voip'),
    'alertToken' => _apns('alert'),
    'alertStatus' => 'allowed',
    'alertStep' => 'nothing',
    'takeMicrophoneRequest' => false,
    _ => null,
  };

  void newToken() {
    final kind = ios ? pick(['voip', 'alert']) : 'fcm';
    final token = tokens[kind] = _newToken();
    say('a new push token ($kind)');
    if (!ios) {
      fcm.token = token;
      fcm._new.add(token);
      return;
    }
    unawaited(
      t.binding.defaultBinaryMessenger.handlePlatformMessage(
        _channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(
            kind == 'voip' ? 'onVoipToken' : 'onAlertToken',
            _apns(kind),
          ),
        ),
        (_) {},
      ),
    );
  }

  // ------------------------------------------------------- the requests

  static final _signingIn = RegExp(
    r'^POST /auth/(email-requests.*|qr/complete|licence-requests)$',
  );
  int requests = 0;

  /// Those that left while another had no answer yet.
  int _atOnce = 0;

  void _seen(SeenRequest r, String? device) {
    // The phone can neither keep it nor be sure to tell.
    platform.forgets = store.refuses;
    if (_signingIn.hasMatch('$r')) {
      requests++;
      if (platform.signingIn.where((p) => p == r.path).length > 1) _atOnce++;
    }
    if ('$r' != 'PUT /devices/me/push-token') return;
    final auth = c.read(authProvider);
    if (auth is! SignedIn) {
      _wrong ??= 'a push token went out with nobody signed in';
    } else if (device != null && device != auth.deviceId) {
      _wrong ??=
          'a push token went out for $device, and ${auth.deviceId} is in';
    }
  }

  /// Seen where nothing can be thrown.
  String? _wrong;

  // --------------------------------------------------------------- start

  Future<void> open() async {
    final before = _engine;
    final e = _engine = PhoneEngine(random, now, ios: ios)
      ..kept = before?.kept
      ..keptAt = before?.keptAt
      ..network = platform.network
      ..accepts = platform.accepts;
    extras = FakeExtras();
    t.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(_channel, _native)
      ..setMockMethodCallHandler(VpAlerts.microphoneChannel, _native);
    _was = null;
    await t.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          callEngineProvider.overrideWithValue(e),
          keptSipAccountProvider.overrideWithValue(ios ? null : PhoneKept(e)),
          refuseNewCallsProvider.overrideWithValue(e.refuseNewCalls),
          pushTokensProvider.overrideWith((ref) {
            final p = VpPushTokens(
              engine: e,
              source: ios ? PushKitTokenSource() : fcm,
            );
            ref.onDispose(p.dispose);
            return p;
          }),
          alertsProvider.overrideWithValue(ios ? VpAlerts() : null),
          apiLogProvider.overrideWithValue(
            ApiLog((line, {required signingIn}) => log.add(line)),
          ),
          liveEventsProvider.overrideWithValue(quietLiveEvents()),
          appConfigProvider.overrideWith(NoConfigCheck.new),
          phoneLauncherProvider.overrideWithValue(FakePhone()),
          biometricsProvider.overrideWithValue(FakeBiometrics()),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(signOuts),
          incomingLinksProvider.overrideWithValue(links.stream),
          clockProvider.overrideWithValue(now),
          apiConfigProvider.overrideWithValue(
            ApiConfig(
              baseUrl: 'http://127.0.0.1:9/app/v1',
              platform: ios ? 'ios' : 'android',
              appVersion: '1.0.0',
            ),
          ),
          dioProvider.overrideWith(
            (ref) => buildSessionDio(ref)..httpClientAdapter = platform.api,
          ),
          micPermissionProvider.overrideWithValue(FakeMic()),
          phoneContactsSourceProvider.overrideWithValue(
            FixedPhoneContacts(const []),
          ),
          addressBookScrubberProvider.overrideWithValue((_) {}),
          phoneExtrasProvider.overrideWithValue(extras),
          mediaPlayerProvider.overrideWithValue(FakeMediaPlayer()),
          greetingLeftoversProvider.overrideWithValue(() async {}),
        ],
        child: const VoicePlatformApp(),
      ),
    );
    c = ProviderScope.containerOf(t.element(find.byType(VoicePlatformApp)));
    c.listen(authProvider, (_, s) => _changed(s), fireImmediately: true);
    await settle();
  }

  Future<void> close() async {
    front();
    await t.pumpWidget(const SizedBox());
    engine.dispose();
    platform.starts++;
    await t.pump(const Duration(seconds: 1));
  }

  // -------------------------------------------------- who is signed in

  /// The last device signed in since the app opened, and why it may leave.
  String? _was;
  bool _mayLeave = false;

  void _changed(AuthState s) {
    final was = _was;
    if (s is SignedIn) {
      if (was != null && was != s.deviceId) {
        _wrong ??= '$was was signed in, and then ${s.deviceId}';
      }
      _was = s.deviceId;
      _mayLeave = store.refuses;
    } else if (was != null) {
      final gone = platform.personOf(was) == null;
      if (!_mayLeave && !gone) {
        _wrong ??= '$was was signed in, and is now ${s.runtimeType}';
      }
      _was = null;
    }
  }

  // --------------------------------------------------------- the person

  void say(String s) => done.add(s);

  int _pointer = 2000;
  void _touch(Offset at) => runZonedGuarded(() {
    final p = _pointer++;
    final b = GestureBinding.instance;
    b.handlePointerEvent(PointerDownEvent(pointer: p, position: at));
    b.handlePointerEvent(PointerUpEvent(pointer: p, position: at));
  }, (e, s) => loose.add('$e after ${done.lastOrNull}'));

  Future<void> _tap(Finder f, {bool twice = false}) async {
    final hit = f.hitTestable();
    if (hit.evaluate().isEmpty) return;
    final at = t.getCenter(hit.last);
    final (before, sent) = (_atOnce, requests);
    _touch(at);
    await t.pump();
    if (twice) {
      await t.pump(const Duration(milliseconds: 80));
      _touch(at);
      await t.pump();
    }
    await t.pump(const Duration(milliseconds: 1));
    if (_atOnce > before && requests > sent + 1) {
      _broken('a double tap sent two requests');
    }
  }

  W? _page<W extends Widget>() {
    final all = find.byType(W).evaluate();
    return all.isEmpty ? null : all.last.widget as W;
  }

  Iterable<String> get _texts sync* {
    for (final e in find.byType(RichText).evaluate()) {
      yield (e.widget as RichText).text.toPlainText();
    }
  }

  static const emails = [
    'ava@democo.example',
    'ben@democo.example',
    'warehouse@democo.example',
    'limit@democo.example',
    'nobody@democo.example',
    'not an address',
  ];

  Future<void> email(String address, {bool twice = false}) async {
    if (_page<SignInScreen>() == null || _page<CodeScreen>() != null) return;
    say('ask for a code for $address${twice ? ', a double tap' : ''}');
    await t.enterText(find.byType(TextField).last, address);
    await t.pump();
    await _tap(find.text('Email me a sign-in link'), twice: twice);
  }

  Mail? get _mail {
    final p = c.read(pendingSignInProvider);
    return platform.mails.where((m) => m.id == p?.requestId).lastOrNull;
  }

  /// On an iPhone a page that has been left is there until it has slid away.
  bool _isOn(Type page) {
    final all = find.byType(page).evaluate();
    return all.isNotEmpty && (ModalRoute.of(all.last)?.isCurrent ?? false);
  }

  Future<void> code(String digits) async {
    if (!_isOn(CodeScreen)) return;
    final field = find.descendant(
      of: find.byType(CodeScreen),
      matching: find.byType(TextField),
    );
    if (field.evaluate().isEmpty) return;
    if (t.widget<TextField>(field).enabled == false) return;
    final before = requests;
    // As typing does, with what it leads to watched.
    runZonedGuarded(
      () => t.widget<TextField>(field).controller!.text = digits,
      (e, s) => loose.add('$e after a code'),
    );
    await t.pump();
    if (requests - before > 1) _broken('one code sent more than one request');
  }

  Future<void> scan(String text) async {
    if (!_isOn(QrScreen)) return;
    // The camera goes on looking at the same code, once a second.
    final before = requests;
    for (var i = 0; i < 4; i++) {
      runZonedGuarded(
        () => _page<ReaderWidget>()?.onScan?.call(
          Code(text: text, isValid: true),
        ),
        (e, s) => loose.add('$e after a scan'),
      );
      await t.pump(const Duration(seconds: 1));
    }
    if (platform.network &&
        !platform.ill &&
        requests - before > 1 &&
        !_retried) {
      _broken('one QR code sent ${requests - before} requests');
    }
  }

  /// The one answer that never came may be asked for again.
  bool get _retried => _hadOdd;
  bool _hadOdd = false;

  Future<void> _userStep() async {
    final twice = chance(5);
    switch (random.nextInt(16)) {
      case 0 || 1 || 2:
        await email(pick(emails), twice: twice);
      case 3 || 4 || 5:
        final m = _mail;
        if (m == null || !_isOn(CodeScreen)) return;
        say('the right code for ${m.email}');
        await code(m.code);
      case 6:
        if (!_isOn(CodeScreen)) return;
        say('a wrong code');
        await code('474747');
      case 7:
        say('Send again${twice ? ', a double tap' : ''}');
        await _tap(find.text('Send again'), twice: twice);
      case 8:
        say('Back');
        unawaited(t.binding.handlePopRoute());
      case 9:
        say('open the QR page');
        await _tap(find.text('Scan the QR code instead'));
      case 10 || 11:
        if (!_isOn(QrScreen)) return;
        final who = pick(['ava', 'ben', 'basic', 'limit']);
        final text = switch (random.nextInt(4)) {
          0 => 'https://example.com/menu',
          1 => 'vpapp://signin/qr-old',
          _ => 'vpapp://signin/${platform.newQr(who)}',
        };
        say('scan ${text.contains('qr-') ? '$text for $who' : text}');
        await scan(text);
      case 12 || 13:
        if (platform.mails.isEmpty) return;
        final m = chance(2) ? platform.mails.last : pick(platform.mails);
        say('the link of ${m.id} for ${m.email}');
        _oddLink =
            c.read(authProvider) is! SignedIn &&
            m.id != c.read(pendingSignInProvider)?.requestId;
        links.add(m.uri);
        if (twice) links.add(m.uri);
        await t.pump();
      case 14:
        if (_was == null) return;
        say('sign out');
        _signOut();
      case 15:
        final b = pick([
          'Sign in again',
          'Use a different email',
          'Ask my admin to upgrade',
          'Contact my admin',
          'Try again',
        ]);
        say(b);
        await _tap(find.text(b), twice: twice);
    }
  }

  void _signOut() {
    _mayLeave = true;
    // Nothing can be kept of it then, for a platform that isn't there either.
    if (store.refuses) platform.unheard.add(_was!);
    unawaited(c.read(authProvider.notifier).signOut());
  }

  Future<void> _worldStep() async {
    switch (random.nextInt(13)) {
      case 0 || 1:
        platform.odd = pick(Odd.values);
        _hadOdd = true;
        say('the next answer: ${platform.odd!.name}');
      case 2:
        platform.network = !platform.network;
        say('network ${platform.network ? 'back' : 'lost'}');
        platform.network ? engine.networkComes() : engine.networkGoes();
      case 3:
        platform.ill = !platform.ill;
        say('platform ${platform.ill ? 'ill' : 'well'}');
      case 4:
        store.refuses = signOuts.broken = !store.refuses;
        // A session it can't read may end one.
        _mayLeave = true;
        say('storage ${store.refuses ? 'refuses' : 'works again'}');
      case 5:
        if (_was == null) return;
        say('signed out by the admin');
        platform.revoke(_was!);
        extras.push(VpPushType.signedOut);
      case 6:
        final raise = c.read(updateRequiredProvider) == null;
        say('minimum version ${raise ? 'raised' : 'lowered'}');
        c
            .read(updateRequiredProvider.notifier)
            .set(raise ? configWithMinimum('9.0.0') : null);
      case 7:
        say('the app is ended and started again');
        await close();
        await open();
      case 8 || 9:
        newToken();
      case 10:
        say('to the back and to the front');
        back();
        await t.pump(Duration(seconds: random.nextInt(40)));
        front();
      case 11:
        final d = pick([
          const Duration(seconds: 31),
          const Duration(minutes: 3),
          const Duration(minutes: 11),
        ]);
        say('$d');
        await t.pump(d);
      case 12:
        say('access tokens expire');
        platform.expireTokens();
    }
  }

  /// Whoever asked is told: a link this phone can't use, or a request refused.
  bool _oddLink = false;
  void _checkWords(int before) {
    if (c.read(authProvider) is! NotSignedIn) return;
    if (c.read(updateRequiredProvider) != null) return;
    final no = platform.refusal;
    if (requests == before ? !_oddLink : no == null) return;
    final words = [..._general, if (no != null && no.isNotEmpty) no];
    if (_texts.any((s) => words.any(s.contains))) return;
    _broken(
      requests == before
          ? 'a link that is no use here, and nothing is said'
          : 'refused ("$no"), and nothing is said',
    );
  }

  Future<void> step() async {
    _oddLink = false;
    final before = requests;
    final person = !chance(3);
    await (person ? _userStep() : _worldStep());
    if (chance(3)) {
      await t.pump(Duration(milliseconds: random.nextInt(300)));
    } else {
      await settle();
      check();
      if (person) _checkWords(before);
    }
    if (_wrong case final w?) _broken(w);
  }

  bool _inFront = true;
  void back() {
    if (!_inFront) return;
    _inFront = false;
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
  }

  void front() {
    if (_inFront) return;
    _inFront = true;
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
  }

  /// Until nothing is on its way. A sign-out has steps that wait for the disk,
  /// which here only a time limit ends.
  Future<void> settle() async {
    for (var i = 0; i < 160; i++) {
      await t.pump(const Duration(milliseconds: 100));
      if (i > 3 &&
          platform.pending == 0 &&
          engine.quiet &&
          !c.read(authProvider.notifier).leaving &&
          // Its storage is asked for some seconds.
          (i > 50 || _startingSaid || c.read(authProvider) is! AuthStarting)) {
        break;
      }
    }
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }

  // --------------------------------------------------------------- rules

  bool get _canTap => find
      .byWidgetPredicate(
        (w) => switch (w) {
          VpButton(:final onPressed, :final busy) => onPressed != null && !busy,
          BackButton() => true,
          InkResponse(:final onTap) => onTap != null,
          _ => false,
        },
      )
      .hitTestable()
      .evaluate()
      .isNotEmpty;

  void check() {
    final e = t.takeException();
    if (e != null) _broken('an exception: $e');
    if (platform.stale case final d?) {
      _broken('$d sent an old refresh token');
    }
    if (platform.pending > 0) return;
    final auth = c.read(authProvider);
    final update = c.read(updateRequiredProvider) != null;
    if (auth is AuthStarting && !_startingSaid && !update) {
      _broken('the start page says nothing');
    }
    if (_texts.every((s) => s.trim().isEmpty)) {
      _broken('a page with no words, as ${auth.runtimeType}');
    }
    if (!_canTap) _broken('nothing to tap, as ${auth.runtimeType}');
    if (_page<CodeScreen>() != null) {
      final m = c.read(pendingSignInProvider);
      if (m == null) _broken('a code page for no request');
    }
    for (final who in ['ava', 'ben']) {
      if (auth is SignedIn && platform.personOf(auth.deviceId) == who) continue;
      if (_texts.any((s) => s.contains(markOf(who)))) {
        _broken("$who's own words show, as ${auth.runtimeType}");
      }
    }
    _checkLog();
  }

  bool get _startingSaid =>
      find.text("The app couldn't finish opening").evaluate().isNotEmpty;

  void _checkLog() {
    final secrets = [
      ...emails.take(5),
      ...tokens.values,
      for (final m in platform.mails) ...[m.secret, m.link, m.id],
      ...platform.secrets,
    ];
    for (final line in log) {
      for (final s in secrets) {
        if (line.contains(s)) _broken('a log line has "$s" in it: $line');
      }
    }
  }

  /// All is well again: from wherever the phone is, [who] can sign in by hand.
  Future<void> heal(String who) async {
    platform
      ..ill = false
      ..odd = null;
    store.refuses = signOuts.broken = false;
    if (!platform.network) {
      platform.network = true;
      engine.networkComes();
    }
    c.read(updateRequiredProvider.notifier).set(null);
    front();
    _mayLeave = true;
    await settle();
    if (c.read(authProvider) is AuthStarting) {
      // Its storage can be read again: whoever was signed in still is.
      await _tap(find.text('Try again'));
      await settle();
    }
    if (c.read(authProvider) is SignedIn) {
      _signOut();
      await settle();
    }
    say('all is well, and $who signs in');
    _hadOdd = false;
    final address = '$who@democo.example';
    final tried = <String>{};
    for (var i = 0; i < 12 && c.read(authProvider) is! SignedIn; i++) {
      if (_page<CodeScreen>() != null) {
        final m = _mail;
        if (m == null || m.email != address || m.used || !tried.add(m.id)) {
          await _tap(find.bySemanticsLabel('Back'));
        } else {
          await code(m.code);
        }
      } else if (_page<QrScreen>() != null) {
        await _tap(find.byType(BackButton));
      } else if (_page<SignInScreen>() != null) {
        await email(address);
      } else {
        for (final b in [
          'Sign in again',
          'Use a different email',
          'Try again',
        ]) {
          await _tap(find.text(b));
        }
      }
      await settle();
      check();
    }
    final auth = c.read(authProvider);
    if (auth is! SignedIn) {
      _broken('$who cannot sign in: ${auth.runtimeType}, ${_texts.take(6)}');
    }
    if (platform.personOf(auth.deviceId) != who) {
      _broken('$who signed in, and is ${platform.personOf(auth.deviceId)}');
    }
    // The next start sends what a failed request left behind.
    newToken();
    await settle();
    await close();
    await open();
    await t.pump(const Duration(minutes: 1));
    await settle();
    final there = platform.pushTokens[auth.deviceId] ?? const {};
    for (final MapEntry(:key, :value) in tokens.entries) {
      if (there[key] != value) _broken('the platform has no $key token');
    }
    final extra = platform.devices.where(
      (d) => d != auth.deviceId && !platform.unheard.contains(d),
    );
    if (extra.isNotEmpty) {
      _broken('$extra still count as signed in');
    }
    if (_wrong case final w?) _broken(w);
  }
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets(
    'signing in',
    (t) async {
      usePhone(t);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final broken = <String, List<String>>{};
      final said = <String>[];
      final print = debugPrint;
      debugPrint = (s, {wrapWidth}) => said.add('$s');
      addTearDown(() => debugPrint = print);
      for (var seed = _from; seed < _from + _runs; seed++) {
        SharedPreferences.setMockInitialValues({});
        final p = _Phone(
          t,
          seed,
          ios: defaultTargetPlatform == TargetPlatform.iOS,
        )..sp = await SharedPreferences.getInstance();
        await p.sp.clear();
        if (seed.isEven) p.newToken();
        await p.open();
        try {
          for (var i = 0; i < 30; i++) {
            await p.step();
          }
          await p.heal(p.pick(['ava', 'ben']));
        } on _Broken catch (e) {
          broken
              .putIfAbsent(
                e.rule.replaceAll(RegExp(r'd\d+\w+|\d+'), '#'),
                () => [],
              )
              .add('seed $seed: ${e.rule}\n      ${p.done.join('\n      ')}');
        }
        // Ended in the middle, which here goes on without its providers.
        p.loose.removeWhere((l) => l.contains('has been disposed'));
        for (final l in p.loose) {
          broken.putIfAbsent('uncaught $l', () => []).add('seed $seed');
        }
        await p.close();
        await t.pump(const Duration(minutes: 12));
        t.takeException();
      }
      debugPrint = print;
      if (broken.isEmpty) return;
      final b = StringBuffer();
      broken.forEach((kind, all) {
        all.sort((x, y) => x.length.compareTo(y.length));
        b.writeln('${all.length} x $kind\n    ${all.first}');
      });
      fail('$b');
    },
    variant: _bothPhones,
    timeout: const Timeout(Duration(minutes: 30)),
  );
}
