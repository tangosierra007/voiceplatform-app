import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vp_linphone/vp_linphone.dart'
    show VpCommandFailure, VpUiRequest, VpUiRequestKind;

import '../auth/auth.dart';
import '../calls/call_actions.dart';
import '../calls/calls_together.dart';
import '../calls/held_answer.dart';
import '../emergency/emergency.dart' show emergencyOpenProvider;
import '../engine/engine_provider.dart';
import '../engine/phone_extras.dart';
import '../features/recents/recents_data.dart';
import '../screens/calls/call_widgets.dart' show callNoticeProvider;
import '../screens/calls/in_call_screen.dart' show lateFailureText;
import 'routes.dart';

/// Moves between the tabs and the call screens as the engine's calls change:
/// ringing here opens Incoming, connecting or dialling opens In call, and the
/// last call ending goes back to where the user was: the tab they were on or,
/// for a call opened from its notification over another app or the lock
/// screen, that app or the lock screen (B989). Also opens the tab a tapped
/// notice is about (iPhone), and says when a hold, resume, transfer or merge
/// fails after its tap was accepted, wherever the user is by then.
class CallFlow extends ConsumerStatefulWidget {
  const CallFlow({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<CallFlow> createState() => _CallFlowState();
}

class _CallFlowState extends ConsumerState<CallFlow> {
  StreamSubscription<CallSnapshot>? _sub;
  StreamSubscription<VpUiRequest>? _ui;
  late final AppLifecycleListener _lifecycle;
  String? _returnTo;

  late final StreamSubscription<VpCommandFailure> _failures;
  final _failureWaits = <Timer>{};

  /// One that came while the app was in the background: said on return.
  VpCommandFailure? _unsaid;

  /// The engine sends a failure ahead of the call's new state, or of the end
  /// that caused it. What to say, and where, depends on that.
  static const _stateFollows = Duration(milliseconds: 200);

  @override
  void initState() {
    super.initState();
    // Back in front (perhaps unlocked now): a Bluetooth ask held while the
    // phone was locked goes ahead if its call is still up.
    _lifecycle = AppLifecycleListener(
      onResume: () {
        _askHeldBluetooth();
        _sayUnsaid();
      },
    );
    // From the first call on, whichever screen shows.
    ref.listenManual(callsTogetherProvider, (_, _) {});
    _failures = ref.read(commandFailuresProvider).listen(_onFailure);
    _sub = ref.read(callEngineProvider).calls.listen(_onCall);
    // The incoming-call notification and full-screen intent (WS3 3.2): a
    // cold start brings one request; a running app gets them as a stream.
    final ui = ref.read(engineUiProvider);
    _ui = ui.requests.listen(_onUiRequest);
    ui.take().then((r) {
      if (r != null && mounted) _onUiRequest(r);
    });
    // A tap that started the app waits for the stored sign-in to be read.
    ref.listenManual<AuthState>(authProvider, (_, _) {
      // After the router's own move away from the start screen.
      if (_tapped != null) scheduleMicrotask(_openTapped);
    });
    ref.listenManual<bool>(emergencyOpenProvider, (_, open) {
      if (!open && mounted) _afterEmergency();
    });
    ref.listenManual<HeldAnswer?>(heldAnswerProvider, _onHeld);
  }

  /// iPhone, all that have been here: each takes the screen once.
  final _heldSeen = <String>{};

  /// iPhone: a call answered on iOS's screen shows before it is here. After that only
  /// the user moves, or the end of the one on the screen.
  void _onHeld(HeldAnswer? before, HeldAnswer? now) {
    if (!mounted) return;
    final isNew = now != null && _heldSeen.add(now.id);
    if (_emergencyOpen) {
      if (isNew) _waiting.add(now.id);
      return;
    }
    final router = ref.read(routerProvider);
    final here = router.routerDelegate.currentConfiguration.uri.path;
    final held = ref.read(heldAnswerProvider.notifier);
    if (!isNew && !held.isEmptyScreen(here)) return;
    _returnTo ??= isCallRoute(here) ? null : here;
    final live = _live(ref.read(callEngineProvider).activeCalls);
    if (live == null) return _backFrom(here);
    if (here == live) return;
    // The buttons of another call come to where these were.
    final goesOn = isNew || live == Routes.inCall(before?.callId ?? '');
    router.go(live, extra: goesOn ? null : afterAnotherCall);
  }

  String? _live(List<CallSnapshot> calls) =>
      liveCallRoute(calls, held: ref.read(heldAnswerProvider.notifier));

  /// Nothing takes the place of the emergency sheet: only the person closes it.
  bool get _emergencyOpen => ref.read(emergencyOpenProvider);

  /// Calls that would have taken the screen meanwhile.
  final _waiting = <String>{};

  /// The person has closed the emergency sheet: what the calls did behind it
  /// shows now.
  void _afterEmergency() {
    final router = ref.read(routerProvider);
    final here = router.routerDelegate.currentConfiguration.uri.path;
    final calls = ref.read(callEngineProvider).activeCalls;
    final waited =
        calls.any((c) => _waiting.contains(c.id)) ||
        _waiting.contains(ref.read(heldAnswerProvider)?.id) ||
        // The other call ended behind the sheet, and this one waits on.
        (calls.isEmpty && ref.read(heldAnswerProvider) != null);
    _waiting.clear();
    final over =
        isCallRoute(here) && !calls.any((c) => c.id == here.split('/')[2]);
    final live = _live(calls);
    if (live != null) {
      // Its buttons may be where the sheet was tapped last.
      if ((over || waited) && here != live) {
        router.go(live, extra: afterAnotherCall);
      }
    } else {
      _backFrom(here);
    }
    _openTapped();
    _askHeldBluetooth();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _sub?.cancel();
    _ui?.cancel();
    _failures.cancel();
    for (final t in _failureWaits) {
      t.cancel();
    }
    _snackGone?.call();
    super.dispose();
  }

  void _onFailure(VpCommandFailure f) {
    late final Timer t;
    t = Timer(_stateFollows, () {
      _failureWaits.remove(t);
      switch (WidgetsBinding.instance.lifecycleState) {
        case AppLifecycleState.hidden ||
            AppLifecycleState.paused ||
            AppLifecycleState.detached:
          _unsaid = f;
        default:
          _sayFailed(f);
      }
    });
    _failureWaits.add(t);
  }

  void _sayUnsaid() {
    final f = _unsaid;
    _unsaid = null;
    if (f != null) _sayFailed(f);
  }

  /// On a call screen its own notice, and on a tab a snack bar. Both are live
  /// regions, so VoiceOver says them.
  void _sayFailed(VpCommandFailure f) {
    if (!mounted) return;
    final router = ref.read(routerProvider).routerDelegate;
    Uri here() => router.currentConfiguration.uri;
    final onCall = isCallRoute(here().path);
    final text = lateFailureText(
      f,
      ref.read(callEngineProvider).activeCalls,
      onScreen: onCall ? here().pathSegments[1] : null,
    );
    if (text == null) return;
    if (onCall) return ref.read(callNoticeProvider.notifier).say(text);
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final bar = messenger.showSnackBar(SnackBar(content: Text(text)));
    // It would follow the user back to the call and cover Hang up there.
    void moved() {
      if (!isCallRoute(here().path)) return;
      _snackGone?.call();
      messenger.clearSnackBars();
    }

    _snackGone?.call();
    router.addListener(moved);
    void gone() {
      router.removeListener(moved);
      if (_snackGone == gone) _snackGone = null;
    }

    _snackGone = gone;
    bar.closed.then((_) => gone());
  }

  /// Stops watching for the way back to the call.
  VoidCallback? _snackGone;

  /// The tapped notice's tab, until the app can open it.
  VpUiRequestKind? _tapped;

  /// Signed out it is dropped: the sign-in screens come first. With a call on
  /// the screen it waits until the call ends: nothing takes the place of
  /// Answer or Hang up.
  void _openTapped() {
    final kind = _tapped;
    if (!mounted || kind == null) return;
    final auth = ref.read(authProvider);
    if (auth is AuthStarting || _emergencyOpen) return;
    _tapped = null;
    if (auth is! SignedIn) return;
    if (kind == VpUiRequestKind.showVoicemail) {
      ref.read(recentsFilterProvider.notifier).set(RecentsFilter.voicemail);
    }
    final to = kind == VpUiRequestKind.showVoicemail
        ? Routes.recents
        : Routes.messages;
    final router = ref.read(routerProvider);
    final here = router.routerDelegate.currentConfiguration.uri.path;
    final call = _live(ref.read(callEngineProvider).activeCalls);
    if (isCallRoute(here) || (here == Routes.starting && call != null)) {
      _returnTo = to;
    } else {
      router.go(to);
    }
  }

  void _onUiRequest(VpUiRequest r) {
    switch (r.kind) {
      case VpUiRequestKind.showVoicemail || VpUiRequestKind.showMessages:
        _tapped = r.kind;
        return _openTapped();
      case VpUiRequestKind.showIncoming || VpUiRequestKind.showCall:
        break;
    }
    // Over before the app had started: its screen would stay for good, empty and
    // with nothing to tap. A call the engine still has is known here by now.
    final calls = ref.read(callEngineProvider).activeCalls;
    if (!calls.any((c) => c.id == r.callId)) return;
    final router = ref.read(routerProvider);
    final here = router.routerDelegate.currentConfiguration.uri.path;
    _returnTo ??= isCallRoute(here) ? null : here;
    // An iPhone's comes with an answer on iOS's own screen. Android's is a tap on
    // the call's notification, or its call over the lock screen, where nothing
    // behind the sheet may show.
    if (_emergencyOpen && defaultTargetPlatform == TargetPlatform.iOS) {
      _waiting.add(r.callId);
      return;
    }
    router.go(
      r.kind == VpUiRequestKind.showIncoming
          ? Routes.incoming(r.callId)
          : _callOrRinging(r.callId),
    );
  }

  /// The call screen of [callId], unless another call still rings: two that
  /// came together, one of them just answered, or one that came as the user
  /// called somebody. The one ringing comes first, as a second call does, or
  /// nothing on the screen would answer it.
  String _callOrRinging(String callId) {
    final other = ref
        .read(callEngineProvider)
        .activeCalls
        .where((o) => o.id != callId && o.state == CallState.incoming)
        .where((o) => !ref.read(heldAnswerProvider.notifier).wasAnswered(o.id))
        .firstOrNull;
    return other == null ? Routes.inCall(callId) : Routes.incoming(other.id);
  }

  final Map<String, CallState> _last = {};

  /// Calls BLUETOOTH_CONNECT has been asked for (or is being): once per call.
  final Set<String> _bluetoothAsked = {};

  /// An ask was held because the phone was locked and hasn't been shown
  /// since (FU80). It outlives its call: shown once, when the app next comes
  /// to the front unlocked with no call up, or at the next call, whichever
  /// is first. However many locked calls held it, it is one ask.
  bool _bluetoothOwed = false;

  /// The owed ask is on its way (two resumes close together ask once).
  bool _owedAsking = false;

  /// BLUETOOTH_CONNECT for a connected call, once, and never while the lock
  /// screen is up (FU69): Android's permission prompt can't show over it, so
  /// it took the screen from the call screen and the lock screen came back
  /// over the call. Held, it is asked at the call's next change or when the
  /// app comes back to the front, once the phone is unlocked; if the call
  /// ends first, when the app next comes to the front unlocked or at the
  /// next call (FU80).
  Future<void> _askBluetooth(String callId) async {
    if (!_bluetoothAsked.add(callId)) return;
    final locked = await ref.read(phoneExtrasProvider).isLocked();
    if (!mounted) return;
    final calls = ref.read(callEngineProvider).activeCalls;
    final live = calls.any(
      (o) => o.id == callId && o.state == CallState.connected,
    );
    if (locked || !live || _ringing(calls)) {
      if (locked) _bluetoothOwed = true;
      _bluetoothAsked.remove(callId);
      return;
    }
    _bluetoothOwed = false;
    await ref.read(micPermissionProvider).requestBluetooth();
  }

  /// Another call rings (call waiting): no prompt between the user and its
  /// Answer button (WS6). The ask waits for the next change or resume.
  static bool _ringing(Iterable<CallSnapshot> calls) =>
      calls.any((o) => o.state == CallState.incoming);

  void _askHeldBluetooth() {
    if (_emergencyOpen) return;
    final calls = ref.read(callEngineProvider).activeCalls;
    if (_ringing(calls)) return;
    for (final c in calls) {
      if (c.state == CallState.connected && !_bluetoothAsked.contains(c.id)) {
        unawaited(_askBluetooth(c.id));
      }
    }
    // A call ringing or being dialled asks for itself once it connects:
    // never a prompt between the user and Answer (WS6).
    if (calls.isEmpty) unawaited(_askOwedBluetooth());
  }

  /// The ask held for a call that has since ended (FU80): once, unlocked,
  /// with no call up.
  Future<void> _askOwedBluetooth() async {
    if (!_bluetoothOwed || _owedAsking) return;
    _owedAsking = true;
    try {
      final locked = await ref.read(phoneExtrasProvider).isLocked();
      if (!mounted || locked || !_bluetoothOwed) return;
      if (ref.read(callEngineProvider).activeCalls.isNotEmpty) return;
      _bluetoothOwed = false;
      await ref.read(micPermissionProvider).requestBluetooth();
    } finally {
      _owedAsking = false;
    }
  }

  void _onCall(CallSnapshot c) {
    final router = ref.read(routerProvider);
    final here = router.routerDelegate.currentConfiguration.uri.path;
    final prev = _last[c.id];
    _last[c.id] = c.state;
    _returnTo ??= isCallRoute(here) ? null : here;
    final showing =
        here.startsWith(Routes.inCall(c.id)) || here == Routes.incoming(c.id);
    if (_emergencyOpen) {
      if (c.state == CallState.ended) {
        _last.remove(c.id);
        _bluetoothAsked.remove(c.id);
      } else if (prev == null && !showing) {
        _waiting.add(c.id);
      }
      return;
    }
    switch (c.state) {
      case CallState.incoming:
        final held = ref.read(heldAnswerProvider.notifier);
        if (prev == null && !held.wasHungUp(c.id)) {
          router.go(
            held.of(c.id) == null ? Routes.incoming(c.id) : Routes.inCall(c.id),
          );
        }
      case CallState.dialling:
        if (!showing) router.go(_callOrRinging(c.id));
      case CallState.connected:
        // BLUETOOTH_CONNECT once the call is up, never before answering
        // (WS6): the system dialog must not stand between the user and the
        // Answer button. Any path that ends connected passes here, including
        // answering after a trip to Settings for the microphone. Not over
        // the lock screen (FU69; see _askBluetooth).
        unawaited(_askBluetooth(c.id));
        // Only on the change to connected: a merge, a mute, the far end's own
        // hold or a transfer that comes back must not move.
        if (prev != CallState.connected &&
            prev != CallState.heldByMe &&
            prev != CallState.heldByRemote &&
            prev != CallState.transferring &&
            !here.startsWith(Routes.inCall(c.id))) {
          router.go(_callOrRinging(c.id));
        }
      case CallState.ended:
        _last.remove(c.id);
        _bluetoothAsked.remove(c.id);
        if (!showing && isCallRoute(here)) return;
        final engine = ref.read(callEngineProvider);
        // One still ringing before one that is up.
        final next = _live([
          for (final o in engine.activeCalls)
            if (o.id != c.id) o,
        ]);
        if (next != null) {
          router.go(next, extra: afterAnotherCall);
        } else {
          _backFrom(here);
        }
      default:
        // The app has started under a call that is on hold or rings there. With
        // the sign-in still being read, or not to be read at all, there is
        // nowhere else to end it.
        if (prev == null && here == Routes.starting) {
          router.go(_callOrRinging(c.id));
        }
    }
  }

  /// No call is left.
  void _backFrom(String here) {
    // Forgotten on a tab too: the next call may find the user, or the next
    // person, somewhere else.
    final to = _returnTo ?? Routes.keypad;
    _returnTo = null;
    if (!isCallRoute(here)) return;
    if (Uri.parse(to).path == Routes.recents) {
      ref.read(returnFromCallProvider).toRecents();
    }
    ref.read(routerProvider).go(to);
    // B989: a call opened from its notification over another app or the lock
    // screen hands the phone back there, as the phone's own dialler does; the
    // tabs stay where they were for next time. The engine knows what was in
    // front when it rang.
    unawaited(ref.read(phoneExtrasProvider).moveToBackAfterCall());
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
