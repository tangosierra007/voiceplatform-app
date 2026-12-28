// One phone with the whole app on it, a person who taps what is on the screen,
// far ends that do as they like, and the rules that hold all the while.
import 'dart:async';
import 'dart:math';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/app.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/links.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/auth/version.dart';
import 'package:voiceplatform_app/calls/calls_together.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/kept_account.dart';
import 'package:voiceplatform_app/engine/phone_extras.dart';
import 'package:voiceplatform_app/features/auto_refresh.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/features/recents/media_player.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/platform/phone.dart';
import 'package:voiceplatform_app/screens/calls/call_widgets.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';
import 'package:voiceplatform_app/screens/calls/microphone_sheet.dart';
import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';
import 'package:vp_linphone/vp_linphone.dart'
    show VpPushType, VpUiRequest, VpUiRequestKind;

import '../support/app_harness.dart' show quietLiveEvents;
import '../support/call_fakes.dart';
import '../support/fakes.dart';
import 'phone_engine.dart';
import 'platform.dart';

class BrokenRule implements Exception {
  BrokenRule(this.rule);
  final String rule;
  @override
  String toString() => rule;
}

class _Ui implements EngineUi {
  final _out = StreamController<VpUiRequest>.broadcast();

  /// Kept for an app that starts.
  VpUiRequest? kept;
  @override
  Stream<VpUiRequest> get requests => _out.stream;
  @override
  Future<VpUiRequest?> take() async {
    final r = kept;
    kept = null;
    return r;
  }
}

/// The phone's own storage, which can refuse for a while.
class RefusingStore extends MemorySessionStore {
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

enum _Mood { none, sheet, starts, apple }

/// ACMA's numbers for fiction.
const _numbers = [
  '+61491570006',
  '+61491570156',
  '+61491570737',
  '+61355501987',
  '+61491579455',
  '302',
];

class PhoneModel {
  PhoneModel(
    this.t,
    this.seed, {
    required this.ios,
    MemoryPlatform? platform,
    this.live,
    this.player,
    this.retry,
    bool oneNumber = false,
    this.fromMerge = false,
  }) : random = Random(seed),
       _dials = oneNumber ? [_numbers.first] : _numbers,
       platform = platform ?? MemoryPlatform(Random(seed ^ 0x5bd1e995));

  /// Two merged calls to begin with, whenever none is up. By chance alone a third
  /// call during a merge is rare.
  final bool fromMerge;

  /// Who calls and is called. One number for all of them is a company's line.
  final List<String> _dials;

  /// In place of an event stream that says nothing, a player of no interest and
  /// no second tries.
  final LiveEvents? live;
  final MediaPlayer Function(CallEngine)? player;
  final Duration? Function(int count, Object error)? retry;

  final WidgetTester t;
  final int seed;
  final bool ios;
  final Random random;
  final MemoryPlatform platform;
  late PhoneEngine engine = PhoneEngine(
    Random(seed ^ 0x2545f491),
    now,
    ios: ios,
  );
  final store = RefusingStore();
  final signOuts = MemoryPendingSignOutStore();
  late SharedPreferences _sp;
  final mic = FakeMic();
  final phone = FakePhone();
  final extras = FakeExtras();
  final _ui = _Ui();
  late ProviderContainer c;

  /// What has been done, for the report.
  final List<String> done = [];

  void say(String s) => done.add(s);

  /// Errors nobody caught.
  final loose = <String>[];

  DateTime now() => t.binding.clock.now();

  T pick<T>(List<T> from) => from[random.nextInt(from.length)];
  bool chance(int oneIn) => random.nextInt(oneIn) == 0;

  // -------------------------------------------------------------- start

  Future<void> start({bool lock = false}) async {
    SharedPreferences.setMockInitialValues({});
    _sp = await SharedPreferences.getInstance();
    await _sp.clear();
    engine.accepts = platform.accepts;
    platform.onRequest = (r, _) {
      if (r.method != 'GET' || r.path == '/config') return;
      final auth = c.read(authProvider);
      if (auth is SignedIn || auth is AuthStarting) return;
      _late ??= '$r is asked for with nobody signed in';
    };
    await _open();
    await signIn('ava');
    if (lock) await c.read(biometricUnlockProvider.notifier).set(true);
    await settle();
  }

