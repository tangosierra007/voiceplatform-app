import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../auth/auth.dart';
import '../auth/version.dart';
import '../calls/call_actions.dart';
import '../net/api.dart';
import '../theme/theme_preference.dart';
import 'fake_call_engine.dart';
import 'full_screen_access.dart';
import 'kept_account.dart';
import 'sign_out_order.dart';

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

/// A registration the edge refused for its credentials: 401 or 407 (bad
/// credentials) or 403 on REGISTER. The native side then stops sending that
/// password (task 3445): the edge bans an address after 5 failures in 10
/// minutes, and an office's phones share one.
bool isRegistrationRefusal(RegistrationEvent e) =>
    e.state == RegistrationState.failed &&
    (e.failure == RegistrationFailure.badCredentials ||
        e.failure == RegistrationFailure.forbidden);

/// After a refusal only new credentials register again: a `POST
/// /devices/me/sip-credentials`, through [engineSessionProvider]'s `up()`.
/// A sign-in always gets one. A return to the foreground or the status
/// chip's retry gets one only while fewer than [limit] refusals fall in the
/// last [window] (iOS's rule: 2 failed sign-ins in 10 minutes), so retries
/// can't reach the edge's 5.
class RegistrationRetries {
  RegistrationRetries(this._now);
  final DateTime Function() _now;

  static const limit = 2;
  static const window = Duration(minutes: 10);

  final _refusals = <DateTime>[];
  final _requests = StreamController<void>.broadcast();

  /// The status chip's retries that [request] let through.
  Stream<void> get requests => _requests.stream;

  /// A register() of the app's was refused.
  void refused() => _refusals.add(_now());

  /// A new sign-in counts from nothing.
  void reset() => _refusals.clear();

  bool get mayRetry {
    final since = _now().subtract(window);
    _refusals.removeWhere((t) => !t.isAfter(since));
    return _refusals.length < limit;
  }

  /// The status chip's retry: false, and nothing asked, while it must wait.
  bool request() {
    if (!mayRetry) return false;
    _requests.add(null);
    return true;
  }

  void dispose() => _requests.close();
}

