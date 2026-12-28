import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../auth/auth.dart';
import '../auth/pending_sign_out.dart' show isPlatformError;
import '../auth/version.dart';
import '../calls/call_actions.dart';
import '../calls/dial_only.dart';
import '../calls/me_state.dart';
import '../net/api.dart';
import '../theme/theme_preference.dart';
import 'fake_call_engine.dart';
import 'full_screen_access.dart';
import 'kept_account.dart';
import 'kept_use.dart';
import 'push_token_input.dart';
import 'sign_out_order.dart';
import 'sip_retry.dart';

/// Which CallEngine the build uses: `--dart-define=VP_ENGINE=linphone|fake`.
/// Debug builds default to the fake (screens without SIP); release and
/// profile builds to liblinphone.
const engineKind = String.fromEnvironment(
  'VP_ENGINE',
  defaultValue: kDebugMode ? 'fake' : 'linphone',
);

/// The app's one CallEngine. Tests override it with a scripted FakeCallEngine.
final callEngineProvider = Provider<CallEngine>((ref) {
  if (engineKind == 'linphone') return VpLinphoneEngine();
  final engine = FakeCallEngine();
  ref.onDispose(engine.dispose);
  return engine;
});

/// The latest snapshot of one call, ended included.
final callSnapshotProvider = StreamProvider.autoDispose
    .family<CallSnapshot, String>((ref, id) async* {
      final engine = ref.watch(callEngineProvider);
      for (final c in engine.activeCalls) {
        if (c.id == id) yield c;
      }
      yield* engine.calls.where((c) => c.id == id);
    });

/// Every call the engine holds right now, refreshed on each change.
final activeCallsProvider = StreamProvider<List<CallSnapshot>>((ref) async* {
  final engine = ref.watch(callEngineProvider);
  yield engine.activeCalls;
  await for (final _ in engine.calls) {
    yield engine.activeCalls;
  }
});

/// Engine audio routes, for the speaker button and the route sheet.
final audioStateProvider = StreamProvider<AudioState>(
  (ref) => ref.watch(callEngineProvider).audio,
);

/// Each return of the app to the foreground (an [AppLifecycleListener]).
/// Tests override it with their own stream.
final appResumesProvider = Provider<Stream<void>>((ref) {
  final resumes = StreamController<void>.broadcast();
  final listener = AppLifecycleListener(onResume: () => resumes.add(null));
  ref.onDispose(() {
    listener.dispose();
    resumes.close();
  });
  return resumes.stream;
});

/// Completes once every call the native side holds has reached
/// [CallEngine.activeCalls]. A push may have started the engine before
/// Flutter ran, and then the app hears of its calls a moment late. The engine
/// asked for them when it was made, and the channel answers in order.
final engineCaughtUpProvider = Provider<Future<void> Function()>((ref) {
  final engine = ref.watch(callEngineProvider);
  return () async {
    if (engine is! VpLinphoneEngine) return;
    try {
      await engine.isKeyguardLocked();
    } catch (_) {}
  };
});

/// Has the engine refuse new calls, so none shows or starts while the last ones
/// finish. Only the iPhone's can; elsewhere [engineSessionProvider] declines a
/// new call when it hears of it.
final refuseNewCallsProvider = Provider<Future<void> Function(bool)>((ref) {
  final engine = ref.watch(callEngineProvider);
  return (on) async {
    if (engine is VpLinphoneEngine) await engine.refuseNewCalls(on);
  };
});

/// Whether the phone has a call that isn't the engine's: a mobile call, or
/// another app's, also one on hold. Only an iPhone tells. On Android such a call
/// has put ours on hold, unless it is on hold itself.
final otherPhoneCallProvider = Provider<Future<bool> Function()>((ref) {
  final engine = ref.watch(callEngineProvider);
  return () async => engine is VpLinphoneEngine && await engine.hasOtherCall();
});

/// Among the settings: when the platform refused the SIP account of
/// late ([SipRetry]), in milliseconds.
const sipRefusalsKey = 'vp.sipRefusals';

/// iPhone: whether a push has a call on the screen that the engine may have no
/// INVITE for yet. False elsewhere.
final pushedCallProvider = Provider<Future<bool> Function()>((ref) {
  final engine = ref.watch(callEngineProvider);
  return () async =>
      defaultTargetPlatform == TargetPlatform.iOS &&
      engine is VpLinphoneEngine &&
      await engine.hasPushedCall();
});

/// iPhone: whether iOS has the app in the background, or inactive. It can start it
/// there, for a push or a task, and Dart may run then too. False elsewhere. For
/// what may only be asked in front; what shows on the screen goes by [appIsAway].
final inBackgroundProvider = Provider<Future<bool> Function()>((ref) {
  final engine = ref.watch(callEngineProvider);
  return () async =>
      defaultTargetPlatform == TargetPlatform.iOS &&
      engine is VpLinphoneEngine &&
      await engine.inBackground();
});

/// iPhone: whether a call is up or on its way, so that a new SIP password, which
/// drops this phone's contacts, has to wait. False elsewhere.
final callInTheWayProvider = Provider<Future<bool> Function()>((ref) {
  return () async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return false;
    await ref.read(engineCaughtUpProvider)();
    return await ref.read(pushedCallProvider)() ||
        ref.read(callEngineProvider).activeCalls.isNotEmpty;
  };
});

