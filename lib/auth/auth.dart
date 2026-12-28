import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../calls/call_actions.dart' show callBookProvider;
import '../calls/directory.dart';
import '../calls/me_state.dart' show callerIdsProvider, myStatusProvider;
import '../diagnostics/refusal_diagnostic.dart' show refusalDiagnosticsProvider;
import '../diagnostics/scrubber.dart';
import '../engine/engine_provider.dart'
    show
        appResumesProvider,
        callEngineProvider,
        callInTheWayProvider,
        inBackgroundProvider;
import '../engine/full_screen_access.dart' show fullScreenPromptProvider;
import '../engine/kept_account.dart' show keptSipAccountProvider;
import '../engine/kept_use.dart';
import '../engine/sign_out_order.dart';
import '../features/me/me_data.dart' show dndUntilProvider;
import '../features/messages/messages_data.dart';
import '../features/recents/greetings.dart'
    show deleteLeftoverGreetings, greetingCutProvider;
import '../features/recents/media_player.dart' show mediaOwnerProvider;
import '../features/recents/recents_data.dart'
    show
        openVoicemailProvider,
        pickedRecentProvider,
        recentsFilterProvider,
        voicemailBoxProvider;
import '../net/api.dart';
import '../net/api_log.dart';
import '../platform/device_keys.dart';
import '../screens/contacts/colleague_detail.dart'
    show
        pickedColleagueProvider,
        pickedPhoneContactProvider,
        pickedTeamMemberProvider;
import '../screens/contacts/contacts_screen.dart'
    show contactsListPlacesProvider, contactsOpenTeamsProvider;
import '../screens/keypad/keypad_matches.dart' show pickedMatchProvider;
import '../screens/keypad/keypad_screen.dart' show dialledProvider;
import '../shell/shell_status.dart';
import '../theme/theme_preference.dart';
import 'account_cache.dart';
import 'app_lock.dart';
import 'first_run.dart';
import 'local_wipe.dart';
import 'pending_sign_out.dart';
import 'session_store.dart';
import 'version.dart';

/// Where sign-in stands. The router follows it.
sealed class AuthState {
  const AuthState();
}

/// Reading the stored session at start.
///
/// [unreadable]: the phone's storage has failed several times with the app in
/// front, so the start screen offers to try again. Still starting, not
/// signed out: nobody knows yet whether there is a session, and one there is
/// must go on taking calls.
final class AuthStarting extends AuthState {
  const AuthStarting({this.unreadable = false});
  final bool unreadable;
}

/// No session. [notice] is shown on AppSignIn (for example a link opened on
/// a phone that didn't ask for it, or a device signed out remotely).
final class NotSignedIn extends AuthState {
  const NotSignedIn({this.notice});
  final String? notice;
}

final class SignedIn extends AuthState {
  const SignedIn(this.deviceId);
  final String deviceId;
}

/// The platform signed this phone out (refresh answered `device_revoked`,
/// perhaps after a `signed_out` push): AppSignedOut. Everything local is
/// already cleared; [info] says who, when and whom to ask.
final class SignedOutRemotely extends AuthState {
  const SignedOutRemotely(this.info);
  final SignedOut info;
}

/// 403 `licence_basic` at sign-in or refresh: AppBasic.
final class LicenceRefused extends AuthState {
  const LicenceRefused(this.refusal);
  final LicenceRefusal refusal;
}

/// An email sign-in in progress. The request secret lives here, in memory
/// only: it is never stored, logged or sent anywhere but the API (APP1).
@immutable
class PendingSignIn {
  const PendingSignIn({
    required this.email,
    required this.requestId,
    required this.secret,
    required this.resendAt,
    required this.expiresAt,
  });
  final String email;
  final String requestId;
  final String secret;
  final DateTime resendAt;
  final DateTime expiresAt;

  @override
  String toString() => 'PendingSignIn($requestId)';
}

/// A sign-in step failed; [message] is what the screen shows.
class SignInFailure implements Exception {
  const SignInFailure(this.message, {this.code});
  final String message;
  final String? code;

  static const offline =
      "Can't reach VoicePlatform. Check your connection and try again.";

  /// The session ended without a revocation (`refresh_invalid`, or it is gone
  /// from the phone): AppSignIn's note, blaming no one.
  static const signInAgain = 'Please sign in again.';

  /// [signInAgain], plus the API's own message when it says more than "Sign
  /// in again" (today: "Check this phone's date and time").
  static String signInAgainNotice(SignedOut? info) {
    var m = info?.message.trim() ?? '';
    if (m.endsWith('.')) m = m.substring(0, m.length - 1);
    if (m.isEmpty || m.toLowerCase() == 'sign in again') return signInAgain;
    return '$signInAgain $m.';
  }

  /// An answer the app can't read, or a phone that can't keep the session. A
  /// code may be used up by now, so "try again" would be no help.
  static const unexpected = 'Something went wrong. Start again.';

  /// Spec 22, Sign-in item 3: a link for a request this app doesn't hold. Most
  /// often the phone is the right one and the app was ended meanwhile, as iOS
  /// does while the email is read; the secret goes with it.
  static const notThisPhone =
      'This sign-in link has expired or was opened after the app closed. Ask '
      'for a new one.';

  @override
  String toString() => 'SignInFailure($code)';
}

/// The settings have gone from the phone: from memory too.
void _settingsCleared(Ref ref) {
  ref.invalidate(themePreferenceProvider);
  ref.invalidate(lastKnownShellProvider);
  ref.invalidate(biometricUnlockProvider);
  ref.invalidate(fullScreenPromptProvider);
}

