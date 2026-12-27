import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../emergency/emergency.dart' show emergencyOpenProvider;
import '../engine/engine_provider.dart';
import '../nav/routes.dart' show Routes, routerProvider;
import '../screens/calls/call_widgets.dart' show callNoticeProvider;
import '../screens/calls/in_call_screen.dart' show holdRefused, resumeRefused;
import 'call_actions.dart' show callBookProvider;

/// The calls that are one, as the engine says. Empty with no merge.
final callsTogetherProvider = NotifierProvider<CallsTogether, Set<String>>(
  CallsTogether.new,
);

const hangUpRefused = "Couldn't hang up. Try again.";

/// Ends calls for the app's own call screen. With several calls up, one tap may
/// mean more than one of them: a merged call ends for everybody, and a call that
/// was put on hold for the one that ends comes back.
class CallsTogether extends Notifier<Set<String>> {
  /// Every call on the screen of a merged call, and a moment after they changed:
  /// their rows have moved.
  Set<String> _rows = const {};
  Timer? _moved;

  /// On hold, by the last event of each call.
  final _held = <String>{};

  /// On hold because somebody wanted that, and not for another call: with Hold, on
  /// the phone's own screen, or by iOS for a mobile call. These never come back by
  /// themselves.
  final _heldOnPurpose = <String>{};

  /// An emergency number is among the calls, or was since there last were none.
  /// Until they are all over, everything here does what it did before.
  bool _emergency = false;

  /// Hung up here, and not gone yet.
  final _going = <String>{};

  @override
  Set<String> build() {
    final engine = ref.watch(callEngineProvider);
    final calls = engine.calls.listen(_onCall);
    ref
      ..onDispose(calls.cancel)
      ..onDispose(() => _moved?.cancel());
    _lookForEmergency();
    return _merged;
  }

  void _lookForEmergency() => _emergency = _up.any(
    (c) => _emergency || isEmergencyNumber(c.remoteNumber),
  );

  Iterable<CallSnapshot> get _up => ref
      .read(callEngineProvider)
      .activeCalls
      .where((c) => c.state != CallState.ended);

  /// One caller left is a call like any other.
  Set<String> get _merged {
    final ids = {
      for (final c in _up)
        if (c.merged) c.id,
    };
    return ids.length < 2 ? const {} : ids;
  }

  void _onCall(CallSnapshot c) {
    _lookForEmergency();
    if (c.state == CallState.heldByMe) {
      if (_held.add(c.id) && !_up.any((o) => o.id != c.id)) {
        _heldOnPurpose.add(c.id);
      }
    } else if (_held.remove(c.id)) {
      _heldOnPurpose.remove(c.id);
    }
    if (c.state == CallState.ended) _heldOnPurpose.remove(c.id);
    final now = _merged;
    final rows = {if (now.isNotEmpty) ..._up.map((c) => c.id)};
    final same = setEquals(now, state);
    if (same && setEquals(rows, _rows)) return;
    _rows = rows;
    if (!same) state = now;
    _moved?.cancel();
    _moved = Timer(const Duration(milliseconds: 500), () {});
  }

  /// The callers in one call with [callId], that one included; empty when it is a
  /// call like any other, and with [_emergency].
  List<CallSnapshot> withCall(String callId) => [
    if (!_emergency && state.contains(callId))
      for (final c in _up)
        if (state.contains(c.id)) c,
  ];

  /// The app is about to hold this one to place a call. Until that call is out or
  /// refused, the app may bring this one back itself (`resumeHeld`), and a Hang up
  /// must not do it as well.
  void holdingForACall(String id) => _heldOnPurpose.add(id);

  /// The call is out, or came to nothing.
  void heldForACall(Iterable<String> ids) => _heldOnPurpose.removeAll(ids);

  /// The Hold button.
  Future<void> hold(String callId) async {
    _heldOnPurpose.add(callId);
    final done = await ref
        .read(callNoticeProvider.notifier)
        .guard(() => ref.read(callEngineProvider).hold(callId), holdRefused);
    if (!done) _heldOnPurpose.remove(callId);
  }