/// iPhone: registers with the account the native side keeps for pushes, if it is
/// the given device's ([VpLinphoneEngine.registerStored]). Android's is
/// [keptSipAccountProvider].
final registerStoredProvider = Provider<Future<bool> Function(String deviceId)>(
  (ref) {
    final engine = ref.watch(callEngineProvider);
    return (deviceId) async =>
        engine is VpLinphoneEngine && await engine.registerStored(deviceId);
  },
);

/// Signed in, and the app has no SIP credentials to register with: the platform
/// couldn't be asked, or gave none. `notConnectedProvider` shows it.
final credentialsMissingProvider =
    NotifierProvider<CredentialsMissingNotifier, bool>(
      CredentialsMissingNotifier.new,
    );

class CredentialsMissingNotifier extends Notifier<bool> {
  @override
  bool build() => false;
  void set(bool missing) => state = missing;
}

/// Whether the app is where nobody sees it. Something over part of it
/// ([AppLifecycleState.inactive]) doesn't count.
bool appIsAway() => const {
  AppLifecycleState.hidden,
  AppLifecycleState.paused,
  AppLifecycleState.detached,
}.contains(WidgetsBinding.instance.lifecycleState);

/// Has [engineSessionProvider] register again at once: a tap on "Not
/// connected". Nothing happens while the refusals ([SipRetry]) don't allow it,
/// or with a call up, which a new account could disturb.
class RegisterNow {
  final _asked = StreamController<void>.broadcast();
  Stream<void> get asked => _asked.stream;
  void call() => _asked.add(null);
}

final registerNowProvider = Provider<RegisterNow>((ref) {
  final r = RegisterNow();
  ref.onDispose(r._asked.close);
  return r;
});