/// Everything else kept on the phone that must go at sign-out.
final localDataWipersProvider = Provider<List<Future<void> Function()>>(
  (ref) => [
    // Settings and remembered choices (theme, biometric unlock, contacts
    // asked, update banner, full-screen sheet, the last known tab set): back
    // to a new install.
    () async {
      await ref.read(sharedPreferencesProvider).clear();
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        await ref.read(sharedPreferencesProvider).setBool(installedKey, true);
      }
      _settingsCleared(ref);
    },
    // The address-book values held for the scrubber, and the contacts read:
    // signed in again, they are read and registered afresh.
    () async {
      DiagnosticsScrubber.instance.forgetAddressBookValues();
      ref.invalidate(phoneContactsProvider);
    },
    // Half-typed replies and the open conversation (memory only).
    () async {
      ref.invalidate(threadDraftProvider);
      ref.invalidate(pickedThreadProvider);
    },
    // The half-typed number and the match picked for it (memory only), so
    // the next account never sees the last one's caller.
    () async {
      ref.invalidate(dialledProvider);
      ref.invalidate(pickedMatchProvider);
    },
    // What was picked (a call; a colleague, team member, phone contact or
    // shared phonebook entry) and where the lists were, in Recents and
    // Contacts (memory only): the next account opens on its own lists.
    () async {
      ref.invalidate(pickedRecentProvider);
      ref.invalidate(pickedColleagueProvider);
      ref.invalidate(pickedTeamMemberProvider);
      ref.invalidate(pickedPhoneContactProvider);
      ref.invalidate(contactsListPlacesProvider);
      ref.invalidate(contactsOpenTeamsProvider);
    },
    // The SMS line, voicemail box and message picked and the Recents filter
    // (memory only): the next account starts on its own, never on the last
    // one's line (FU463). The lists themselves: AccountCache. The person's own
    // status, name and counts: AuthController, once signed out.
    () async {
      ref.invalidate(messagesLineProvider);
      ref.invalidate(voicemailBoxProvider);
      ref.invalidate(openVoicemailProvider);
      ref.invalidate(recentsFilterProvider);
    },
    // A voicemail or recording that a call has paused.
    () async {
      if (ref.read(mediaOwnerProvider.exists)) {
        await ref.read(mediaOwnerProvider.notifier).stop();
      }
    },
    // A greeting recorded and not saved: the person's voice.
    deleteLeftoverGreetings,
    () async => ref.invalidate(greetingCutProvider),
    // Crash-report scope and the on-disk outbox.
    clearDiagnosticsOnDevice,
  ],
);

/// How long a new sign-in waits for the platform to take an earlier sign-out.
const signOutHeadStart = Duration(seconds: 3);

/// How long one step of a sign-out may take before the next goes ahead.
const signOutStepLimit = Duration(seconds: 5);

/// How long one refresh waits for a device key that is said to be missing.
const keyComesBack = Duration(seconds: 2);

/// How long the key must be missing before the session ends for it: this long,
/// or until the app is started again ([keyMissingKey]).
const keyMissingFor = Duration(minutes: 1);

/// Among the settings: the device id whose key was missing at a refresh.
const keyMissingKey = 'vp.keyMissing';

/// How long a stored session that reads as empty gets to come back.
const sessionComesBack = Duration(seconds: 2);

/// How far the phone's clock may be from the platform's before a refused
/// refresh is put down to it. The platform refuses at two minutes, with the
/// code of a session that is over.
const clockTolerance = Duration(seconds: 90);

/// How often the app looks whether the clock was put right, while it is wrong.
const clockLook = Duration(seconds: 15);

/// The platform refuses this phone's clock: still signed in, but nothing can
/// be fetched until the clock is right. Said over the tabs.
final wrongClockProvider = NotifierProvider<WrongClockNotifier, bool>(
  WrongClockNotifier.new,
);

class WrongClockNotifier extends Notifier<bool> {
  @override
  bool build() => false;
  void set(bool wrong) => state = wrong;
}

/// Among the settings while a sign-out is clearing the phone: the device id
/// being signed out. The settings go after the session and take it with them,
/// so finding it at a start means the app ended in between.
const signingOutKey = 'vp.signingOut';

/// Moves on at every sign-out and sign-in, so that what was asked for under
/// one sign-in is never taken for the next one's.
class SignInCount {
  int value = 0;
}

final signInCountProvider = Provider<SignInCount>((ref) => SignInCount());

/// The app's clock; tests replace it.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The 32 random bytes of a request secret, base64url.
final requestSecretProvider = Provider<String Function()>(
  (ref) => () {
    final r = Random.secure();
    return base64Url
        .encode(List<int>.generate(32, (_) => r.nextInt(256)))
        .replaceAll('=', '');
  },
);

final pendingSignInProvider =
    NotifierProvider<PendingSignInNotifier, PendingSignIn?>(
      PendingSignInNotifier.new,
    );

class PendingSignInNotifier extends Notifier<PendingSignIn?> {
  @override
  PendingSignIn? build() => null;
  void set(PendingSignIn? p) => state = p;
}

final authProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

class AuthController extends Notifier<AuthState> {
  Completer<bool>? _refreshing;

  /// Moved on by every sign-out and sign-in: what a refresh sent before one
  /// brings back is about a session this phone no longer has.
  int get _epoch => ref.read(signInCountProvider).value;
  void _moveOn() {
    ref.read(signInCountProvider).value++;
    _clockRight();
    _forgetMissingKey();
  }

  /// The phone is being cleared: no refresh may start, or it would renew the
  /// session under the sign-out's hands.
  bool _leaving = false;
  bool get leaving => _leaving;

  Future<void>? _signingOut;

  /// A refreshed session on its way to the store.
  Future<void>? _writing;

  @override
  AuthState build() {
    scheduleMicrotask(_restore);
    return const AuthStarting();
  }

  SessionStore get _store => ref.read(sessionStoreProvider);
  PendingSignOuts get _signOuts => ref.read(pendingSignOutsProvider);
  DeviceKeys get _keys => ref.read(deviceKeysProvider);
  AppApi get _api => ref.read(appApiProvider);
  DateTime _now() => ref.read(clockProvider)();

  DeviceInfo get _device {
    final c = ref.read(apiConfigProvider);
    return DeviceInfo(
      platform: Platform.fromJson(c.platform),
      model: c.deviceModel,
      appVersion: c.appVersion,
    );
  }

  /// iPhone: the keychain is closed from a restart until the first unlock,
  /// and a call push can start the app in between. True once a read has failed
  /// with the app not in front, when that may be why.
  bool _restoreHeld = false;

  /// Reads that failed with the app in front are tried again after these
  /// waits: the phone is unlocked, so it is a hiccup.
  static const _keychainWaits = [
    Duration(milliseconds: 300),
    Duration(seconds: 1),
    Duration(seconds: 2),
  ];

  static bool get _inFront =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  StreamSubscription<void>? _resumes;
  Future<void>? _restoring;

  /// A link that is no use here, opened before the start had read who is signed
  /// in: said after it, if nobody is.
  String? _startNotice;

