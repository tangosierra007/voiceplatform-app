import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../auth/auth.dart';
import '../emergency/emergency.dart' show emergencyOpenProvider;
import '../engine/engine_provider.dart';
import '../screens/calls/call_widgets.dart' show callNoticeProvider;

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

/// One of them never came, and the tabs haven't said so yet (`PhonePromptsHost`).
final heldAnswerLostProvider = NotifierProvider<HeldAnswerLost, bool>(
  HeldAnswerLost.new,
);

class HeldAnswerLost extends Notifier<bool> {
  @override
  bool build() => false;
  void set(bool lost) => state = lost;
}

class HeldAnswers extends Notifier<HeldAnswer?> {
  static const failedFor = Duration(seconds: 3);
  static const endedFor = Duration(milliseconds: 1500);

  /// Oldest first.
  final _all = <HeldAnswer>[];
  final _timers = <Timer>[];

  /// Every one there has been, and their calls.
  final _known = <String>{};
  bool hasWaited(String id) => _known.contains(id);

  /// Whether [location] is the screen of one that is over: nothing on it could ever
  /// lead away from there.
  bool isEmptyScreen(String location) {
    if (!location.startsWith('/in-call/')) return false;
    final id = location.split('/')[2];
    return _known.contains(id) &&
        of(id) == null &&
        !ref.read(callEngineProvider).activeCalls.any((c) => c.id == id);
  }

  /// Hung up here, and then their calls: Swift is ending those.
  final _hungUp = <String>{};
  bool wasHungUp(String callId) => _hungUp.contains(callId);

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
      _lost(false);
      state = null;
    });
    // From before the app was there.
    unawaited(
      channel.take().then((all) {
        if (!ref.mounted) return;
        // Swift leaves out what is over, but for one that never came.
        if (all.any((n) => n.news == VpHeldAnswerNews.failed)) _lost(true);
        all.where((n) => n.news != VpHeldAnswerNews.failed).forEach(_heard);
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

  void _lost(bool lost) => ref.read(heldAnswerLostProvider.notifier).set(lost);

  HeldAnswer? get last => state;

  /// Its call may still ring for the engine, but not for the user.
  bool wasAnswered(String callId) => of(callId) != null || wasHungUp(callId);

  /// The one with this [id], or whose call is [id] now.
  HeldAnswer? of(String id) =>
      _all.where((h) => h.id == id || h.callId == id).firstOrNull;

  void hangUp(String id) {
    _hungUp.addAll([id, ?of(id)?.callId]);
    _drop(id);
    unawaited(ref.read(heldAnswersChannelProvider)?.end(id));
  }

  void _heard(VpHeldAnswer n) {
    _known.addAll([n.id, ?n.callId]);
    final held = of(n.id);
    if (held?.over != null) return;
    if (held == null) {
      if (_hungUp.contains(n.id)) _hungUp.add(n.callId ?? n.id);
      // Hung up here, or the engine has it by now.
      if (n.news != VpHeldAnswerNews.waiting) return;
      _endWords();
      _all.add(HeldAnswer(n.id));
    }
    switch (n.news) {
      case VpHeldAnswerNews.waiting:
        state = _all.last;
      case VpHeldAnswerNews.came:
        _put(HeldAnswer(n.id, callId: n.callId));
      case VpHeldAnswerNews.failed:
        _over(n.id, HeldAnswer.didntConnect, failedFor, lost: true);
      case VpHeldAnswerNews.cancelled:
        _over(n.id, HeldAnswer.callEnded, endedFor);
      case VpHeldAnswerNews.ended:
        _drop(n.id);
    }
  }

  /// Said on its screen for a moment, if the user is looking at the app. With another
  /// call up that one has the screen at once, and it is said there.
  void _over(String id, String words, Duration time, {bool lost = false}) {
    void done() {
      if (lost) _lost(true);
      _drop(id);
    }

    final app = WidgetsBinding.instance.lifecycleState;
    final inFront =
        app == null ||
        app == AppLifecycleState.resumed ||
        app == AppLifecycleState.inactive;
    if (state?.id != id || !inFront || ref.read(emergencyOpenProvider)) {
      return done();
    }
    if (ref.read(callEngineProvider).activeCalls.isNotEmpty) {
      ref
          .read(callNoticeProvider.notifier)
          .say(
            lost ? "The other call didn't connect." : 'The other call ended.',
          );
      return done();
    }
    _put(HeldAnswer(id, over: words));
    _timers.add(
      Timer(time, () {
        if (of(id) != null) done();
      }),
    );
  }

  /// Something new comes before what is over.
  void _endWords() {
    if (_all.any((h) => h.over == HeldAnswer.didntConnect)) _lost(true);
    _all.removeWhere((h) => h.over != null);
  }

  void _onCall(CallSnapshot c) {
    if (c.state != CallState.ended) _endWords();
    final held = of(c.id);
    if (held == null) {
      // Perhaps the very call, late.
      final rings = c.state == CallState.incoming && !wasHungUp(c.id);
      if (rings) _lost(false);
    } else if (c.state != CallState.incoming) {
      // From here on it is a call like any other.
      _all.remove(held);
    }
    state = _all.lastOrNull;
  }

  void _put(HeldAnswer h) {
    _all[_all.indexWhere((o) => o.id == h.id)] = h;
    state = _all.last;
  }

  void _drop(String id) {
    _all.removeWhere((h) => h.id == id);
    state = _all.lastOrNull;
  }
}