/// Starts and registers the engine while someone is signed in. Signed out,
/// it unregisters and stops.
///
/// Q356-1 (TJ, 22 Nov): a normal start registers with the account the
/// engine keeps encrypted on the phone ([KeptSipAccount]); the app asks
/// `POST /devices/me/sip-credentials` for a new one only when none is kept,
/// the kept one is refused (401 or 403), or it is 7 days old
/// ([keptAccountMaxAge]). Fresh credentials go straight into `register()`;
/// the password is never read back into Dart or logged (APP4). Sign-out
/// wipes the kept account before it returns, with the session itself
/// (`AuthController`), and a new sign-in never registers with one from before;
/// a removed device's password is refused by the edge at once, and the POST
/// that follows answers `device_revoked`.
///
/// A start or registration that fails (offline, or Android refusing the
/// engine's service while the phone is locked) is tried again the next time
/// the app comes to the foreground, and by itself while it stays there
/// ([SipRetry]); until then only the copy the native side keeps for push wakes
/// registers. A refused account, kept or fresh, gets new credentials the same
/// way, whether or not the engine goes on sending the refused ones.
///
/// The platform's API gives no answer: the phone registers once with the account
/// it keeps, so that calls ring and go out meanwhile. New credentials follow when
/// the API is back, never under a call.
///
/// iPhone: below the minimum version (APP7) it unregisters and stops too,
/// whoever is signed in, but only once the calls already up have ended; a new
/// one is refused meanwhile. Android goes on registering there.
///
/// Not re-run otherwise: each POST rotates the password and drops the binding.
/// A resume asks for a new one only once the account in use is 7 days old, with
/// no call up.
final engineSessionProvider = Provider<void>((ref) {
  final engine = ref.watch(callEngineProvider);
  var started = false;

  /// Notifications are asked once per process, however often [up] starts
  /// the engine.
  var askedNotifications = false;

  /// The [session] whose sign-in has had the full-screen check. Signing out
  /// clears the "asked" flag, so each new sign-in checks again.
  var fullScreenAskedSession = -1;

  /// The microphone, asked once per sign-in after the notifications prompt
  /// (FU43). Asked only when a call started, a first call answered on a
  /// locked phone raised the prompt behind the lock screen and went out with
  /// no audio. Refused here, the call screens ask again when a call starts;
  /// it isn't asked again on the next app start (a second refusal would make
  /// Android stop asking), nor with a call up (Answer asks for it itself).
  Future<void> micAtSignIn(bool Function() gone) async {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      if (gone() || (prefs.getBool(micAskedAtSignInKey) ?? false)) return;
      if (engine.activeCalls.isNotEmpty) return;
      await prefs.setBool(micAskedAtSignInKey, true);
      final perms = ref.read(micPermissionProvider);
      if (!gone() && !await perms.isGranted()) await perms.request();
    } catch (_) {}
  }

  /// The last [up] reached `register()`.
  var registered = false;

  /// The engine is registering with the kept account (not a fresh POST), and
  /// when its password was issued (either way), for the 7-day check.
  var onKept = false;
  DateTime? inUseIssuedAt;

  /// The account in use was refused, and the engine keeps that one, as
  /// register() keeps a fresh password before it registers: skip it until a POST
  /// has gone through (3500: after a refusal, only new credentials).
  var forceFresh = false;

  /// The sign-in the kept account belongs to ([SignInCount]): at a start, the
  /// stored session's. After a new sign-in there is none until a POST has gone
  /// through, so an account that wouldn't be wiped never registers the last
  /// person's extension.
  var keptFor = 0;
  int signIn() => ref.read(signInCountProvider).value;

  /// A refusal no run has acted on yet (cleared when a run reaches the POST).
  var refusalPending = false;

  /// The engine tried the account it keeps by itself, for a push, and it was
  /// refused: only a new one goes out then, never that one again.
  var keptRefused = false;

  /// The platform refused the refresh or the credentials, and hasn't given any
  /// since: its silence afterwards says nothing new.
  var answeredNo = false;

  /// Registered with the kept account because the API gave no answer, once until
  /// the engine is cleared. [registered] stays false: credentials are still due.
  var meanwhile = false;

  /// The engine's last word: registered.
  var onAir = false;

  /// A REGISTER is on its way.
  var connecting = false;

  /// The [session] whose new credentials are in `register()`: a refusal can come
  /// before that returns, and is theirs then.
  var registering = -1;

  DateTime now() => ref.read(clockProvider)();

  /// Bumped by every sign-out ([down]): a run of [upOnce] from an earlier
  /// session stops at its next step and never registers.
  var session = 0;

  /// The [up] in progress and its session: a second request in the same
  /// session waits for it, never overlaps it; a new session starts its own.
  Future<void>? running;
  var runningSession = -1;
  var runningSignIn = -1;

  /// The platform refused the account after `register()`, and nothing has
  /// registered since.
  var refused = false;

  final iosApp = defaultTargetPlatform == TargetPlatform.iOS;

  bool updateRequired() => ref.read(updateRequiredProvider) != null;

  /// iPhone: this version may not register any more.
  bool retired() => iosApp && updateRequired();

  /// One that can't be read is none, and [SipRetry] drops one later than now.
  List<DateTime> keptRefusals() {
    final List<String> kept;
    try {
      kept =
          ref.read(sharedPreferencesProvider).getStringList(sipRefusalsKey) ??
          const [];
    } catch (_) {
      return const [];
    }
    // Far enough for any clock, and inside what a DateTime can hold.
    const most = 8640000000000000;
    return [
      for (final ms in kept.map(int.tryParse))
        if (ms != null && ms >= 0 && ms <= most)
          DateTime.fromMillisecondsSinceEpoch(ms),
    ];
  }

  Future<void> keepRefusals(List<DateTime> all) async {
    try {
      await ref.read(sharedPreferencesProvider).setStringList(sipRefusalsKey, [
        for (final t in all) '${t.millisecondsSinceEpoch}',
      ]);
    } catch (_) {}
  }

  final retry = SipRetry(
    ref.read(clockProvider),
    kept: keptRefusals(),
    keep: (all) => unawaited(keepRefusals(all)),
  );
  Timer? again;
  ref.onDispose(() => again?.cancel());

  bool leaving() => ref.read(authProvider.notifier).leaving;

  /// [apply]'s work, for [tryLater].
  late final void Function() tryNow;

  void missing(bool on) {
    if (ref.read(credentialsMissingProvider) == on) return;
    ref.read(credentialsMissingProvider.notifier).set(on);
  }

  /// Only in front, and not below the minimum version: the return to the front
  /// tries too. Nor under a call, which a new account could disturb.
  void tryLater() {
    again?.cancel();
    again = Timer(retry.next, () {
      if (registered || appIsAway()) return;
      if (updateRequired()) return;
      if (engine.activeCalls.isNotEmpty) return tryLater();
      // A run that goes on, perhaps sending the push token, takes no new one.
      if (running != null) return tryLater();
      tryNow();
    });
  }

  /// Refused twice of late. Shown, and tried again when they no longer count.
  Future<void> rest() async {
    final mine = session;
    // Not while this provider is being built: it changes another.
    await null;
    if (!ref.mounted || mine != session || registered) return;
    missing(true);
    tryLater();
  }

  /// iPhone: the calls that were up when an update became required, while they
  /// last.
  Set<String>? finishing;

  /// The [down] in progress: a new sign-in waits for its unregister.
  Future<void>? stopping;

  /// The running [up] is in a local step (the engine's start, or
  /// `register()`), which [down] waits for. In its network steps (the FCM
  /// token, the PUT, the POST) [down] doesn't wait: the run stops at its next
  /// check, so an offline sign-out isn't held up by an HTTP timeout.
  var inLocalStep = false;

  final push = ref.read(pushTokensProvider);
  final isIphone = push?.isApns ?? false;

  /// iPhone: a token the API hasn't taken yet, sent again at the next resume.
  /// Android's goes with the next token or sign-in, as before.
  String? owedToken;

  /// iPhone: a token the API refused as it is ([isRefusedPushToken]).
  String? refusedToken;

  /// True when the API took it; the native "not yet sent" flag is cleared then.
  Future<bool> putPushToken(String token) async {
    /// iPhone: another token came while [token] was on its way, and [token] may have
    /// got to the platform after it. The new one goes once more.
    bool isOld(int mine) {
      if (!isIphone || !ref.mounted || mine != session) return false;
      final now = ref.read(pushTokensProvider)?.current;
      if (now == null || now == token) return false;
      unawaited(putPushToken(now));
      return true;
    }

    // Null on an iPhone until the platform can send through APNs.
    final t = ref.read(pushTokensProvider)?.forApi(token);
    if (t == null) return false;
    if (isIphone) {
      if (token == refusedToken) return false;
      owedToken = token;
    }
    final mine = session;
    try {
      await ref
          .read(appApiProvider)
          .device
          .putDevicesMePushToken(body: pushTokenInput(t));
    } catch (e) {
      if (isIphone && mine == session && isRefusedPushToken(e)) {
        refusedToken = token;
        if (owedToken == token) owedToken = null;
      }
      isOld(mine);
      // Sent again with the next token or sign-in.
      return false;
    }
    // For the sign-in before this one: the platform has a new device now.
    if (isIphone && mine != session) return false;
    if (isOld(mine)) return false;
    if (owedToken == token) owedToken = null;
    await ref.read(pushTokensProvider)?.markTokenSent();
    return true;
  }

  /// iPhone: how many numbers the user has, for the system's call screen, which
  /// then says which line was called (IOS-29). Caller IDs are the nearest thing
  /// the platform tells. Not known: nothing is said, and no line is shown.
  void tellLines() {
    if (!isIphone || engine is! VpLinphoneEngine) return;
    if (ref.read(authProvider) is! SignedIn) return;
    final ids = ref.read(callerIdsProvider).value;
    if (ids == null || ids.isEmpty) return;
    final numbers = {
      for (final c in ids)
        if (c.value != 'withheld') c.value,
    };
    unawaited(engine.userHasLines(numbers.length));
  }

  /// Whose sign-in it is; null when nobody is signed in.
  String? device() => switch (ref.read(authProvider)) {
    SignedIn(:final deviceId) => deviceId,
    _ => null,
  };

  Future<bool> keptIsGood() async {
    final d = device();
    return d != null && await ref.read(keptUseProvider).isGood(d);
  }

  /// Once no call is up, or somebody signs out.
  Future<void> callsOver() async {
    if (engine.activeCalls.isEmpty) return;
    final over = Completer<void>();
    void look() {
      if (!over.isCompleted &&
          (engine.activeCalls.isEmpty || ref.read(authProvider) is! SignedIn)) {
        over.complete();
      }
    }

    final calls = engine.calls.listen((_) => look());
    // A call can go without a word when the engine stops.
    final looks = Timer.periodic(const Duration(seconds: 2), (_) => look());
    ref.onDispose(looks.cancel);
    try {
      await over.future;
    } finally {
      looks.cancel();
      unawaited(calls.cancel());
    }
  }

  /// One REGISTER at a time, whoever sent it (a push too): the next user of the
  /// kept password waits for its answer, as a password that is refused would be
  /// refused twice, and one that is replaced meanwhile is refused as well. False
  /// when there is no answer in more than the 32 s that SIP allows for one.
  Future<bool> settled() async {
    for (var i = 0; i < 200 && connecting; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return !connecting;
  }

  Future<void> startEngine() async {
    if (started) return;
    inLocalStep = true;
    try {
      await engine.start();
    } finally {
      inLocalStep = false;
    }
    started = true;
  }

  /// The API gives no answer: calls through the account the phone keeps, if it
  /// is this sign-in's, no older than [KeptUse.limit] and never refused. One try.
  /// Refused, it counts as any other ([SipRetry]), and only a new password goes
  /// out after it, whenever the app is opened.
  Future<void> meanwhileOnce(int mine) async {
    final under = signIn();
    // Nor in the background, where a push does it, nor while an earlier refusal
    // still counts: the edge bans an address for them.
    bool may() =>
        ref.mounted &&
        mine == session &&
        under == signIn() &&
        !leaving() &&
        !answeredNo &&
        !meanwhile &&
        !onAir &&
        !(forceFresh || refused || keptRefused) &&
        keptFor == under &&
        retry.rested &&
        !updateRequired() &&
        !appIsAway() &&
        engine.activeCalls.isEmpty;
    final s = ref.read(authProvider);
    if (s is! SignedIn || !may()) return;
    if (!await ref.read(keptUseProvider).mayServe(s.deviceId) || !may()) return;
    try {
      // A push may have registered it, with nobody here to hear of it.
      if (iosApp) await ref.read(engineCaughtUpProvider)();
      if (!await settled() || !may()) return;
      await startEngine();
      if (!may()) return;
      onKept = meanwhile = true;
      inLocalStep = true;
      try {
        // The push details it was kept with stay.
        final used = iosApp
            ? await ref.read(registerStoredProvider)(s.deviceId)
            : await ref.read(keptSipAccountProvider)?.register() ?? false;
        if (!used) onKept = false;
      } finally {
        inLocalStep = false;
      }
    } catch (_) {
      // Nothing kept that can be read, or Android refuses the service.
    }
  }

  Future<void> runOnce(Future<void> Function(int mine) what) {
    final mine = session;
    final run = what(mine);
    running = run;
    runningSession = mine;
    runningSignIn = signIn();
    unawaited(
      run.whenComplete(() {
        if (identical(running, run)) running = null;
      }),
    );
    return run;
  }

  /// Every `POST /devices/me/sip-credentials` rotates the device's SIP
  /// password and the API drops its contacts, so everything that can fail
  /// comes first, and the POST only when `register()` follows at once. The
  /// native side keeps the new account before it registers, so a failed
  /// register still leaves push wakes the new password. A sign-out stops a
  /// run before the POST where it can; after the POST, [down] unregisters,
  /// which clears the kept account.
  Future<void> upOnce(int mine) async {
    // A sign-out moves [SignInCount] on as it begins and [session] only as it
    // ends. A register in between would put back the account just wiped.
    final under = signIn();
    bool gone() => mine != session || under != signIn() || retired();
    registered = false;
    try {
      final wait = stopping;
      if (wait != null) await wait;
      if (gone()) return;
      var notifications = Future<void>.value();
      await startEngine();
      if (gone()) return;
      // Not on an iPhone: CallKit shows calls without it, so asking waits
      // for the first visit to Recents or Messages.
      if (!askedNotifications && !iosApp) {
        askedNotifications = true;
        // Incoming-call notifications need it on Android 13+ (WS3 3.2):
        // asked once signed in, when the app can start ringing.
        notifications = ref.read(micPermissionProvider).requestNotifications();
      }
      // Then the microphone, once per sign-in (FU43), then full-screen
      // access, so a call can show on a locked phone (Android 14+): on every
      // sign-in, since signing out forgets that it was asked.
      if (fullScreenAskedSession != mine) {
        fullScreenAskedSession = mine;
        unawaited(
          notifications.then((_) => micAtSignIn(gone)).whenComplete(() {
            if (!gone()) {
              ref.read(fullScreenPromptProvider.notifier).afterSignIn();
            }
          }),
        );
      }
      // The FCM token for RFC 8599 (pn-provider fcm, pn-param
      // voiceplatform-app) and for the API; null without push (fake engine).
      // On an iPhone, PushKit's token: null when it hasn't come yet.
      final push = ref.read(pushTokensProvider);
      var token = await push?.start();
      if (gone()) return;
      // A token the background registration (after a restart or an update)
      // put in the SIP contact while the app wasn't running: the API sends
      // its pushes (signed_out, voicemail, message) to the old one until it
      // has this. Sent first, whether or not the registration below works.
      if (token != null && push != null && await push.tokenUnsent()) {
        await putPushToken(token);
      }
      // Q356-1: the kept account while it is under 7 days old and not
      // refused; no POST, so no rotation and no dropped contacts.
      final kept = ref.read(keptSipAccountProvider);
      final answered = await settled();
      if (gone()) return;
      if (kept != null &&
          answered &&
          !forceFresh &&
          !keptRefused &&
          keptFor == under &&
          // Refused once, only if the edge has taken it since, in this run.
          (onAir || await keptIsGood())) {
        DateTime? issued;
        try {
          issued = await kept.issuedAt();
        } catch (_) {}
        if (gone()) return;
        if (!keptAccountTooOld(issued, now())) {
          var used = false;
          onKept = true;
          inLocalStep = true;
          try {
            used = await kept.register(push: push?.registerParams(token));
          } catch (_) {
            // Unreadable or not registrable: ask the API below.
          } finally {
            inLocalStep = false;
          }
          if (used) {
            inUseIssuedAt = issued;
            registered = !forceFresh;
            if (gone()) return;
            if (registered) {
              again?.cancel();
              missing(false);
            }
            if (token != null) await putPushToken(token);
            // Refused while this run went on: a new password, now, unless
            // that was the second refusal of late, or a call is up.
            if (!forceFresh || gone() || !retry.mayTry) return;
            if (engine.activeCalls.isNotEmpty) return;
          }
        }
      }
      onKept = false;
      // A push started the app for a call before Flutter ran: its account is in
      // use, and a new password would drop this phone's contacts under it. Also
      // before the INVITE: the edge would lose the call it holds, or ring twice.
      // Looked at again if the request waits ([SessionInterceptor]).
      if (iosApp) {
        final call = await ref.read(callInTheWayProvider)();
        if (!gone() && call) return tryLater();
      } else if (meanwhile && engine.activeCalls.isNotEmpty) {
        return tryLater();
      }
      // Last stop before the POST (it rotates the credentials).
      if (gone()) return;
      registered = false;
      refusalPending = false;
      final c = await ref
          .read(appApiProvider)
          .device
          .postDevicesMeSipCredentials();
      // Signed out meanwhile: no register; [down] is unregistering, which
      // clears the account the native side keeps.
      if (gone()) return;
      // A call came while the platform made the password. It goes on with the
      // account it has, and the new one waits for its end. The one kept is out of
      // date from here on, also if the app ends before that.
      if (engine.activeCalls.isNotEmpty) {
        await ref.read(keptUseProvider).refused(device() ?? '');
        await callsOver();
        if (gone()) return;
      }
      push?.usePlatformParam(c.pushParam);
      // PushKit may have answered during the POST.
      if (push != null && push.isApns) token = push.current;
      refused = false;
      inLocalStep = true;
      registering = mine;
      try {
        await engine.register(
          SipAccount(
            authUsername: c.authUsername,
            password: c.password,
            domain: c.domain,
            outboundProxy: c.outboundProxy,
            displayName: c.displayName,
            expiresSeconds: c.expiresSeconds,
            instanceId: c.instanceId,
            push: push?.registerParams(token),
          ),
        );
      } finally {
        inLocalStep = false;
        registering = -1;
      }
      keptFor = under;
      answeredNo = meanwhile = false;
      final mineNow = device();
      if (mineNow != null && !refused) {
        unawaited(ref.read(keptUseProvider).renewed(mineNow));
      }
      inUseIssuedAt = now();
      // Refused before it returned: [tryLater] has it already.
      registered = !refused;
      if (registered) forceFresh = false;
      if (gone()) return;
      if (registered) {
        again?.cancel();
        missing(false);
      }
      // Again each time: a sign-out by push has the engine forget it.
      tellLines();
      if (token != null) await putPushToken(token);
    } catch (e) {
      if (e is DioException && e.error is CallInTheWay && !gone()) {
        return tryLater();
      }
      // Offline or refused (Android may refuse the engine's service while
      // the phone is locked): retried soon, and on the next resume, sign-in or
      // token.
      if (registered || !ref.mounted || gone()) return;
      final auth = ref.read(authProvider.notifier);
      if (e is DioException && !gaveNoAnswer(e)) {
        // A 401 whose refresh got no answer is none either.
        final expired = e.response?.statusCode == 401 && auth.platformSilent;
        if (!expired) {
          answeredNo = true;
          // The platform's own no outlives the app.
          final d = device();
          if (d != null && _isPlatformsNo(e)) {
            unawaited(ref.read(keptUseProvider).refused(d));
          }
        }
      }
      missing(true);
      retry.failed();
      tryLater();
      if (e is DioException) await meanwhileOnce(mine);
    }
  }

  Future<void> up() async {
    if (retired()) return;
    final now = running;
    if (now != null && runningSession == session && runningSignIn == signIn()) {
      return now;
    }
    return runOnce(upOnce);
  }

  Future<void> registerMeanwhile() async {
    if (running != null) return;
    // A run like any other, so a sign-out waits for its register.
    await runOnce(meanwhileOnce);
    // The token came during it, and found it running.
    if (ref.mounted &&
        !registered &&
        !leaving() &&
        ref.read(authProvider) is SignedIn &&
        ref.read(accessTokenProvider) != null) {
      await up();
    }
  }

  /// No access token, so no credentials either. The token's own arrival starts
  /// [up].
  Future<void> waitForToken() async {
    final mine = session;
    final auth = ref.read(authProvider.notifier);
    if (await auth.refresh()) return;
    if (!ref.mounted || mine != session || retired()) return;
    if (ref.read(authProvider) is! SignedIn) return;
    if (ref.read(accessTokenProvider) != null) return;
    if (!auth.platformSilent) answeredNo = true;
    missing(true);
    retry.failed();
    tryLater();
    await registerMeanwhile();
  }

  // The platform hangs. The request goes on; a run that asks for credentials has
  // [running], so the kept password never goes out beside a new one.
  final slow = ref.read(authProvider.notifier).slowRefreshes.listen((_) {
    if (retired() || ref.read(authProvider) is! SignedIn) return;
    if (!registered) unawaited(registerMeanwhile());
  });
  ref.onDispose(slow.cancel);

  // A refreshed token: VpPushTokens has already updated the engine's
  // contact; the API gets it too.
  if (push != null) {
    final sub = push.tokens.listen((t) {
      if (ref.read(authProvider) is SignedIn) unawaited(putPushToken(t));
    });
    ref.onDispose(sub.cancel);
  }

  /// Every sign-out path, even when the engine never started in this process
  /// (a cold start that refreshes into `device_revoked`): `unregister()` also
  /// clears the SIP account the native side keeps for push wakes, so a later
  /// push can't register it again.
  ///
  /// A run of [up] still going is stopped first (the session moves on). It is
  /// waited for only in a local step ([inLocalStep]): in `register()`, so the
  /// register can never come after this unregister. In a network step it
  /// can't reach `register()` any more: it checks the session first.
  ///
  /// [unregistered] is told once the un-REGISTER is over, or none is needed.
  Future<void> downOnce(void Function() unregistered) async {
    session++;
    again?.cancel();
    retry.worked();
    missing(false);
    finishing = null;
    registered = false;
    refused = false;
    owedToken = null;
    refusedToken = null;
    onKept = false;
    forceFresh = false;
    refusalPending = false;
    keptRefused = false;
    answeredNo = meanwhile = false;
    inUseIssuedAt = null;
    final run = running;
    if (run != null && inLocalStep) {
      try {
        await run;
      } catch (_) {}
    }
    // Read before the unregister: its `cleared` resets [started].
    final wasStarted = started;
    try {
      await engine.unregister();
    } catch (_) {}
    unregistered();
    if (!wasStarted && !started) return;
    try {
      await engine.stop();
    } catch (_) {}
    started = false;
  }

  Future<void> down() {
    final unregister = Completer<void>();
    ref.read(signOutOrderProvider).unregister = unregister.future;
    final run = downOnce(unregister.complete);
    stopping = run;
    unawaited(
      run.whenComplete(() {
        if (identical(stopping, run)) stopping = null;
      }),
    );
    return run;
  }

  void apply(AuthState s, String? token) {
    if (s is SignedIn && token != null) {
      // Refused twice of late. A new sign-in is tried.
      if (session == 0 && !registered && !retry.mayTry) {
        unawaited(rest());
        return;
      }
      unawaited(up());
    } else if (s is SignedIn) {
      if (!retired()) unawaited(waitForToken());
    } else if (s is! AuthStarting) {
      unawaited(down());
    }
  }

  tryNow = () {
    // During a sign-out a register would put the account back.
    if (leaving()) return;
    apply(ref.read(authProvider), ref.read(accessTokenProvider));
  };

  /// iPhone, with an update required: unregister, after the calls that are up.
  Future<void> retire() async {
    unawaited(ref.read(refuseNewCallsProvider)(true));
    await ref.read(engineCaughtUpProvider)();
    if (!ref.mounted || !retired()) return;
    final up = {for (final c in engine.activeCalls) c.id};
    if (up.isEmpty) return unawaited(down());
    finishing = up;
  }

  final callsUp = engine.calls.listen((c) {
    final last = finishing;
    if (last == null) return;
    if (engine.activeCalls.isEmpty) {
      unawaited(down());
    } else if (c.state == CallState.incoming && !last.contains(c.id)) {
      // 486 for this phone only: the user's others go on ringing.
      unawaited(engine.decline(c.id).catchError((Object _) {}));
    }
  });
  ref.onDispose(callsUp.cancel);

  ref.listen<bool>(updateRequiredProvider.select((c) => c != null), (_, yes) {
    if (!iosApp) {
      // The timer stopped below the minimum, and the app may stay open.
      if (!yes && !registered && ref.read(authProvider) is SignedIn) tryLater();
      return;
    }
    if (yes) {
      unawaited(retire());
    } else {
      finishing = null;
      unawaited(ref.read(refuseNewCallsProvider)(false));
      // Still registered while a call was finishing: a new POST would drop it.
      if (registered) return;
      // Refused under a call: new credentials wait for its end here too.
      if (refused && engine.activeCalls.isNotEmpty) return tryLater();
      apply(ref.read(authProvider), ref.read(accessTokenProvider));
    }
  });
  ref.listen<AuthState>(
    authProvider,
    (_, s) => apply(s, ref.read(accessTokenProvider)),
  );
  ref.listen<String?>(accessTokenProvider, (before, t) {
    if (before == null && t != null) apply(ref.read(authProvider), t);
  });

  /// iPhone: the engine stopped while somebody is signed in, which there means a
  /// `signed_out` push. It may be an old one, for the sign-in before this. The
  /// server knows: a good session starts and registers again now, not when the
  /// user next leaves the app and comes back.
  Future<void> recover() async {
    final mine = session;
    bool signedIn() =>
        ref.mounted && mine == session && ref.read(authProvider) is SignedIn;
    if (!signedIn()) return;
    await ref.read(authProvider.notifier).onSignedOutPush();
    // A run that was on its way to register found the engine stopped.
    await running;
    if (signedIn() && !registered) await up();
  }

  // Registration cleared: an unregister, or the engine's service stopped
  // with an account (the native side reports `cleared` then). The next
  // resume starts the engine (a no-op when it runs) and registers again if
  // still signed in. Not on `none`: a new account reports it before it
  // registers.
  bool signedIn() =>
      ref.read(authProvider) is SignedIn &&
      !leaving() &&
      ref.read(accessTokenProvider) != null;

  final cleared = engine.registration.listen((e) {
    connecting = e.state == RegistrationState.progress;
    if (!connecting) onAir = e.state == RegistrationState.ok;
    if (e.state == RegistrationState.ok) {
      retry.worked();
      keptRefused = false;
      // The engine got the refused account through by itself after all. New
      // credentials now would only drop a registration that works.
      if (refused) {
        refused = false;
        forceFresh = false;
        refusalPending = false;
        registered = true;
        again?.cancel();
      }
    }
    if (refusedCredentials(e)) {
      final d = device();
      if (d != null) unawaited(ref.read(keptUseProvider).refused(d));
      final early = registering == session && !refused;
      if (!registered && !onKept && !early) {
        // The engine tried the account it keeps, for a push: the platform counts
        // that too. Not on Android, whose engine repeats a refused password each
        // minute, so that the app would never try again.
        if (iosApp) retry.refusedUnasked();
        keptRefused = true;
        return;
      }
      // Kept or fresh, it counts: the platform sees no difference.
      final kept = onKept;
      onKept = false;
      forceFresh = true;
      registered = false;
      refused = true;
      retry.refused();
      if (!kept ||
          !retry.mayTry ||
          engine.activeCalls.isNotEmpty ||
          ref.read(accessTokenProvider) == null) {
        tryLater();
        return;
      }
      // Q356-1: the kept password refused (401, 403): a new one from the API,
      // now. A run still going acts on it itself (it checks [forceFresh] after
      // its register); otherwise, or if it ended before it could, a new run
      // starts. A refused fresh password waits its turn instead ([SipRetry]),
      // and either waits for a call to end.
      refusalPending = true;
      final run = running;
      void newOne() {
        if (!refusalPending || !signedIn()) return;
        // One may have come while the run went on.
        if (engine.activeCalls.isNotEmpty) return tryLater();
        unawaited(up());
      }

      if (run == null) {
        newOne();
      } else {
        unawaited(run.whenComplete(newOne));
      }
      return;
    }
    if (e.state != RegistrationState.cleared) return;
    registered = false;
    refused = false;
    started = false;
    meanwhile = false;
    if (isIphone) unawaited(recover());
  });
  ref.onDispose(cleared.cancel);

  // Back in the foreground after a start or registration that didn't go
  // through: try again. Registered, a new password only once the one in use
  // is 7 days old, and never with a call up (the POST drops the binding).
  final resumes = ref.read(appResumesProvider).listen((_) {
    // Perhaps on a network again: an old sign-out goes first.
    unawaited(ref.read(authProvider.notifier).sendPendingSignOut());
    if (updateRequired()) {
      // The platform may have lowered the minimum since.
      unawaited(ref.read(appConfigProvider.notifier).check());
    }
    if (retired()) return;
    if (registered) {
      // No token yet, or one the API hasn't heard of: the phone can't ring in
      // the background until both are right.
      if (isIphone) {
        unawaited(push!.askAgain());
        final owed = owedToken;
        if (owed != null) unawaited(putPushToken(owed));
      }
      // Below the minimum the phone keeps the registration it has: the
      // platform would refuse a request for a new password.
      if (updateRequired()) return;
      final issued = inUseIssuedAt;
      if (issued == null || engine.activeCalls.isNotEmpty) return;
      if (!retry.mayTry) return;
      if (!keptAccountTooOld(issued, now()) || !signedIn()) return;
      forceFresh = true;
      registered = false;
    }
    if (ref.read(authProvider) is! SignedIn) return;
    // Not under a call, as in [tryLater]: replacing a refused account while its
    // connection is open also sends the refused password once more.
    if (retry.mayTry && engine.activeCalls.isEmpty) {
      tryNow();
    } else {
      // The timer may have come due in the background.
      tryLater();
    }
  });
  ref.onDispose(resumes.cancel);

  // The engine may fail with an account it has taken ([registered]): that one
  // is tried again as well.
  final asked = ref.read(registerNowProvider).asked.listen((_) {
    if (updateRequired()) return;
    if (engine.activeCalls.isNotEmpty || !retry.mayTry) return;
    tryNow();
  });
  ref.onDispose(asked.cancel);
  if (isIphone) ref.listen(callerIdsProvider, (_, _) => tellLines());
  if (retired()) {
    unawaited(retire());
  } else {
    apply(ref.read(authProvider), ref.read(accessTokenProvider));
  }
});