  /// The keychain has not been read yet; [_epoch] when that began.
  int? _unreadSince;

  Future<void> _restore() =>
      _restoring ??= _readSession().whenComplete(() => _restoring = null);

  /// The start screen's "Try again", and each return to the front, until the
  /// keychain has been read or someone has signed in.
  Future<void> restoreAgain() async {
    if (!ref.mounted || _unreadSince != _epoch) return;
    if (state is AuthStarting) state = const AuthStarting();
    await _restore();
  }

  /// The start screen's "Sign in again" (Android): a Keystore key can be gone
  /// for good, and then neither trying again nor a restart helps.
  Future<void> startOver() async {
    if (!ref.mounted || _unreadSince != _epoch) return;
    await signOutLocally(notice: SignInFailure.signInAgain);
  }

  /// What the keychain holds, or Android's Keystore; null when it can't be read
  /// for now.
  /// A failure is never taken for signed out.
  Future<({StoredSession? session})?> _readKeychain() async {
    final epoch = _unreadSince = _epoch;
    for (var i = 0; ; i++) {
      // Android's Keystore isn't closed before the first unlock.
      final inFront = defaultTargetPlatform != TargetPlatform.iOS || _inFront;
      try {
        final session = await _store.read();
        if (!ref.mounted || epoch != _epoch) return null;
        _unreadSince = null;
        return (session: session);
      } catch (_) {
        if (!inFront) _restoreHeld = true;
      }
      if (!ref.mounted || epoch != _epoch) return null;
      if (!_inFront) break;
      if (i == _keychainWaits.length) {
        if (state is AuthStarting) state = const AuthStarting(unreadable: true);
        break;
      }
      await Future<void>.delayed(_keychainWaits[i]);
      if (!ref.mounted || epoch != _epoch) return null;
    }
    if (_resumes == null) {
      final sub = _resumes = ref
          .read(appResumesProvider)
          .listen((_) => unawaited(restoreAgain()));
      ref.onDispose(sub.cancel);
    }
    return null;
  }

  Future<void> _readSession() async {
    final epoch = _epoch;
    StoredSession? stored;
    final bool unfinished;
    try {
      final read = await _readKeychain();
      if (read == null) return;
      stored = read.session;
      unfinished = await _signOutUnfinished(stored);
    } finally {
      // A sign-out made offline last time goes before anything else is asked,
      // never holding up start. Not before the look above: sent, it is gone.
      if (ref.mounted) unawaited(sendPendingSignOut());
    }
    if (!ref.mounted || epoch != _epoch) return;
    if (unfinished) {
      final s = state;
      return _leave(
        notice: s is NotSignedIn ? s.notice : _startNotice,
        deviceId: stored?.deviceId,
      );
    }
    // Not after a start before the first unlock: iOS may go on showing that run
    // no settings at all, and a phone in use would look like a new install.
    if (defaultTargetPlatform == TargetPlatform.iOS && !_restoreHeld) {
      try {
        final wiped = await wipeIfNewInstall(
          prefs: ref.read(sharedPreferencesProvider),
          store: _store,
          keys: _keys,
        );
        if (wiped) stored = null;
      } catch (_) {
        // Couldn't tell, or couldn't wipe: someone else's session is worse
        // than signing in again.
        stored = null;
      }
      if (stored == null) {
        try {
          final cleared = await clearRestoredSettings(
            prefs: ref.read(sharedPreferencesProvider),
            store: _store,
          );
          if (cleared && ref.mounted) _settingsCleared(ref);
        } catch (_) {
          // The keychain isn't open: the next start looks again.
        }
      }
      if (!ref.mounted || epoch != _epoch) return;
    }
    if (stored == null) {
      if (state is AuthStarting) state = NotSignedIn(notice: _startNotice);
      return;
    }
    // Signed in at once (offline still opens the app); the access token
    // follows from the refresh.
    state = SignedIn(stored.deviceId);
    unawaited(refresh());
  }

  /// The user signed out last time and the app ended before the phone was
  /// cleared. Can't tell means no: a phone in use must go on ringing.
  Future<bool> _signOutUnfinished(StoredSession? stored) async {
    try {
      final leaving = ref
          .read(sharedPreferencesProvider)
          .getString(signingOutKey);
      if (leaving != null && (stored == null || leaving == stored.deviceId)) {
        return true;
      }
      return stored != null &&
          // The same storage has just answered: a wait here is a fault, and
          // must not hold up a phone that a call is waking.
          await _signOuts.begunFor(stored).timeout(const Duration(seconds: 1));
    } catch (_) {
      return false;
    }
  }

  // --------------------------------------------------------------- email

  /// AppSignIn: "Email me a sign-in link".
  Future<void> requestEmail(String email) async {
    unawaited(sendPendingSignOut());
    final secret = ref.read(requestSecretProvider)();
    final accepted = await _call(
      () => _api.signin.postAuthEmailRequests(
        body: EmailRequestInput(
          email: email.trim(),
          requestSecret: secret,
          device: _device,
        ),
      ),
    );
    final now = _now();
    ref
        .read(pendingSignInProvider.notifier)
        .set(
          PendingSignIn(
            email: email.trim(),
            requestId: accepted.requestId,
            secret: secret,
            resendAt: now.add(Duration(seconds: accepted.resendAfterSeconds)),
            expiresAt: now.add(Duration(seconds: accepted.expiresInSeconds)),
          ),
        );
  }

  /// AppCode: "Send again" once the timer runs out.
  Future<void> resend() async {
    final p = _pending();
    final accepted = await _call(
      () => _api.signin.postAuthEmailRequestsRequestIdResend(
        requestId: p.requestId,
        body: AuthEmailRequestsRequestIdResendRequestBody(
          requestSecret: p.secret,
        ),
      ),
    );
    // Another address meanwhile, or signed in: this one is over.
    if (!identical(ref.read(pendingSignInProvider), p)) return;
    final now = _now();
    ref
        .read(pendingSignInProvider.notifier)
        .set(
          PendingSignIn(
            email: p.email,
            requestId: p.requestId,
            secret: p.secret,
            resendAt: now.add(Duration(seconds: accepted.resendAfterSeconds)),
            expiresAt: now.add(Duration(seconds: accepted.expiresInSeconds)),
          ),
        );
  }