final registrationRetriesProvider = Provider<RegistrationRetries>((ref) {
  final r = RegistrationRetries(ref.watch(clockProvider));
  ref.onDispose(r.dispose);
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
/// the app comes to the foreground; until then only the copy the native side
/// keeps for push wakes registers.
///
/// Not re-run on a timer or on every resume: each POST rotates the password
/// and drops the binding. A resume asks for a new one only once the account
/// in use is 7 days old, with no call up.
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

  /// The edge refused the last registration's credentials
  /// ([isRegistrationRefusal]): until one goes through, a resume or the
  /// status chip registers again with new ones, within [RegistrationRetries].
  var refused = false;

  /// The refusal of the app's last register() is counted already (the
  /// native side reports it again, for one when the network comes back).
  var counted = true;

  final retries = ref.read(registrationRetriesProvider);

  /// The engine is registering with the kept account (not a fresh POST), and
  /// when its password was issued (either way), for the 7-day check.
  var onKept = false;
  DateTime? inUseIssuedAt;

  /// The kept account was refused: skip it until a POST has gone through.
  var forceFresh = false;

  /// The sign-in the kept account belongs to ([SignInCount]): at a start, the
  /// stored session's. After a new sign-in there is none until a POST has gone
  /// through, so an account that wouldn't be wiped never registers the last
  /// person's extension.
  var keptFor = 0;
  int signIn() => ref.read(signInCountProvider).value;

  /// A refusal no run has acted on yet (cleared when a run reaches the POST).
  var refusalPending = false;

  DateTime now() => ref.read(clockProvider)();

  /// Bumped by every sign-out ([down]): a run of [upOnce] from an earlier
  /// session stops at its next step and never registers.
  var session = 0;

  /// The [up] in progress and its session: a second request in the same
  /// session waits for it, never overlaps it; a new session starts its own.
  Future<void>? running;
  var runningSession = -1;
  var runningSignIn = -1;

  /// The [down] in progress: a new sign-in waits for its unregister.
  Future<void>? stopping;

  /// The running [up] is in a local step (the engine's start, or
  /// `register()`), which [down] waits for. In its network steps (the FCM
  /// token, the PUT, the POST) [down] doesn't wait: the run stops at its next
  /// check, so an offline sign-out isn't held up by an HTTP timeout.
  var inLocalStep = false;

  /// True when the API took it; the native "not yet sent" flag is cleared then.
  Future<bool> putPushToken(String token) async {
    try {
      await ref
          .read(appApiProvider)
          .device
          .putDevicesMePushToken(
            body: PushTokenInput(
              provider: PushTokenInputProvider.fcm,
              token: token,
            ),
          );
    } catch (_) {
      // Sent again with the next token or sign-in.
      return false;
    }
    await ref.read(pushTokensProvider)?.markTokenSent();
    return true;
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
    bool gone() => mine != session || under != signIn();
    registered = false;
    try {
      final wait = stopping;
      if (wait != null) await wait;
      if (gone()) return;
      var notifications = Future<void>.value();
      if (!started) {
        inLocalStep = true;
        try {
          await engine.start();
        } finally {
          inLocalStep = false;
        }
        started = true;
        if (gone()) return;
        if (!askedNotifications) {
          askedNotifications = true;
          // Incoming-call notifications need it on Android 13+ (WS3 3.2):
          // asked once signed in, when the app can start ringing.
          notifications = ref
              .read(micPermissionProvider)
              .requestNotifications();
        }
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
      final push = ref.read(pushTokensProvider);
      final token = await push?.start();
      if (gone()) return;
      // A token the background registration (after a restart or an update)
      // put in the SIP contact while the app wasn't running: the API sends
      // its pushes (signed_out, voicemail, message) to the old one until it
      // has this. Sent first, whether or not the registration below works.
      if (token != null && push != null && await push.tokenUnsent()) {
        await putPushToken(token);
      }
      final pushParams = token == null ? null : VpPushTokens.paramsFor(token);
      // Q356-1: the kept account while it is under 7 days old and not
      // refused; no POST, so no rotation and no dropped contacts.
      final kept = ref.read(keptSipAccountProvider);
      if (kept != null && !forceFresh && keptFor == under) {
        DateTime? issued;
        try {
          issued = await kept.issuedAt();
        } catch (_) {}
        if (gone()) return;
        if (!keptAccountTooOld(issued, now())) {
          var used = false;
          onKept = true;
          // Its refusal counts in [RegistrationRetries] like a fresh one's:
          // the edge counts both.
          counted = false;
          inLocalStep = true;
          try {
            used = await kept.register(push: pushParams);
          } catch (_) {
            // Unreadable or not registrable: ask the API below.
          } finally {
            inLocalStep = false;
          }
          if (used) {
            inUseIssuedAt = issued;
            registered = true;
            if (gone()) return;
            if (token != null) await putPushToken(token);
            // Refused while this run went on: a new password, now.
            if (!forceFresh || gone()) return;
          }
        }
      }
      onKept = false;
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
      counted = false;
      inLocalStep = true;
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
            push: pushParams,
          ),
        );
      } finally {
        inLocalStep = false;
      }
      registered = true;
      keptFor = under;
      forceFresh = false;
      inUseIssuedAt = now();
      if (gone()) return;
      if (token != null) await putPushToken(token);
    } catch (_) {
      // Offline or refused (Android may refuse the engine's service while
      // the phone is locked): the registration stream says so; retried on
      // the next resume, sign-in or token.
    }
  }

  Future<void> up() {
    final now = running;
    if (now != null && runningSession == session && runningSignIn == signIn()) {
      return now;
    }
    final mine = session;
    final run = upOnce(mine);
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

  // A refreshed token: VpPushTokens has already updated the engine's
  // contact; the API gets it too.
  final push = ref.read(pushTokensProvider);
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
    registered = false;
    refused = false;
    retries.reset();
    onKept = false;
    forceFresh = false;
    refusalPending = false;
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
      unawaited(up());
    } else if (s is! SignedIn && s is! AuthStarting) {
      unawaited(down());
    }
  }

  ref.listen<AuthState>(
    authProvider,
    (_, s) => apply(s, ref.read(accessTokenProvider)),
  );
  ref.listen<String?>(accessTokenProvider, (before, t) {
    if (before == null && t != null) apply(ref.read(authProvider), t);
  });
  // Registration cleared: an unregister, or the engine's service stopped
  // with an account (the native side reports `cleared` then). The next
  // resume starts the engine (a no-op when it runs) and registers again if
  // still signed in. Not on `none`: a new account reports it before it
  // registers.
  bool signedIn() =>
      ref.read(authProvider) is SignedIn &&
      !ref.read(authProvider.notifier).leaving &&
      ref.read(accessTokenProvider) != null;

  final cleared = engine.registration.listen((e) {
    // Q356-1: the kept password refused (401, 403): a new one from the API,
    // once. A run still going acts on it itself (it checks [forceFresh]
    // after its register); otherwise, or if it ended before it could, a new
    // run starts. A refused fresh password never loops: [onKept] is false.
    if (onKept && refusedCredentials(e)) {
      onKept = false;
      forceFresh = true;
      refusalPending = true;
      registered = false;
      final run = running;
      void again() {
        if (refusalPending && signedIn()) unawaited(up());
      }

      if (run == null) {
        again();
      } else {
        unawaited(run.whenComplete(again));
      }
      return;
    }
    if (e.state != RegistrationState.cleared) return;
    registered = false;
    started = false;
  });
  ref.onDispose(cleared.cancel);

  final refusals = engine.registration.listen((e) {
    if (isRegistrationRefusal(e)) {
      refused = true;
      // The kept account is the refused one either way (register() keeps a
      // fresh password before it registers): the next run asks the API.
      forceFresh = true;
      if (!counted) {
        counted = true;
        retries.refused();
      }
    } else if (e.state == RegistrationState.ok ||
        e.state == RegistrationState.cleared) {
      refused = false;
    }
  });
  ref.onDispose(refusals.cancel);

  // Back in the foreground after a start or registration that didn't go
  // through: try again. After a refusal, with new credentials and within
  // [RegistrationRetries]. Registered, a new password only once the one in use
  // is 7 days old, and never with a call up (the POST drops the binding).
  final resumes = ref.read(appResumesProvider).listen((_) {
    // Perhaps on a network again: an old sign-out goes first.
    unawaited(ref.read(authProvider.notifier).sendPendingSignOut());
    final updateRequired = ref.read(updateRequiredProvider) != null;
    if (updateRequired) {
      // The platform may have lowered the minimum since.
      unawaited(ref.read(appConfigProvider.notifier).check());
    }
    if (refused) {
      if (!retries.mayRetry) return;
      forceFresh = true;
      registered = false;
    } else if (registered) {
      // Below the minimum the phone keeps the registration it has: the
      // platform would refuse a request for a new password.
      if (updateRequired) return;
      final issued = inUseIssuedAt;
      if (issued == null || engine.activeCalls.isNotEmpty) return;
      if (!keptAccountTooOld(issued, now()) || !signedIn()) return;
      forceFresh = true;
      registered = false;
    }
    if (signedIn()) unawaited(up());
  });
  ref.onDispose(resumes.cancel);

  // The status chip's retry after a refusal ([RegistrationRetries.request]
  // has checked the count).
  final asked = retries.requests.listen((_) {
    if (!refused) return;
    final s = ref.read(authProvider);
    if (s is SignedIn && ref.read(accessTokenProvider) != null) unawaited(up());
  });
  ref.onDispose(asked.cancel);
  apply(ref.read(authProvider), ref.read(accessTokenProvider));
});

/// The FCM token (VpPushTokens) with the real engine; none with the fake.
final pushTokensProvider = Provider<VpPushTokens?>((ref) {
  final engine = ref.watch(callEngineProvider);
  if (engine is! VpLinphoneEngine) return null;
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