/// A 4xx of the platform's own that says no to this phone's credentials. "Not so
/// fast" (408, 425, 429) is none, nor is anything else on the way.
bool _isPlatformsNo(DioException e) {
  final status = e.response?.statusCode ?? 0;
  return status >= 400 &&
      status < 500 &&
      !const {408, 425, 429}.contains(status) &&
      isPlatformError(e.response?.data);
}

/// The push token (VpPushTokens: FCM, or PushKit on iPhone) with the real
/// engine; none with the fake.
final pushTokensProvider = Provider<VpPushTokens?>((ref) {
  final engine = ref.watch(callEngineProvider);
  if (engine is! VpLinphoneEngine) return null;
  // A lab session registers without push.
  if (ref.watch(dialOnlyProvider) != null) return null;
  final p = VpPushTokens(engine: engine);
  ref.onDispose(p.dispose);
  return p;
});

/// Screen requests from the incoming-call notification and full-screen
/// intent (WS3 3.2): show AppIncoming, or the call answered from the
/// notification. Nothing with the fake engine.
abstract interface class EngineUi {
  Stream<VpUiRequest> get requests;

  /// The request a cold start came with, once.
  Future<VpUiRequest?> take();
}

class _LinphoneUi implements EngineUi {
  const _LinphoneUi(this.engine);
  final VpLinphoneEngine engine;

  @override
  Stream<VpUiRequest> get requests => engine.uiRequests;

  @override
  Future<VpUiRequest?> take() async {
    try {
      return await engine.takeUiRequest();
    } catch (_) {
      return null;
    }
  }
}

class _NoUi implements EngineUi {
  const _NoUi();

  @override
  Stream<VpUiRequest> get requests => const Stream.empty();

  @override
  Future<VpUiRequest?> take() async => null;
}

final engineUiProvider = Provider<EngineUi>((ref) {
  final engine = ref.watch(callEngineProvider);
  return engine is VpLinphoneEngine ? _LinphoneUi(engine) : const _NoUi();
});

/// Set once the microphone has been asked for at sign-in (FU43); signing out
/// clears it with the other stored settings.
const micAskedAtSignInKey = 'vp.micAskedAtSignIn';