  Future<void> completeWithCode(String code) => _complete(code: code);

  /// The App Link from the email. Completes only with this phone's secret.
  Future<void> completeWithLink(String requestId, String linkToken) async {
    final p = ref.read(pendingSignInProvider);
    if (p == null || p.requestId != requestId) {
      if (state is AuthStarting) {
        // Someone may well be signed in: the sign-in page would say otherwise.
        _startNotice = SignInFailure.notThisPhone;
      } else {
        // Not const: the same words again are said again.
        // ignore: prefer_const_constructors
        state = NotSignedIn(notice: SignInFailure.notThisPhone);
      }
      throw const SignInFailure(
        SignInFailure.notThisPhone,
        code: 'not_this_phone',
      );
    }
    await _complete(linkToken: linkToken);
  }

  Future<void> _complete({String? code, String? linkToken}) =>
      _explained(() => _completeEmail(code: code, linkToken: linkToken));

  Future<void> _completeEmail({String? code, String? linkToken}) async {
    final p = _pending();
    final under = _epoch;
    await _oldSignOutFirst();
    final key = await _keys.publicKey();
    final session = await _call(
      () => _api.signin.postAuthEmailRequestsRequestIdComplete(
        requestId: p.requestId,
        body: CompleteInput(
          requestSecret: p.secret,
          code: code,
          linkToken: linkToken,
          devicePublicKey: key,
          device: _device,
        ),
      ),
    );
    await _signedIn(session, under);
  }

  /// "Scan the QR code instead", or a `vpapp://signin/<token>` link.
  Future<void> completeWithQr(String qrToken) =>
      _explained(() => _completeQr(qrToken));

  Future<void> _completeQr(String qrToken) async {
    final under = _epoch;
    await _oldSignOutFirst();
    final key = await _keys.publicKey();
    final session = await _call(
      () => _api.signin.postAuthQrComplete(
        body: QrCompleteInput(
          qrToken: qrToken,
          devicePublicKey: key,
          device: _device,
        ),
      ),
    );
    await _signedIn(session, under);
  }

  /// [under] is the [_epoch] it was asked under. A slow answer can come after
  /// somebody has signed in another way (the code, then a QR code): whoever is in
  /// stays in, and the platform hears that this one isn't used.
  Future<void> _signedIn(Session s, int under) async {
    if (under != _epoch) {
      final now = state;
      // The platform may give a phone the same device id again: ending that one
      // would sign out whoever is in.
      if (now is! SignedIn || now.deviceId != s.deviceId) {
        unawaited(_signOuts.tell(s.accessToken, null));
      }
      throw _tooLate;
    }
    _moveOn();
    _refreshing = null;
    try {
      await _store.write(
        StoredSession(deviceId: s.deviceId, refreshToken: s.refreshToken),
      );
    } catch (_) {
      // No sign-in without it, and the platform must not count this phone.
      await _did(_store.clear);
      unawaited(_signOuts.tell(s.accessToken, null));
      rethrow;
    }
    if (_uncleared) {
      // Written over: the last sign-out is finished.
      _uncleared = false;
      await _did(
        () => ref.read(sharedPreferencesProvider).remove(signingOutKey),
      );
    }
    try {
      await _signOuts.forget(s.deviceId).timeout(signOutStepLimit);
    } catch (_) {
      // Storage unavailable: nothing could have been kept there either.
    }
    unawaited(ref.read(keptUseProvider).answered(s.deviceId, signedIn: true));
    // Anything still kept from before belongs to someone else (FU463).
    ref.read(accountCacheProvider).dropAll();
    ref.read(accessTokenProvider.notifier).set(s.accessToken);
    // The tab set from the session's own `me`, before `GET /me` answers
    // and before the router shows the shell: Messages already right, no tab
    // flashing in. After the token, as `record` needs a session.
    ref.read(lastKnownShellProvider.notifier).record(s.me);
    ref.read(pendingSignInProvider.notifier).set(null);
    state = SignedIn(s.deviceId);
  }

  PendingSignIn _pending() {
    final p = ref.read(pendingSignInProvider);
    if (p == null) {
      throw const SignInFailure(
        'This sign-in has expired. Start again.',
        code: 'no_request',
      );
    }
    return p;
  }

  // --------------------------------------------------------------- Basic

  /// AppBasic: "Ask my admin to upgrade". True when the request was sent.
  Future<void> askAdminToUpgrade() async {
    final s = state;
    final token = s is LicenceRefused ? s.refusal.refusalToken : null;
    if (token == null) {
      throw const SignInFailure('Start again to ask your admin.');
    }
    await _call(
      () => _api.signin.postAuthLicenceRequests(
        body: AuthLicenceRequestsRequestBody(refusalToken: token),
      ),
    );
  }

  /// A message for AppSignIn (a link that failed), when not signed in.
  void showNotice(String message) {
    if (state is SignedIn) return;
    state = NotSignedIn(notice: message);
  }

  /// AppBasic: "Use a different email". Clears the request.
  void useDifferentEmail() {
    ref.read(pendingSignInProvider.notifier).set(null);
    state = const NotSignedIn();
  }

  // ------------------------------------------------------------- refresh

  /// New access token with the device key's signature. Single flight.
  /// False when it could not refresh (offline, or signed out).
  /// iPhone: one asked for in the background waits for the front.
  Future<bool> refresh() => _renew();

  /// [away]: in the background too.
  Future<bool> _renew({bool away = false}) async {
    // A wrong clock gets the same answer until it is put right ([clockAgain]).
    if (_leaving || _clockWatch != null) return false;
    if (_refreshing != null) {
      if (away) _waiting?.call();
      return _refreshing!.future;
    }
    final done = _refreshing = Completer<bool>();
    final epoch = _epoch;
    try {
      if (defaultTargetPlatform == TargetPlatform.iOS && !away) {
        await _untilInFront();
      }
      // Signed out or in meanwhile: that session isn't this one's to renew.
      final over = !ref.mounted || epoch != _epoch || _leaving;
      done.complete(!over && await _refresh());
    } catch (_) {
      done.complete(false);
    } finally {
      if (identical(_refreshing, done)) _refreshing = null;
    }
    return done.future;
  }

  /// The last refresh got no answer from the platform ([gaveNoAnswer]).
  bool get platformSilent => _platformSilent;
  bool _platformSilent = false;