  Future<void> _open() async {
    engine.onResume = _resumed;
    // Drawn once, also with nobody looking.
    t.binding.scheduleForcedFrame();
    await t.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        retry: retry ?? (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(_sp),
          callEngineProvider.overrideWithValue(engine),
          keptSipAccountProvider.overrideWithValue(
            ios ? null : PhoneKept(engine),
          ),
          commandFailuresProvider.overrideWithValue(engine.failures.stream),
          refuseNewCallsProvider.overrideWithValue(engine.refuseNewCalls),
          engineCaughtUpProvider.overrideWithValue(engine.caughtUp),
          engineUiProvider.overrideWithValue(_ui),
          liveEventsProvider.overrideWithValue(live ?? quietLiveEvents()),
          // The same every run of a seed.
          refreshSpreadProvider.overrideWithValue(
            () => const Duration(seconds: 5),
          ),
          appConfigProvider.overrideWith(NoConfigCheck.new),
          phoneLauncherProvider.overrideWithValue(phone),
          biometricsProvider.overrideWithValue(FakeBiometrics()),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(signOuts),
          incomingLinksProvider.overrideWithValue(const Stream.empty()),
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
          micPermissionProvider.overrideWithValue(mic),
          phoneContactsSourceProvider.overrideWithValue(
            FixedPhoneContacts(const []),
          ),
          addressBookScrubberProvider.overrideWithValue((_) {}),
          phoneExtrasProvider.overrideWithValue(extras),
          mediaPlayerProvider.overrideWithValue(
            player?.call(engine) ?? FakeMediaPlayer(),
          ),
          greetingLeftoversProvider.overrideWithValue(() async {}),
        ],
        child: const VoicePlatformApp(),
      ),
    );
    c = ProviderScope.containerOf(t.element(find.byType(VoicePlatformApp)));
    await t.pump();
    c.read(routerProvider).routerDelegate.addListener(_moved);
    c.listen(authProvider, _auth);
  }

  /// Signed out by the person. Any other end has a reason, which shows.
  bool _left = false;
  String? _unsaid;

  /// Seen where nothing can be thrown.
  String? _late;
  void _auth(AuthState? was, AuthState now) {
    if (now is SignedIn) _left = false;
    // A sign-out closes the emergency sheet too.
    if (now is! SignedIn) _emergencyUp = false;
    // Those with a page of their own pass through here first.
    final silent =
        now is NotSignedIn &&
        now.notice == null &&
        !_left &&
        (was is SignedIn || was is AuthStarting && store.session != null);
    _unsaid = silent ? 'signed out, and nothing says why' : null;
  }

  void refuse({required bool on}) {
    say('storage ${on ? 'refuses' : 'works again'}');
    store.refuses = signOuts.broken = on;
  }

  void signOut() {
    _left = true;
    unawaited(c.read(authProvider.notifier).signOut());
  }

  /// The app ends and starts again. Android's engine goes on with its calls; an
  /// iPhone's ends too, and a push may start a new one before the app. [seen]: a
  /// person opens it; else it starts with nobody looking.
  Future<void> restart({required bool seen, String? pushed}) async {
    final before = engine;
    await t.pumpWidget(const SizedBox());
    platform.starts++;
    before.dispose();
    live?.pause();
    engine = PhoneEngine(random, now, ios: ios)
      ..kept = before.kept
      ..keptAt = before.keptAt
      ..network = platform.network
      ..microphone = before.microphone
      ..accepts = platform.accepts;
    ios ? engine.countFrom(before) : engine.goOnFrom(before);
    if (pushed != null) engine.ring(pushed);
    _emergencyUp = false;
    _path = Routes.starting;
    _wasOn
      ..clear()
      ..addAll([Routes.starting, Routes.keypad]);
    if (!seen) {
      back();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
      _hidden = true;
    } else if (!inFront) {
      front();
    }
    await _open();
  }

  /// Started, and not seen yet.
  bool _hidden = false;

  Future<void> close() async {
    front();
    await t.pumpWidget(const SizedBox());
    engine.dispose();
    // What the app leaves behind at its end: timers of a second or two.
    await t.pump(const Duration(minutes: 12));
    t.takeException();
  }

  // ------------------------------------------------------------- people

  /// Who is signed in, or was last; and whether someone is.
  String? person;
  bool get signedIn => c.read(authProvider) is SignedIn;
  int signIns = 0;

  Future<void> signIn(String who) async {
    signIns++;
    final done = c
        .read(authProvider.notifier)
        .completeWithQr(who)
        .then((_) => person = who, onError: (Object _) => who);
    var over = false;
    unawaited(done.whenComplete(() => over = true));
    for (var i = 0; !over && i < 200; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  // --------------------------------------------------------------- taps

  /// The call whose buttons are on the screen, for a button about one call.
  String? get shownCall {
    final incoming = _one<IncomingScreen>();
    if (incoming != null) return incoming.callId;
    return _one<InCallScreen>()?.callId ?? _one<TransferScreen>()?.callId;
  }

  W? _one<W extends Widget>() {
    final all = find.byType(W).evaluate();
    return all.isEmpty ? null : all.last.widget as W;
  }

  String get path =>
      c.read(routerProvider).routerDelegate.currentConfiguration.uri.path;

  bool _hits(Finder f) {
    final e = f.evaluate();
    if (e.isEmpty) return false;
    final box = e.last.renderObject;
    if (box is! RenderBox || !box.hasSize) return false;
    final at = box.localToGlobal(box.size.center(Offset.zero));
    final r = HitTestResult();
    t.binding.hitTestInView(r, at, t.view.viewId);
    return r.path.any((p) => p.target == box) ||
        // A label over its button: what is hit is the button's own.
        r.path.any((p) {
              final target = p.target;
              if (target is! RenderObject) return false;
              RenderObject? up = box;
              while (up != null) {
                if (up == target) return target is! RenderView;
                up = up.parent;
              }
              return false;
            }) &&
            !_absorbed(box);
  }

  static bool _absorbed(RenderObject o) {
    for (RenderObject? up = o; up != null; up = up.parent) {
      if (up is RenderAbsorbPointer && up.absorbing) return true;
      if (up is RenderIgnorePointer && up.ignoring) return true;
    }
    return false;
  }

  /// A quick touch, with what it leads to in a zone of its own, as an error
  /// nobody catches is one to know about.
  void touch(Offset at) {
    _emergencyUp = false;
    void tap() {
      final p = _pointer++;
      final b = GestureBinding.instance;
      b.handlePointerEvent(PointerDownEvent(pointer: p, position: at));
      b.handlePointerEvent(PointerUpEvent(pointer: p, position: at));
    }

    Zone.current[this] == true ? tap() : runZonedGuarded(tap, _uncaught);
  }

  void _uncaught(Object e, StackTrace s) => loose.add(
    '$e, from ${from(s)}, after ${done.skip(max(0, done.length - 4)).join(', ')}',
  );

  /// All of [body] in one zone, as the app itself runs. With a zone for each
  /// touch, a request asked for in one and waited for in another fails to
  /// nobody: an error never crosses from one zone to another, not even to a
  /// `catch` that waits for it.
  Future<void> inOneZone(Future<void> Function() body) {
    final ends = Completer<void>();
    runZonedGuarded(
      () => body().then(ends.complete, onError: ends.completeError),
      _uncaught,
      zoneValues: {this: true},
    );
    return ends.future;
  }

  static String from(StackTrace s) => '$s'
      .split('\n')
      .where((l) => l.contains('package:voiceplatform_app'))
      .take(4)
      .map((l) => l.replaceFirst(RegExp(r'^#\d+ +'), ''))
      .join(' < ');
  int _pointer = 1000;

  Finder control(String label) => find.byWidgetPredicate(
    (w) =>
        w is CallControl &&
        (w.semanticLabel ?? w.label) == label &&
        w.onPressed != null,
  );

  Finder _spoken(String label) => find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.label == label,
  );

  /// Everything on the screen that a tap does something with, by name.
  Map<String, Finder> get buttons {
    final all = <String, Finder>{};
    void add(String name, Finder f) {
      if (f.evaluate().isNotEmpty) all[name] = f;
    }

    for (final e in find.byType(CallControl).evaluate()) {
      final w = e.widget as CallControl;
      final name = w.semanticLabel ?? w.label;
      if (w.onPressed != null) add(name, control(name));
    }
    // One for each caller of a merged call.
    final ends = find.text('End').evaluate().length;
    for (var i = 0; i < ends; i++) {
      add('End ${i + 1}', find.text('End').at(i));
    }
    for (final s in [
      'Swap',
      'Back to call',
      'Hide keypad',
      'Send now',
      'Cancel',
      'Unlock',
      'Update now',
      'Call 000 now',
    ]) {
      add(s, find.text(s));
    }
    add('Talk first', find.textContaining(RegExp(r'^Talk to .+ first$')));
    if (_one<TransferScreen>() != null) {
      add('Mia', find.textContaining('Mia Rossi'));
      add('Priya', find.textContaining('Priya Shah'));
    } else if (_one<KeypadScreen>() != null) {
      add('Call', _spoken('Call'));
    }
    if (find.text('Hide keypad').evaluate().isNotEmpty) {
      for (final k in ['4', '7', '#']) {
        add('key $k', find.text(k));
      }
    }
    for (final tab in AppTab.values) {
      add(
        'tab ${tab.name}',
        find.descendant(
          of: find.byType(VpTabBar),
          matching: find.text(tab.label),
        ),
      );
    }
    for (final r in find.byType(ListTile).evaluate()) {
      final title = (r.widget as ListTile).title;
      if (title is Text) {
        add('sheet ${title.data}', find.widgetWithText(ListTile, title.data!));
      }
    }
    return all;
  }

  static const _endsOrAnswers = {'answer', 'decline', 'toVoicemail', 'hangup'};

  Future<void> tap(String name, {bool twice = false}) async {
    final f = buttons[name];
    if (f == null) return;
    _emergencyUp = false;
    say(twice ? 'double tap $name' : 'tap $name');
    final at = t.getCenter(f.last);
    final shown = shownCall;
    final merged = shown == null ? const <String>{} : _merged(shown);
    if (name == 'Hold' && shown != null) {
      engine.states[shown] == CallState.connected
          ? _heldOnPurpose.add(shown)
          : _heldOnPurpose.remove(shown);
    } else if (name != 'Hang up') {
      // Whatever else takes a call off hold is the person's own doing.
      _heldOnPurpose.clear();
    }
    _lastTap = (name, now(), {...merged, ?shown});
    final before = engine.asked.length;
    engine.tap++;
    touch(at);
    await t.pump();
    if (twice) {
      await t.pump(const Duration(milliseconds: 80));
      touch(at);
      await t.pump();
      await t.pump(const Duration(milliseconds: 250));
    }
    final asked = engine.asked.sublist(before);
    final ended = {
      for (final a in asked)
        if (_endsOrAnswers.contains(a.what)) a.callId,
    };
    if (name == 'Hang up' && merged.isNotEmpty) {
      // Everybody, unless one has gone meanwhile.
      if (!merged.containsAll(ended)) {
        throw BrokenRule('Hang up on $merged reached $ended');
      }
      final left = merged.difference(ended);
      if (ended.isNotEmpty && left.any(engine.states.containsKey)) {
        throw BrokenRule('Hang up on $merged left $left');
      }
      return;
    }
    if (ended.length > 1) {
      throw BrokenRule('one tap reached ${ended.length} calls: $asked');
    }
    if (name.startsWith('End ')) {
      if (ended.isNotEmpty && !merged.contains(ended.single)) {
        throw BrokenRule('End was for one of $merged and reached $ended');
      }
      return;
    }
    if (ended.isNotEmpty && ended.single != shown) {
      throw BrokenRule('the tap was for $shown and reached ${ended.single}');
    }
  }

  /// The callers in one call with [id], as the app has it.
  Set<String> _merged(String id) => {
    for (final x in c.read(callsTogetherProvider.notifier).withCall(id)) x.id,
  };

  (String, DateTime, Set<String> on)? _lastTap;
  final _heldOnPurpose = <String>{};
  String? _heardTooSoon;

  /// From a resume on somebody hears the room. So it always has a tap behind it,
  /// and after Hang up it is for the one call that waited, with nobody else there.
  void _resumed(String id) {
    final tap = _lastTap;
    if (tap == null || now().difference(tap.$2) > const Duration(seconds: 5)) {
      _heardTooSoon = '$id is taken off hold with nobody tapping';
      return;
    }
    if (tap.$1 != 'Hang up') return;
    final others = {
      for (final x in engine.activeCalls)
        if (x.id != id && !_merged(id).contains(x.id)) x.id: x.state.name,
    };
    if (others.isNotEmpty) {
      _heardTooSoon = '$id is taken off hold after Hang up, with $others there';
    } else if (_heldOnPurpose.contains(id)) {
      _heardTooSoon = '$id was put on hold on purpose, and Hang up took it off';
    } else if (!tap.$3.any((x) => engine.ends[x] == EndReason.local)) {
      _heardTooSoon = '$id is taken off hold, and the far end hung up';
    }
  }

  // -------------------------------------------------------------- phone

  bool inFront = true;

  void back() {
    if (!inFront) return;
    inFront = false;
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
  }

  void front() {
    if (inFront) return;
    inFront = true;
    final first = _hidden;
    _hidden = false;
    for (final s in [
      if (!first) ...[AppLifecycleState.hidden, AppLifecycleState.inactive],
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
  }

  void network({required bool on}) {
    platform.network = on;
    on ? engine.networkComes() : engine.networkGoes();
  }

  /// A tap on a call's own notice, perhaps just as the call ends.
  void _notice() {
    final id = engine.states.keys.lastOrNull ?? _lastCall;
    if (id == null) return;
    _emergencyUp = false;
    final rings = engine.states[id] == CallState.incoming;
    say('the notice of $id');
    _ui._out.add(
      VpUiRequest(
        rings || !engine.anyUp
            ? VpUiRequestKind.showIncoming
            : VpUiRequestKind.showCall,
        id,
      ),
    );
  }

  String? _lastCall;

  // --------------------------------------------------------------- steps

  /// Where the user was before the calls that are up, and since.
  final _wasOn = <String>{};
  String _path = Routes.starting;

  /// Where the end of the last call led, and it wasn't one of those.
  String? _lost;

  void _moved() {
    final from = _path;
    _path = path;
    if (isCallRoute(_path) || _path == from) return;
    if (isCallRoute(from) &&
        engine.activeCalls.isEmpty &&
        signedIn &&
        c.read(updateRequiredProvider) == null &&
        !_wasOn.contains(Routes.update) &&
        !_wasOn.contains(_path) &&
        // Signed in meanwhile, the start page is the keypad.
        !(_path == Routes.keypad && _wasOn.contains(Routes.starting))) {
      _lost = 'back on $_path, and was on $_wasOn';
    }
    _wasOn.add(_path);
  }

  /// What there is more of in this run: nothing, the emergency sheet, starts of
  /// the app, or Apple's screens.
  late final _Mood _mood = _Mood.values[seed % _Mood.values.length];

  Future<void> _mergeTwo() async {
    say('two calls, merged');
    for (final n in _dials.take(2)) {
      final id = engine.ring(n);
      if (id == null) return;
      await settle();
      unawaited(engine.answer(id).catchError((_) {}));
      await settle();
    }
    await tap('Merge');
    await settle();
  }

  Future<void> step({required bool account}) async {
    if (fromMerge && inFront && !engine.anyUp && engine.quiet) {
      await _mergeTwo();
    } else if (fromMerge &&
        inFront &&
        engine.quiet &&
        engine.states.length == 2 &&
        engine.states.keys.every(engine.isMerged) &&
        chance(3)) {
      final n = _dials[2];
      say('a third during the merge, $n: ${engine.ring(n)}');
      await settle();
      return tap('Answer');
    }
    if (!engine.anyUp && engine.quiet && !isCallRoute(path)) _wasOn.clear();
    if (!isCallRoute(path)) _wasOn.add(path);
    final up = engine.states;
    final far = random.nextInt(100);
    if (!inFront) {
      if (chance(2)) {
        say('to the front');
        front();
      } else if (account && chance(_mood == _Mood.starts ? 3 : 12)) {
        await startStep();
      } else {
        await _farStep(up);
      }
    } else if (_mood == _Mood.sheet && chance(5)) {
      say('dial an emergency number');
      emergency();
    } else if (_mood == _Mood.starts && account && chance(10)) {
      say('to the back');
      back();
    } else if (account && chance(7)) {
      await _accountStep();
    } else if (far < 40) {
      await _farStep(up);
    } else if (far < 92) {
      await _userStep();
    } else {
      _phoneStep();
    }
    _lastCall = engine.states.keys.lastOrNull ?? _lastCall;
    // Often the next thing comes while this one is still under way.
    if (chance(3)) {
      await t.pump(Duration(milliseconds: random.nextInt(120)));
    } else {
      await settle();
      check();
    }
  }

  Future<void> _userStep() async {
    final all = buttons;
    if (all.containsKey('Call') && chance(3)) {
      final n = pick(_dials);
      say('dial $n');
      c.read(dialledProvider.notifier).set(n);
      await t.pump();
      return tap('Call', twice: chance(4));
    }
    if (chance(12)) {
      return goBack();
    }
    if (all.isEmpty) return;
    // Calls are what this is about: their buttons more often than the tabs.
    final calls = [
      for (final n in all.keys)
        if (!n.startsWith('tab ')) n,
    ];
    final name = pick(calls.isEmpty || chance(5) ? all.keys.toList() : calls);
    await tap(name, twice: chance(6));
  }

  void goBack() {
    say('Back');
    _emergencyUp = false;
    // At the root it leaves the app, and that has no answer here.
    unawaited(t.binding.handlePopRoute());
  }

  /// The app goes to another page by itself.
  void goTo(String to) {
    _emergencyUp = false;
    c.read(routerProvider).go(to);
  }

  Future<void> _farStep(Map<String, CallState> up) async {
    if (up.isEmpty || (up.length < 3 && chance(4))) {
      if (!engine.registered) return;
      final n = pick(_dials);
      say('ring from $n: ${engine.ring(n)}');
      if (up.length < 2 && chance(5)) say('and ${engine.ring(pick(_dials))}');
      return;
    }
    final id = pick(up.keys.toList());
    if (ios && chance(_mood == _Mood.apple ? 2 : 4)) {
      return _appleStep(id, up[id]!);
    }
    switch (up[id]!) {
      case CallState.dialling when chance(2):
        say('$id rings there');
        engine.farRings(id);
      case CallState.dialling || CallState.ringing when !chance(4):
        say('$id is answered');
        engine.farAnswers(id);
      case CallState.connected when chance(3):
        say('$id holds us');
        engine.farHolds(id);
      case CallState.heldByRemote when !chance(4):
        say('$id takes us back');
        engine.farResumes(id);
      default:
        say('$id ends');
        engine.farEnds(id, EndReason.remote);
    }
  }

  /// On Apple's own screens, over the app or the lock screen.
  void _appleStep(String id, CallState state) {
    if (state == CallState.incoming && !chance(3)) {
      say("$id is answered on Apple's screen");
      final r = VpUiRequest(VpUiRequestKind.showCall, id);
      _emergencyUp =
          _emergencyUp && find.byType(EmergencySheet).evaluate().isNotEmpty;
      final ui = _ui;
      engine.appleAnswers(id, () => ui._out.add(r));
    } else if (state != CallState.incoming && chance(2)) {
      say("mute on Apple's screen");
      engine.appleMutes();
    } else {
      say("$id is ended on Apple's screen");
      engine.appleEnds(id);
    }
  }

  Future<void> startStep() async {
    final seen = !inFront ? chance(3) : true;
    final n =
        ios &&
            platform.personOf(engine.account?.authUsername ?? '') != null &&
            chance(2)
        ? pick(_numbers)
        : null;
    say(
      'the app ends and starts again${n == null ? '' : ', for a call from $n'}'
      '${seen ? '' : ', with nobody looking'}',
    );
    await restart(seen: seen, pushed: n);
  }

  void _phoneStep() {
    switch (random.nextInt(8)) {
      case 7:
        _notice();
      case 0:
        say('to the back');
        back();
      case 1:
        say('the next command is refused');
        engine.refuseNext = true;
      case 2:
        say('the next command fails later');
        engine.failNext = true;
      case 3:
        final bt = !engine.routes.contains(AudioRoute.bluetooth);
        say('Bluetooth ${bt ? 'on' : 'off'}');
        engine.devices({
          AudioRoute.earpiece,
          AudioRoute.speaker,
          if (bt) AudioRoute.bluetooth,
        }, bt ? AudioRoute.bluetooth : AudioRoute.earpiece);
      case 4:
        say('dial an emergency number');
        emergency();
      case 5:
        say('access tokens expire');
        platform.expireTokens();
      case 6:
        final on = !engine.microphone;
        say('microphone ${on ? 'on' : 'off'}');
        engine.microphone = mic.granted = mic.grantOnRequest = on;
    }
  }

  /// Through the app's one way to place a call, on the keypad. Nothing is
  /// typed: the number goes in as a contact's would.
  void emergency() {
    final f = buttons['Call'];
    if (f == null) return;
    // With the sheet open already, this tap beside it closes that one.
    _emergencyUp = false;
    c.read(dialledProvider.notifier).set(pick(['000', '112', '106']));
    touch(t.getCenter(f.last));
  }

  Future<void> _accountStep() async {
    _emergencyUp = false;
    switch (random.nextInt(13)) {
      case 8:
        refuse(on: !store.refuses);
      case 9 || 10:
        await startStep();
      case 0 || 1 when signedIn:
        say('sign out');
        signOut();
      case 2 when signedIn:
        say('signed out by the admin');
        platform.revoke((c.read(authProvider) as SignedIn).deviceId);
        extras.push(VpPushType.signedOut);
      case 3:
        final on = !platform.network;
        say('network ${on ? 'back' : 'lost'}');
        network(on: on);
      case 4:
        platform.refusesSip = !platform.refusesSip;
        say('SIP ${platform.refusesSip ? 'refused' : 'taken again'}');
      case 5:
        platform.ill = !platform.ill;
        say('platform ${platform.ill ? 'ill' : 'well'}');
      case 6:
        final raise = c.read(updateRequiredProvider) == null;
        say('minimum version ${raise ? 'raised' : 'lowered'}');
        c
            .read(updateRequiredProvider.notifier)
            .set(raise ? configWithMinimum('9.0.0') : null);
      case 7:
        say('some time');
        await t.pump(Duration(seconds: random.nextInt(400)));
      default:
        if (signedIn) return;
        final who = pick(['ava', 'ben']);
        say('sign in as $who');
        await signIn(who);
    }
  }

  // ---------------------------------------------------------------- rules

  Future<void> settle() async {
    if (!inFront) return t.pump(const Duration(seconds: 1));
    for (var i = 0; i < 80; i++) {
      await t.pump(const Duration(milliseconds: 60));
      if (engine.quiet && platform.pending == 0) break;
    }
    // The buttons' half second after a change of call.
    for (final ms in [20, 20, 520, 20]) {
      await t.pump(Duration(milliseconds: ms));
    }
  }

  Never _broken(String rule) => throw BrokenRule(rule);

  /// It was there at the last look, and nothing has been tapped since.
  bool _emergencyUp = false;

  void check() {
    if (_lost case final l?) _broken(l);
    if (_unsaid case final u?) _broken(u);
    if (_late case final l?) _broken(l);
    final e = t.takeException();
    if (e != null) _broken('an exception: $e');
    if (engine.emergencyReached ||
        engine.asked.any(
          (a) => a.what == 'call' && isEmergencyNumber(a.callId!),
        )) {
      _broken('an emergency number reached the engine');
    }
    // Also when the second goes out long after the tap.
    if (engine.wentOut.values.any((n) => n > 1)) {
      _broken('one tap made more than one call');
    }
    if (_heardTooSoon case final h?) _broken(h);
    if (!engine.quiet) return;
    // A merge and another call are never live together: one of the two would hear
    // nobody, and the person wouldn't know.
    final live = [
      for (final MapEntry(:key, :value) in engine.states.entries)
        if (value == CallState.connected && !engine.stayedLive.contains(key))
          key,
    ];
    if (live.any(engine.isMerged) && !live.every(engine.isMerged)) {
      _broken('$live are live, and only some of them are merged');
    }
    final together = c.read(callsTogetherProvider);
    final merged = {
      for (final id in engine.states.keys)
        if (engine.isMerged(id)) id,
    };
    if (together.length != merged.length || !together.containsAll(merged)) {
      _broken('the app takes $together for merged, and it is $merged');
    }
    if (!inFront) return;
    // Only the person closes the emergency sheet, whatever the calls do.
    final emergency = find.byType(EmergencySheet).evaluate().isNotEmpty;
    if (_emergencyUp && !emergency) {
      _broken('the emergency sheet went by itself');
    }
    _emergencyUp = emergency && signedIn;
    if (emergency) {
      if (signedIn && !locked && !_hits(find.text('Cancel'))) {
        _broken('nothing closes the emergency sheet');
      }
      return;
    }
    final up = engine.states;
    final screen = shownCall;
    if (screen != null && !up.containsKey(screen)) {
      _broken('$screen has ended and is on the screen');
    }
    if (isCallRoute(path) && screen == null && !locked) {
      _broken('$path shows no call');
    }
    if (find.byType(BottomSheet).evaluate().length > 1) {
      _broken('two sheets at once');
    }
    if (up.isEmpty) return;
    if (!signedIn && c.read(authProvider) is! AuthStarting) return;
    final ringing = [
      for (final MapEntry(:key, :value) in up.entries)
        if (value == CallState.incoming) key,
    ];
    if (ringing.isNotEmpty) {
      final incoming = _one<IncomingScreen>();
      if (incoming == null || !ringing.contains(incoming.callId)) {
        _broken('$ringing ring and $path shows');
      }
      final sheet = _one<MicrophoneSheet>();
      if (sheet != null && sheet.answerCallId != incoming.callId) {
        _broken(
          'a sheet about ${sheet.answerCallId} covers ${incoming.callId}',
        );
      }
      if (_sheetOpen) return;
      for (final b in ['Answer', 'Decline']) {
        if (!_hits(control(b))) _broken('$ringing ring and $b is out of reach');
      }
      return;
    }
    final call = _one<InCallScreen>();
    if (call != null) return _checkCall(call.callId, up);
    if (_one<TransferScreen>() != null) return;
    if (find.text('Back to call').evaluate().isNotEmpty) return;
    // A tab: the keypad, with its way back, is one tap away.
    if (find.byType(VpTabBar).evaluate().isEmpty) {
      _broken('$up are up and $path has no way to them');
    }
    if (_one<KeypadScreen>() != null) {
      _broken('$up are up and the keypad says nothing');
    }
  }

  bool get locked => find.text('Unlock').evaluate().isNotEmpty;
  bool get _sheetOpen => find.byType(BottomSheet).evaluate().isNotEmpty;

  void _checkCall(String id, Map<String, CallState> up) {
    if (!_sheetOpen && !_hits(control('Hang up'))) {
      _broken('Hang up is out of reach');
    }
    final controls = {
      for (final e in find.byType(CallControl).evaluate())
        (e.widget as CallControl).label: e.widget as CallControl,
    };
    final state = up[id]!;
    final mute = controls['Mute'];
    if (mute != null && mute.on != engine.muted) {
      _broken('Mute shows ${mute.on} and the engine has ${engine.muted}');
    }
    final hold = controls['Hold'];
    if (hold != null && hold.on != (state == CallState.heldByMe)) {
      _broken('Hold shows ${hold.on} and $id is ${state.name}');
    }
    final speaker = controls['Speaker'];
    if (speaker != null &&
        speaker.on != (engine.route != AudioRoute.earpiece)) {
      _broken(
        'Speaker shows ${speaker.on} and the route is ${engine.route.name}',
      );
    }
    final others = {...up}..remove(id);
    for (final (words, right) in [
      (
        '· on hold',
        {CallState.heldByMe, CallState.heldByRemote, CallState.transferring},
      ),
      (RegExp('· (on this call|connected)'), {CallState.connected}),
      ('· calling', {CallState.dialling, CallState.ringing}),
    ]) {
      final said = find.textContaining(words).evaluate().length;
      final are = others.values.where(right.contains).length;
      if (said != are) {
        final what = words is RegExp ? words.pattern : words;
        _broken('$said others are said to be "$what" of $others');
      }
    }
    if (controls.containsKey('Complete transfer') && others.isEmpty) {
      _broken('Complete transfer, and there is nobody to transfer');
    }
  }

  /// Every text on the screen.
  Iterable<String> get texts sync* {
    for (final e in find.byType(RichText).evaluate()) {
      yield (e.widget as RichText).text.toPlainText();
    }
  }

  void checkPeople() {
    // In the background nothing is drawn, so what was there stays till then.
    if (!inFront) return;
    final auth = c.read(authProvider);
    for (final who in ['ava', 'ben']) {
      if (auth is SignedIn && who == person) continue;
      for (final s in texts) {
        if (s.contains(markOf(who))) {
          _broken(
            '"$s" shows, and ${auth is SignedIn ? person : 'nobody'} is signed in',
          );
        }
      }
    }
  }
}
