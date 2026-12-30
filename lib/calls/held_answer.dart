import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../auth/auth.dart';
import '../emergency/emergency.dart' show emergencyOpenProvider;
import '../engine/engine_provider.dart';

/// Swift's news of them. Null on Android, where a call can't be answered before it
/// is here: nothing in this file then does anything.
final heldAnswersChannelProvider = Provider<VpHeldAnswers?>((ref) {
  if (defaultTargetPlatform != TargetPlatform.iOS) return null;
  if (ref.watch(callEngineProvider) is! VpLinphoneEngine) return null;
  final channel = VpHeldAnswers();
  ref.onDispose(channel.close);
  return channel;
});

/// iPhone: a call the user has answered on iOS's screen, and that isn't here yet
/// (IOS-75). It is no call of the engine's, so nothing can hold, merge or transfer it.
@immutable
class HeldAnswer {
  const HeldAnswer(this.id, {this.callId, this.over});
  final String id;

  /// Its call is here, and hasn't connected yet.
  final String? callId;

  /// What to say of its end, for a moment.
  final String? over;

  static const didntConnect = "The call didn't connect";
  static const callEnded = 'Call ended';

  String get words => over ?? 'Connecting';

  /// For the call screen only.
  CallSnapshot get snapshot => CallSnapshot(
    id: id,
    direction: CallDirection.incoming,
    state: over == null ? CallState.incoming : CallState.ended,
    remoteNumber: 'anonymous',
  );
}

/// The one to show: the last answered.
final heldAnswerProvider = NotifierProvider<HeldAnswers, HeldAnswer?>(
  HeldAnswers.new,
);

class HeldAnswers extends Notifier<HeldAnswer?> {
  static const failedFor = Duration(seconds: 3);
  static const endedFor = Duration(milliseconds: 1500);

  /// Oldest first.
  final _all = <HeldAnswer>[];
  final _timers = <Timer>[];

  @override
  HeldAnswer? build() {
    final channel = ref.watch(heldAnswersChannelProvider);
    if (channel == null) return null;
    final news = channel.news.listen(_heard);
    final calls = ref.watch(callEngineProvider).calls.listen(_onCall);
    ref.onDispose(() {
      news.cancel();
      calls.cancel();
      _forgetAll();
    });
    ref.listen(authProvider, (_, s) {
      if (s is SignedIn || s is AuthStarting) return;
      _forgetAll();
      state = null;
    });
    // From before the app was there.
    unawaited(
      channel.take().then((all) {
        if (ref.mounted) all.forEach(_heard);
      }),
    );
    return null;
  }

  void _forgetAll() {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    _all.clear();
  }

  /// The one with this [id], or whose call is [id] now.
  HeldAnswer? of(String id) =>
      _all.where((h) => h.id == id || h.callId == id).firstOrNull;

  void hangUp(String id) {
    _drop(id);
    unawaited(ref.read(heldAnswersChannelProvider)?.end(id));
  }

  void _heard(VpHeldAnswer n) {
    final held = of(n.id);
    if (held?.over != null) return;
    switch (n.news) {
      case VpHeldAnswerNews.waiting:
        if (held == null) _all.add(HeldAnswer(n.id));
        state = _all.last;
      case VpHeldAnswerNews.came:
        _put(HeldAnswer(n.id, callId: n.callId));
      case VpHeldAnswerNews.failed:
        _over(n.id, HeldAnswer.didntConnect, failedFor);
      case VpHeldAnswerNews.cancelled:
        _over(n.id, HeldAnswer.callEnded, endedFor);
      case VpHeldAnswerNews.ended:
        _drop(n.id);
    }
  }

  /// Said on its screen for a moment, if the user is looking at that.
  void _over(String id, String words, Duration time) {
    final app = WidgetsBinding.instance.lifecycleState;
    final inFront =
        app == null ||
        app == AppLifecycleState.resumed ||
        app == AppLifecycleState.inactive;
    if (state?.id != id || !inFront || ref.read(emergencyOpenProvider)) {
      return _drop(id);
    }
    _put(HeldAnswer(id, over: words));
    _timers.add(Timer(time, () => _drop(id)));
  }

  void _onCall(CallSnapshot c) {
    final held = of(c.id);
    if (held != null) {
      // From here on it is a call like any other.
      if (c.state != CallState.incoming) _drop(held.id);
    } else if (c.state == CallState.incoming) {
      // Perhaps the very call, late. What rings comes before what is over.
      _all.removeWhere((h) => h.over != null);
      state = _all.lastOrNull;
    }
  }

  void _put(HeldAnswer h) {
    final at = _all.indexWhere((o) => o.id == h.id);
    if (at < 0) return;
    _all[at] = h;
    state = _all.last;
  }

  void _drop(String id) {
    _all.removeWhere((h) => h.id == id);
    state = _all.lastOrNull;
  }
}