  /// How long the platform may take before the phone goes on without it.
  static const refreshIsSlow = Duration(seconds: 5);

  /// A refresh has been out for [refreshIsSlow], and still is.
  Stream<void> get slowRefreshes => _slow.stream;
  final _slow = StreamController<void>.broadcast();

  Future<T> _sayingSlow<T>(Future<T> request) {
    final timer = Timer(refreshIsSlow, () => _slow.add(null));
    ref.onDispose(timer.cancel);
    return request.whenComplete(timer.cancel);
  }

  /// Ends the wait of [_untilInFront], while there is one.
  void Function()? _waiting;

  /// How often iOS is asked again, should Flutter not tell of the front.
  static const _frontLook = Duration(seconds: 2);

  /// Until iOS has the app active; at once if it is. Inactive isn't enough: iOS can
  /// have it so for a moment in the background. An app that is opened, or comes out
  /// from under Face ID or Apple's call screen, goes on with Flutter's `resumed`, and
  /// else at the next look.
  ///
  /// iOS can start the app there for a push or its daily task, run Dart, and
  /// suspend it a second later. A refresh whose answer is lost has spent its
  /// token. For 24 hours the platform answers that one again, while its
  /// replacement hasn't been used. The app doesn't count on it: a platform
  /// without it takes the next refresh for a stolen session, and the phone is
  /// signed out and stops ringing. The new SIP password that follows an access
  /// token can be lost too, and has no such grace. The native side needs neither for a call.
  Future<void> _untilInFront() async {
    final front = Completer<void>();
    void go() {
      if (!front.isCompleted) front.complete();
    }

    _waiting = go;
    // Before iOS is asked, so that no return is missed in between.
    final resumes = ref.read(appResumesProvider).listen((_) => go());
    final background = ref.read(inBackgroundProvider);
    Future<void> look() async {
      if (!await background()) go();
    }

    final looks = Timer.periodic(_frontLook, (_) => look());
    ref.onDispose(looks.cancel);
    try {
      // Not waited for: a return to the front counts without iOS's answer.
      unawaited(look());
      await front.future;
    } finally {
      if (identical(_waiting, go)) _waiting = null;
      looks.cancel();
      unawaited(resumes.cancel());
    }
  }

  /// [lastTry]: one was already refused only for being held back on the phone.
  Future<bool> _refresh({bool lastTry = false}) async {
    final epoch = _epoch;
    _platformSilent = false;
    var stored = await _store.read();
    if (stored == null) {
      if (state is! SignedIn) return false;
      // Signed in, and nothing to refresh with. The storage may only have had
      // a hiccup, so it is read once more.
      await Future<void>.delayed(sessionComesBack);
      bool over() => !ref.mounted || epoch != _epoch || _leaving;
      if (over()) return false;
      stored = await _store.read();
      if (over()) return false;
      if (stored == null) {
        // Gone for good: without this the app would look signed in, with no
        // way to an access token, until it is started again.
        if (_waitForCall()) return false;
        await signOutLocally(notice: SignInFailure.signInAgain);
        return false;
      }
    }
    final ts = _now().toUtc().toIso8601String();
    final String signature;
    try {
      signature = await _signRefresh(
        '${stored.deviceId}.${stored.refreshToken}.$ts',
      );
    } on PlatformException catch (e) {
      if (e.code != noDeviceKey ||
          !ref.mounted ||
          epoch != _epoch ||
          _leaving) {
        rethrow;
      }
      if (!_keyGone(stored.deviceId)) return false;
      // The session can never be refreshed again: without this the app would
      // stay signed in for good with no access token.
      if (_waitForCall()) return false;
      await signOutLocally(notice: SignInFailure.signInAgain);
      return false;
    }
    _keyThere();
    try {
      final t = await _sayingSlow(
        _api.signin.postAuthRefresh(
          body: RefreshInput(
            deviceId: stored.deviceId,
            refreshToken: stored.refreshToken,
            timestamp: DateTime.parse(ts),
            signature: signature,
          ),
        ),
      );
      if (epoch != _epoch || _leaving) {
        // Signed out meanwhile. The kept sign-out holds the token this one
        // replaced, so the session is ended with what just came.
        unawaited(_signOuts.tell(t.accessToken, null));
        return false;
      }
      _clockRight();
      final writing = _writing = _store.write(
        StoredSession(deviceId: stored.deviceId, refreshToken: t.refreshToken),
      );
      try {
        await writing;
      } finally {
        if (identical(_writing, writing)) _writing = null;
      }
      if (epoch != _epoch || _leaving) {
        // The write may have landed after the clear.
        if (state is! SignedIn) await _did(_store.clear);
        unawaited(_signOuts.tell(t.accessToken, null));
        return false;
      }
      unawaited(ref.read(keptUseProvider).answered(stored.deviceId));
      ref.read(accessTokenProvider.notifier).set(t.accessToken);
      return true;
    } on DioException catch (e) {
      if (epoch != _epoch || _leaving) return false;
      _platformSilent = gaveNoAnswer(e);
      final status = e.response?.statusCode;
      final data = e.response?.data;
      if (_refusedForClock(e.response, DateTime.parse(ts))) {
        if (_refusedForClock(e.response, _now())) {
          _clockWrong();
          return false;
        }
        // The clock is right, but the time signed was old when it got there:
        // Android froze the app in between. Signed again with the time of now.
        return lastTry ? false : _refresh(lastTry: true);
      }
      _clockRight();
      if (status == 401) {
        // As for a 403 below: only the platform's own answer ends the session.
        if (!isPlatformError(data)) return false;
        // Everything local is cleared either way. Only `device_revoked` is a
        // real revocation: AppSignedOut, saying who and when as far as the
        // body says. `refresh_invalid` (a session the server doesn't know,
        // reused or expired) or any other code blames no one: AppSignIn with a
        // neutral note.
        SignedOut? info;
        if (data is Map<String, Object?>) {
          try {
            info = SignedOut.fromJson(data);
          } catch (_) {}
        }
        if (info != null && info.error == SignedOutError.deviceRevoked) {
          await signOutLocally();
          state = SignedOutRemotely(info);
        } else {
          await signOutLocally(notice: SignInFailure.signInAgainNotice(info));
        }
      } else if (status == 403) {
        // Only the platform's own refusal ends the session. A 403 from
        // anything on the way (a firewall, a proxy) is no answer.
        final refusal = _refusal(data);
        if (refusal == null) return false;
        // Nothing to do with the licence: AppBasic would tell somebody whose
        // account is closed that their desk phone keeps working.
        if (refusal.error == LicenceRefusalError.accountDisabled) {
          await signOutLocally(notice: refusal.message);
          return false;
        }
        await signOutLocally();
        // After the wipe, so it outlives this sign-out (Q364-1).
        await _keepRefusalDiagnostic(refusal);
        state = LicenceRefused(refusal);
      }
      return false;
    }
  }

