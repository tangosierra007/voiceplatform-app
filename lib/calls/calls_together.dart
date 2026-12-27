import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/engine_provider.dart';
import '../screens/calls/call_widgets.dart' show callNoticeProvider;

/// The calls that are one, as the engine says. Empty with no merge.
final callsTogetherProvider = NotifierProvider<CallsTogether, Set<String>>(
  CallsTogether.new,
);

const hangUpRefused = "Couldn't hang up. Try again.";

/// Ends calls for the app's own call screen. With several calls up, one tap may
/// mean more than one of them: a merged call ends for everybody.
class CallsTogether extends Notifier<Set<String>> {
  /// Every call on the screen of a merged call, and a moment after they changed:
  /// their rows have moved.
  Set<String> _rows = const {};
  Timer? _moved;

  /// An emergency number is among the calls, or was since there last were none.
  /// Until they are all over, everything here does what it did before.
  bool _emergency = false;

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

  /// Hang up on [callId]'s screen. Merged, it ends the call for everybody.
  Future<void> hangUp(String callId) async {
    // The one on the screen last, or another would take its place for a moment.
    final ids = [
      for (final c in withCall(callId))
        if (c.id != callId) c.id,
      callId,
    ];
    await Future.wait([for (final id in ids) _end(id)]);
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
