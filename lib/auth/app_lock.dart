import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../engine/engine_provider.dart';
import '../nav/routes.dart';
import '../platform/app_task.dart';
import '../shell/phone_width.dart';
import '../theme/app_theme.dart';
import '../theme/theme_preference.dart';
import '../widgets/vp_controls.dart';
import 'auth.dart';

/// The device's biometric or screen-lock check; tests replace it.
abstract interface class Biometrics {
  Future<bool> isAvailable();
  Future<bool> authenticate(String reason);

  /// An iPhone with Touch ID rather than Face ID.
  Future<bool> isTouchId();
}

class LocalAuthBiometrics implements Biometrics {
  LocalAuthBiometrics([LocalAuthentication? auth])
    : _auth = auth ?? LocalAuthentication();
  final LocalAuthentication _auth;

  @override
  Future<bool> isAvailable() => _auth.isDeviceSupported();

  @override
  Future<bool> isTouchId() async {
    try {
      return (await _auth.getAvailableBiometrics()).contains(
        BiometricType.fingerprint,
      );
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> authenticate(String reason) async {
    try {
      return await _auth.authenticate(localizedReason: reason);
    } catch (_) {
      return false;
    }
  }
}

final biometricsProvider = Provider<Biometrics>((ref) => LocalAuthBiometrics());

/// The unlock switch's name. An iPhone has one or the other, under Apple's
/// name for it.
final unlockLabelProvider = FutureProvider<String>((ref) async {
  if (defaultTargetPlatform != TargetPlatform.iOS) return unlockLabel;
  final touch = await ref.watch(biometricsProvider).isTouchId();
  return touch ? 'Unlock with Touch ID' : unlockLabelIos;
});

const unlockLabel = 'Unlock with fingerprint or face';
const unlockLabelIos = 'Unlock with Face ID';

/// On the lock screen when the unlock has turned itself off.
const unlockTurnedOff =
    'This phone has no screen lock any more, so VoicePlatform opens without '
    'one too. You can turn it back on in Me.';

/// The Me switch "Unlock with fingerprint or face" (spec 22, Sign-in item 8):
/// off by default. It gates opening the app only; incoming calls still ring
/// and can be answered ([isUncoveredCallRoute]).
final biometricUnlockProvider = NotifierProvider<BiometricUnlockNotifier, bool>(
  BiometricUnlockNotifier.new,
);

class BiometricUnlockNotifier extends Notifier<bool> {
  static const storageKey = 'vp.biometricUnlock';

  @override
  bool build() =>
      ref.watch(sharedPreferencesProvider).getBool(storageKey) ?? false;

  /// Turning it on asks for the check once, so a user can't lock themselves out.
  Future<bool> set(bool on) async {
    if (on) {
      final b = ref.read(biometricsProvider);
      if (!await b.isAvailable() ||
          !await b.authenticate('Turn on unlock for VoicePlatform')) {
        return false;
      }
    }
    await ref.read(sharedPreferencesProvider).setBool(storageKey, on);
    state = on;
    return true;
  }
}

/// Covers the app with an unlock screen when it opens or comes back from the
/// background, if the switch is on and someone is signed in.
///
/// The incoming and call screens are never covered, so a call can always be
/// answered and controlled. Everything else is: also what a call screen leads
/// to (Transfer, the tabs), or leaves behind when the call ends. With a call up,
/// the unlock screen has a way back to it.
class AppLock extends ConsumerStatefulWidget {
  const AppLock({
    super.key,
    required this.child,
    required this.moves,
    required this.location,
  });

  final Widget child;

  /// Tells of every change of [location]. A route change rebuilds nothing
  /// here by itself.
  final Listenable moves;

  /// The current route, so the incoming and call screens are never covered.
  final String Function() location;

  @override
  ConsumerState<AppLock> createState() => _AppLockState();
}

class _AppLockState extends ConsumerState<AppLock> with WidgetsBindingObserver {
  late final AppLifecycleListener _listener;
  late bool _locked = ref.read(biometricUnlockProvider);

  /// The unlock turned itself off and the user hasn't read so yet.
  bool _turnedOff = false;

  /// What the last build showed.
  bool _covered = false;

  StreamSubscription<CallSnapshot>? _calls;

  @override
  void initState() {
    super.initState();
    // Before the router, which is built below this: Back comes here first.
    WidgetsBinding.instance.addObserver(this);
    widget.moves.addListener(_moved);
    _calls = ref.read(callEngineProvider).calls.listen((_) {
      if (_covered) _rebuild();
    });
    _listener = AppLifecycleListener(
      onHide: () {
        if (ref.read(biometricUnlockProvider)) setState(() => _locked = true);
      },
    );
  }

  @override
  void didUpdateWidget(AppLock old) {
    super.didUpdateWidget(old);
    if (identical(old.moves, widget.moves)) return;
    old.moves.removeListener(_moved);
    widget.moves.addListener(_moved);
  }

  @override
  void dispose() {
    widget.moves.removeListener(_moved);
    unawaited(_calls?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    _listener.dispose();
    super.dispose();
  }

  void _moved() {
    if (_shouldCover() != _covered) _rebuild();
  }

  bool _firstBuildDone = false;

  /// In the same frame, so the tabs never flash. The router's first route
  /// comes while the app is being built, too late for that frame; until then
  /// no route is known, which is covered.
  void _rebuild() {
    if (!mounted) return;
    if (_firstBuildDone &&
        SchedulerBinding.instance.schedulerPhase !=
            SchedulerPhase.persistentCallbacks) {
      setState(() {});
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
  }

  /// Android's Back while it is covered puts the app behind, as Home does,
  /// and closes nothing underneath: after unlocking, the person is on the
  /// page they left (FU485), not the Keypad of a new start.
  @override
  Future<bool> didPopRoute() async {
    if (!_covered) return false;
    await moveAppToBack();
    return true;
  }

  bool _shouldCover() =>
      ((ref.read(biometricUnlockProvider) && _locked) || _turnedOff) &&
      ref.read(authProvider) is SignedIn &&
      !isUncoveredCallRoute(widget.location());

  void _backToCall() {
    final calls = ref.read(callEngineProvider).activeCalls;
    // From Transfer to its own call, which leaving Transfer takes off hold.
    final transferring = transferringCall(widget.location());
    final router = ref.read(routerProvider);
    if (calls.any((c) => c.id == transferring)) {
      // As Back twice would: a sheet open over Transfer first, then Transfer.
      // Going to the call with the sheet still there counts as no Back.
      router.routerDelegate.navigatorKey.currentState?.popUntil(
        (r) => r.settings is Page,
      );
      router.pop();
      return;
    }
    final call = liveCallRoute(calls);
    if (call != null) router.go(call);
  }

  /// With no passcode or biometrics left on the phone there is nothing to ask
  /// for, and nobody could ever get in. Then the unlock turns itself off:
  /// it accepted the phone's passcode, and taking that off needs the passcode,
  /// so whoever did could already open the app. Signing out instead would stop
  /// the phone ringing and protect nothing more.
  Future<bool> _phoneHasNoLock() async {
    try {
      return !await ref.read(biometricsProvider).isAvailable();
    } catch (_) {
      // Can't tell: stay locked.
      return false;
    }
  }

  Future<void> _unlock() async {
    if (await _phoneHasNoLock()) {
      if (!mounted) return;
      setState(() => _turnedOff = true);
      await ref.read(biometricUnlockProvider.notifier).set(false);
      return;
    }
    final ok = await ref
        .read(biometricsProvider)
        .authenticate('Unlock VoicePlatform');
    if (ok && mounted) setState(() => _locked = false);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(biometricUnlockProvider);
    ref.watch(authProvider);
    if (!_firstBuildDone) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _firstBuildDone = true,
      );
    }
    final show = _covered = _shouldCover();
    final onCall = show && ref.read(callEngineProvider).activeCalls.isNotEmpty;
    return Stack(
      children: [
        // Covered is not only out of sight: a screen reader, a keyboard and a
        // finger already down get nothing from it either. The navigator with
        // its sheets and dialogs is all in here.
        IgnorePointer(
          ignoring: show,
          child: ExcludeSemantics(
            excluding: show,
            child: ExcludeFocus(excluding: show, child: widget.child),
          ),
        ),
        if (show)
          Positioned.fill(
            child: _turnedOff
                ? _LockScreen(
                    text: unlockTurnedOff,
                    label: 'Continue',
                    onPressed: () => setState(() => _turnedOff = false),
                  )
                : _LockScreen(
                    label: 'Unlock',
                    onPressed: _unlock,
                    onBackToCall: onCall ? _backToCall : null,
                  ),
          ),
      ],
    );
  }
}

class _LockScreen extends StatelessWidget {
  const _LockScreen({
    required this.label,
    required this.onPressed,
    this.text,
    this.onBackToCall,
  });
  final String? text;

  /// With a call up. It says nothing about whose.
  final VoidCallback? onBackToCall;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.vp.canvas,
      child: PhoneWidth(
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Each its own stop for a screen reader, not one long name.
                Semantics(
                  container: true,
                  child: const Center(child: VpLogo()),
                ),
                const SizedBox(height: 32),
                if (text case final t?) ...[
                  Text(t, textAlign: TextAlign.center, style: vpMuted(context)),
                  const SizedBox(height: 24),
                ],
                if (onBackToCall case final back?) ...[
                  Semantics(
                    container: true,
                    child: VpButton(label: 'Back to call', onPressed: back),
                  ),
                  const SizedBox(height: 12),
                ],
                Semantics(
                  container: true,
                  child: VpButton(
                    label: label,
                    kind: onBackToCall == null
                        ? VpButtonKind.primary
                        : VpButtonKind.outline,
                    onPressed: onPressed,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