  /// Whether a refresh was refused with `refresh_invalid` while the answer's
  /// own `Date` says that [time], by this phone's clock, is out. With no `Date`
  /// to go by, it is a session that is over.
  bool _refusedForClock(Response<Object?>? r, DateTime time) {
    final data = r?.data;
    final date = r?.headers.value('date');
    if (r?.statusCode != 401 ||
        data is! Map ||
        data['error'] != SignedOutError.refreshInvalid.json ||
        date == null) {
      return false;
    }
    try {
      return HttpDate.parse(date).difference(time).abs() > clockTolerance;
    } catch (_) {
      return false;
    }
  }

  /// Runs while the platform refuses this phone's clock.
  Timer? _clockWatch;
  StreamSubscription<void>? _clockResumes;

  /// The session stays. Asked again when the app next opens (perhaps from the
  /// phone's settings), and when the clock moves other than by time passing.
  void _clockWrong() {
    ref.read(wrongClockProvider.notifier).set(true);
    _clockWatch?.cancel();
    var last = _now();
    final watch = _clockWatch = Timer.periodic(clockLook, (_) {
      final now = _now();
      final moved = (now.difference(last) - clockLook).abs();
      last = now;
      if (moved > const Duration(seconds: 30)) unawaited(clockAgain());
    });
    ref.onDispose(watch.cancel);
    if (_clockResumes == null) {
      final sub = _clockResumes = ref.read(appResumesProvider).listen((_) {
        if (_clockWatch != null) unawaited(clockAgain());
      });
      ref.onDispose(sub.cancel);
    }
  }

  void _clockRight() {
    _clockWatch?.cancel();
    _clockWatch = null;
    ref.read(wrongClockProvider.notifier).set(false);
  }

  /// Asks again although the clock was wrong. What the tabs say stays until
  /// there is another answer.
  Future<bool> clockAgain() {
    _clockWatch?.cancel();
    _clockWatch = null;
    return refresh();
  }

  /// The platform's licence refusal, or null for any other body.
  static LicenceRefusal? _refusal(Object? data) {
    if (data is! Map<String, Object?>) return null;
    try {
      final r = LicenceRefusal.fromJson(data);
      return r.error == LicenceRefusalError.$unknown ? null : r;
    } catch (_) {
      return null;
    }
  }

  /// A `signed_out` push. It carries nothing (APP5), so ask the server: the
  /// refresh answers `device_revoked` with who and when, and a stale push
  /// changes nothing. Asked with a wrong clock too: the engine has already
  /// forgotten its account.
  Future<void> onSignedOutPush() async {
    if (state is! SignedIn) return;
    // In the background too: the phone doesn't ring until this is settled.
    _clockWatch?.cancel();
    _clockWatch = null;
    await _renew(away: true);
  }

  /// The key was missing at a refresh in this run of the app.
  bool _keyMissed = false;

  /// [keyMissingFor] has passed since, with no signature in between.
  bool _keyWaited = false;
  Timer? _keyLook;

  /// Whether a key that is missing now is gone for good. Never at the first
  /// refresh that misses it: signing out deletes the key, and a Keystore that
  /// is out for longer than a hiccup would cost the user a good one. The first
  /// is written down, and asked again when the time is up.
  bool _keyGone(String deviceId) {
    final prefs = ref.read(sharedPreferencesProvider);
    if (_keyWaited) return true;
    if (_keyMissed) return false;
    // Missing the last time the app ran, and still.
    if (prefs.getString(keyMissingKey) == deviceId) return true;
    _keyMissed = true;
    unawaited(_did(() => prefs.setString(keyMissingKey, deviceId)));
    final look = _keyLook = Timer(keyMissingFor, () {
      _keyWaited = true;
      unawaited(refresh());
    });
    ref.onDispose(look.cancel);
    return false;
  }

  /// Signing out stops the engine, which ends every call. What this phone has
  /// lost by itself is no reason to cut one: asked again until it is over.
  bool _waitForCall() {
    if (ref.read(callEngineProvider).activeCalls.isEmpty) return false;
    _keyLook?.cancel();
    final look = _keyLook = Timer(_afterCall, () => unawaited(refresh()));
    ref.onDispose(look.cancel);
    return true;
  }

  static const _afterCall = Duration(seconds: 30);

  /// The key has signed: what was noted about it is over.
  void _keyThere() {
    _forgetMissingKey();
    unawaited(
      _did(() async {
        final prefs = ref.read(sharedPreferencesProvider);
        if (prefs.containsKey(keyMissingKey)) await prefs.remove(keyMissingKey);
      }),
    );
  }

  void _forgetMissingKey() {
    _keyLook?.cancel();
    _keyLook = null;
    _keyMissed = false;
    _keyWaited = false;
  }

  /// The refresh's signature. A key said to be missing is asked for again at
  /// once and after [keyComesBack]: Android's Keystore also says so when its
  /// service has a hiccup. Only the refresh waits: the app is already open,
  /// and the engine rings without it.
  Future<String> _signRefresh(String message) async {
    final epoch = _epoch;
    for (final wait in const [Duration.zero, keyComesBack]) {
      try {
        return await _keys.sign(message);
      } on PlatformException catch (e) {
        if (e.code != noDeviceKey) rethrow;
        if (wait > Duration.zero) await Future<void>.delayed(wait);
        if (!ref.mounted || epoch != _epoch || _leaving) rethrow;
      }
    }
    return _keys.sign(message);
  }

  /// Me, Sign out: clears the phone at once, then tells the platform. A
  /// signed record is kept first, so a phone with no network (or an app
  /// closed too soon) tells it on the next connection (spec 22, "Sign out
  /// with no network").
  Future<void> signOut() {
    final order = ref.read(signOutOrderProvider);
    return _signingOut ??= order.clearing = _signOut().whenComplete(
      () => _signingOut = order.clearing = null,
    );
  }