  /// Hang up on [callId]'s screen. Merged, it ends the call for everybody. A call
  /// that waited on hold for this one comes back.
  Future<void> hangUp(String callId) async {
    // The one on the screen last, or another would take its place for a moment.
    final ids = [
      for (final c in withCall(callId))
        if (c.id != callId) c.id,
      callId,
    ];
    final waiting = _waitingFor(ids);
    if (waiting.isEmpty) {
      await Future.wait([for (final id in ids) _end(id)]);
      return;
    }
    _going.addAll(ids);
    // From the tap. After that nobody expects to be heard any more.
    final limit = Timer(const Duration(seconds: 2), () {});
    try {
      final gone = _hungUpHere(ids);
      await Future.wait([for (final id in ids) _end(id)]);
      final byUs = await gone;
      if (!ref.mounted) return;
      _going.removeAll(ids);
      if (byUs) await _takeBack(waiting, limit);
    } finally {
      limit.cancel();
    }
  }

  /// The call on hold, or the merged ones, that a Hang up on [ids] brings back.
  /// Empty when there is none, or when it isn't certain that the person wants it:
  /// from then on somebody hears them.
  Set<String> _waitingFor(List<String> ids) {
    final up = [..._up];
    final ending = up.where((c) => ids.contains(c.id));
    final others = up.where((c) => !ids.contains(c.id));
    final waiting = {for (final c in others) c.id};
    final may =
        // Of the active call, once.
        ending.any((c) => c.state != CallState.heldByMe) &&
        !ids.any(_going.contains) &&
        // Nobody rings, is called or is being transferred.
        others.every((c) => c.state == CallState.heldByMe) &&
        ref.read(callBookProvider).transfer == null &&
        // With several, each on hold by itself, nobody can tell which one.
        (waiting.length == 1 || state.containsAll(waiting)) &&
        !waiting.any(_heldOnPurpose.contains) &&
        !_emergency;
    return may ? waiting : const {};
  }

  /// All of [ids] have ended, and because of us: not when the far end was first,
  /// and not so late that nobody expects anything of it any more.
  Future<bool> _hungUpHere(List<String> ids) {
    final left = {...ids};
    var byUs = false;
    final done = Completer<bool>();
    final sub = ref.read(callEngineProvider).calls.listen((c) {
      if (c.state != CallState.ended || !left.remove(c.id)) return;
      byUs = byUs || c.endReason == EndReason.local;
      if (left.isEmpty && !done.isCompleted) done.complete(byUs);
    });
    final late = Timer(const Duration(seconds: 2), () {
      if (!done.isCompleted) done.complete(false);
    });
    return done.future.whenComplete(() {
      sub.cancel();
      late.cancel();
    });
  }

  /// [waiting] is on the screen by now, unless something else has come since.
  Future<void> _takeBack(Set<String> waiting, Timer limit) async {
    if (await ref.read(otherPhoneCallProvider)() || !ref.mounted) return;
    if (!limit.isActive) return;
    final up = [..._up];
    if (up.isEmpty ||
        !up.every(
          (c) => waiting.contains(c.id) && c.state == CallState.heldByMe,
        ) ||
        ref.read(emergencyOpenProvider)) {
      return;
    }
    final here = ref
        .read(routerProvider)
        .routerDelegate
        .currentConfiguration
        .uri
        .path;
    if (!up.any((c) => here == Routes.inCall(c.id))) return;
    // An iPhone takes merged calls off hold together (IOS-33), Android each by
    // itself.
    final together = defaultTargetPlatform == TargetPlatform.iOS;
    for (final c in together ? up.take(1) : up) {
      await ref
          .read(callNoticeProvider.notifier)
          .guard(
            () => ref.read(callEngineProvider).resume(c.id),
            resumeRefused,
          );
    }
  }

  /// End beside one caller of a merged call: the others go on. Another caller's End
  /// may just have come up under the finger, after a first tap or because somebody
  /// left, so for a moment it does nothing.
  Future<void> endOne(String callId) async {
    if (_moved?.isActive ?? false) return;
    await _end(callId);
  }

  Future<bool> _end(String callId) => ref
      .read(callNoticeProvider.notifier)
      .guard(() => ref.read(callEngineProvider).hangup(callId), hangUpRefused);
}