  Future<void> _signOut() async {
    // Before the record is signed: a refresh from here on would replace the
    // token it holds.
    _leaving = true;
    try {
      final signOuts = _signOuts;
      final accessToken = ref.read(accessTokenProvider);
      // A refresh that is just storing its token first: the record must hold
      // the one the phone has.
      final writing = _writing;
      if (writing != null) await _did(() => writing);
      PendingSignOut? kept;
      try {
        final stored = await _store.read().timeout(signOutStepLimit);
        if (stored != null) {
          kept = await signOuts.keep(stored).timeout(signOutStepLimit);
        }
      } catch (_) {
        // Unreadable, or no answer: the phone is cleared all the same.
      }
      try {
        await signOutLocally();
      } finally {
        unawaited(signOuts.tell(accessToken, kept));
      }
    } finally {
      _leaving = false;
    }
  }

  /// Sends a sign-out kept from an earlier Sign out, if there is one. On every
  /// start and return to the front, and before a sign-in.
  Future<void> sendPendingSignOut() => _signOuts.send();

  /// The platform hears of the old sign-out before the new sign-in, so the old
  /// device doesn't count towards the 5. Never for long: the record is kept,
  /// and names only the old session. What that sign-out couldn't clear is
  /// tried once more, and then not again: the store and the key are the new
  /// sign-in's from here on.
  Future<void> _oldSignOutFirst() async {
    _clearTimer?.cancel();
    _clearTimer = null;
    if (_uncleared) await _clearAgain();
    try {
      await sendPendingSignOut().timeout(signOutHeadStart);
    } catch (_) {}
  }

  /// Q364-1: a licence refusal keeps one diagnostic for support, with the
  /// time, the refusal code and the app version only, for 7 days.
  Future<void> _keepRefusalDiagnostic(LicenceRefusal r) async {
    try {
      await ref
          .read(refusalDiagnosticsProvider)
          .record(r.error.json ?? 'unknown');
    } catch (_) {
      // Storage unavailable: the refusal itself still shows.
    }
  }

  /// AppSignedOut: Sign in again.
  void acknowledgeSignedOut() {
    if (state is SignedOutRemotely) state = const NotSignedIn();
  }

  /// Clears every local store: the SIP account the engine keeps, the session,
  /// the access token, the device key, and each store in
  /// [localDataWipersProvider] (settings, the address-book values held for the
  /// scrubber, playback). Always ends signed out: a store that fails is tried
  /// again afterwards.
  Future<void> signOutLocally({String? notice}) {
    final s = state;
    return _leave(notice: notice, deviceId: s is SignedIn ? s.deviceId : null);
  }

  /// One at a time: a second sign-out on top of it (the user's, as the platform
  /// signs the phone out) is over with the first. By itself it could end later,
  /// and throw out whoever has signed in since.
  Future<void>? _left;
  Future<void> _leave({String? notice, String? deviceId}) =>
      _left ??= _leaveOnce(
        notice: notice,
        deviceId: deviceId,
      ).whenComplete(() => _left = null);

  Future<void> _leaveOnce({String? notice, String? deviceId}) async {
    _moveOn();
    _leaving = true;
    try {
      await _clearPhone(deviceId);
      if (!ref.mounted) return;
      state = NotSignedIn(notice: notice);
      _forgetPerson();
    } finally {
      _leaving = false;
      _refreshing = null;
    }
  }

  /// Whether [step] got through. A store that fails, or doesn't answer, never
  /// stops a sign-out.
  Future<bool> _did(Future<void> Function() step) async {
    try {
      await step().timeout(signOutStepLimit);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The session goes first and the settings after it: ended in between, the
  /// app must not open signed in with the unlock switch back to off.
  Future<void> _clearPhone(String? deviceId) async {
    // Read before anything is waited for: [ref] may be gone afterwards.
    final prefs = ref.read(sharedPreferencesProvider);
    final wipers = ref.read(localDataWipersProvider);
    Future<void> mark() async {
      if (deviceId != null) {
        await _did(() => prefs.setString(signingOutKey, deviceId));
      }
    }

    await mark();
    final cleared = await _clearCredentials();
    for (final wipe in wipers) {
      await _did(wipe);
    }
    if (!ref.mounted) return;
    ref.read(accessTokenProvider.notifier).set(null);
    // The lists kept for this account go: none is shown to the next one
    // (FU463, AccountCache).
    ref.read(accountCacheProvider).dropAll();
    ref.read(pendingSignInProvider.notifier).set(null);
    // Again, now the token has gone: a `GET /me` answer that landed while
    // the wipers above were awaiting (token still held) may have written
    // the tab set back. From here `record` is a no-op.
    await _did(() => prefs.remove(LastKnownShellNotifier.storageKey));
    ref.invalidate(lastKnownShellProvider);
    _uncleared = !cleared;
    if (cleared) {
      await _did(() => prefs.remove(signingOutKey));
    } else {
      // The settings took the mark with them: the next start needs it.
      await mark();
      _clearLater(0);
    }
  }

  /// What the app still holds about the person who left (FU463). Only once the
  /// state has changed: until then the event stream can bring a badge count
  /// back, and `GET /me` doesn't answer with nothing.
  void _forgetPerson() {
    // Not `ref`: some of these follow the sign-in, and Riverpod would call that
    // a circle.
    final app = ref.container;
    app.invalidate(liveBadgesProvider);
    app.invalidate(voicemailPendingProvider);
    // The caller ID each call used, by call.
    app.invalidate(callBookProvider);
    // These two outlive a sign-out, as the shell and the keypad's picked caller
    // ID hold them, and keep their last answer while the next one loads. Asked
    // now, they answer with nothing, and that takes its place.
    app.read(meProvider);
    app.read(callerIdsProvider);
    app.invalidate(myStatusProvider);
    app.invalidate(dndUntilProvider);
  }

  /// The SIP account the engine keeps (Q356-1), the stored session and the
  /// device key, whichever of them fails. (Deleting one that isn't there is no
  /// failure.) The account goes first: with it a push makes the phone ring,
  /// also if the app ends right here.
  Future<bool> _clearCredentials() async {
    final kept = ref.read(keptSipAccountProvider);
    final store = _store;
    final keys = _keys;
    final account = kept == null || await _did(kept.wipe);
    final session = await _did(store.clear);
    final key = await _did(keys.delete);
    return account && session && key;
  }

  /// The last sign-out left one of the three on the phone. Nothing uses
  /// them: the app is signed out, and the next start clears them before it
  /// opens.
  bool _uncleared = false;
  Timer? _clearTimer;
  Future<void>? _clearingAgain;

  static const _clearWaits = [
    Duration(seconds: 1),
    Duration(seconds: 10),
    Duration(minutes: 1),
  ];

  void _clearLater(int tried) {
    _clearTimer?.cancel();
    if (tried == _clearWaits.length) return;
    late final Timer timer;
    timer = _clearTimer = Timer(_clearWaits[tried], () async {
      await _clearAgain();
      // Another one means a new sign-in has begun, or a new sign-out.
      if (ref.mounted && _uncleared && identical(_clearTimer, timer)) {
        _clearLater(tried + 1);
      }
    });
    ref.onDispose(timer.cancel);
  }

  Future<void> _clearAgain() => _clearingAgain ??= () async {
    if (await _clearCredentials()) {
      _uncleared = false;
      await _did(
        () => ref.read(sharedPreferencesProvider).remove(signingOutKey),
      );
    }
  }().whenComplete(() => _clearingAgain = null);

  // -------------------------------------------------------------- errors

  /// The screens show [SignInFailure] and nothing else: any other error
  /// becomes one, or the screen would say nothing at all.
  Future<T> _explained<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on SignInFailure {
      rethrow;
    } catch (_) {
      throw const SignInFailure(SignInFailure.unexpected, code: 'unexpected');
    }
  }

  /// Runs an API call and turns failures into [SignInFailure] (or AppBasic).
  Future<T> _call<T>(Future<T> Function() f) => _explained(() => _ask(f));

  /// Nothing to say: somebody has signed in since.
  static const _tooLate = SignInFailure('', code: 'too_late');

  Future<T> _ask<T>(Future<T> Function() f) async {
    final under = _epoch;
    try {
      return await f();
    } on DioException catch (e) {
      final res = e.response;
      final data = res?.data;
      if (res == null) {
        throw const SignInFailure(SignInFailure.offline, code: 'offline');
      }
      if (res.statusCode == 426) {
        // The version gate has already switched to AppUpdate.
        throw const SignInFailure('', code: 'update_required');
      }
      if (res.statusCode == 403 &&
          data is Map<String, Object?> &&
          data['error'] == 'licence_basic') {
        final refusal = LicenceRefusal.fromJson(data);
        await _keepRefusalDiagnostic(refusal);
        if (under != _epoch) throw _tooLate;
        state = LicenceRefused(refusal);
        throw const SignInFailure('', code: 'licence_basic');
      }
      if (data is Map<String, Object?> && data['message'] is String) {
        throw SignInFailure(
          data['message']! as String,
          code: data['error'] as String?,
        );
      }
      throw const SignInFailure(SignInFailure.offline, code: 'unexpected');
    }
  }
}

/// Wires the session into every API request: on a 401 from an authenticated
/// route, refresh once and retry; on 426, switch to AppUpdate. A request
/// belongs to the sign-in it was made under and is never sent again under
/// another: it may carry the last person's words.
class SessionInterceptor extends Interceptor {
  SessionInterceptor(
    this._dio,
    this._signIn,
    this._refresh,
    this._updateRequired,
    this._callInTheWay,
  );

  final Dio _dio;

  /// The sign-in of the moment ([SignInCount]).
  final int Function() _signIn;
  final Future<bool> Function() _refresh;
  final void Function(Map<String, Object?> config) _updateRequired;

  /// For a new SIP password: the refresh may have waited, and a call come.
  final Future<bool> Function() _callInTheWay;

  static const _retried = 'vp.retried';

  /// Whether [e] is a 401 to a token that had just been refreshed.
  static bool wasRefreshed(DioException e) =>
      e.requestOptions.extra[_retried] == true;
  static const _madeUnder = 'vp.signIn';

  bool _unchanged(RequestOptions o) => o.extra[_madeUnder] == _signIn();

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra.putIfAbsent(_madeUnder, _signIn);
    handler.next(options);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final res = err.response;
    final path = err.requestOptions.path;
    // `GET /config` is the one that decides, so nothing it answers can ask for
    // it again.
    if (res?.statusCode == 426 && path != '/config') {
      final data = res!.data;
      _updateRequired(data is Map<String, Object?> ? data : const {});
      return handler.next(err);
    }
    if (res?.statusCode == 401 &&
        !path.startsWith('/auth/') &&
        err.requestOptions.extra[_retried] != true &&
        _unchanged(err.requestOptions) &&
        await _refresh() &&
        _unchanged(err.requestOptions)) {
      if (path == '/devices/me/sip-credentials' && await _callInTheWay()) {
        return handler.next(err.copyWith(error: const CallInTheWay()));
      }
      final o = err.requestOptions..extra[_retried] = true;
      o.headers.remove('Authorization');
      try {
        return handler.resolve(await _dio.fetch<Object?>(o));
      } on DioException catch (e) {
        return handler.next(e);
      }
    }
    handler.next(err);
  }
}

/// Builds the app's Dio with the session hooks.
Dio buildSessionDio(Ref ref) {
  final config = ref.watch(apiConfigProvider);
  final dio = buildDio(
    config,
    accessToken: () => ref.read(accessTokenProvider),
  );
  // Before the bearer goes on, so a request can't be counted under a later
  // sign-in than its token's.
  dio.interceptors.insert(
    0,
    SessionInterceptor(
      dio,
      () => ref.read(signInCountProvider).value,
      () => ref.read(authProvider.notifier).refresh(),
      (json) {
        final AppConfig config;
        try {
          config = AppConfig.fromJson(json);
        } catch (_) {
          // A 426 that isn't the platform's (some proxies send one): it can't
          // lock the app. `GET /config` says whether to update.
          unawaited(ref.read(appConfigProvider.notifier).check());
          return;
        }
        ref.read(updateRequiredProvider.notifier).set(config);
      },
      () => ref.read(callInTheWayProvider)(),
    ),
  );
  final log = ref.watch(apiLogProvider);
  if (log != null) dio.interceptors.insert(0, log.interceptor);
  return dio;
}
