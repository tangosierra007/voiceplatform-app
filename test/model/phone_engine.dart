// The phone's SIP engine for the model tests: the rules both native engines
// share, with the time that passes between them and the app. What the app asks
// for takes a moment to arrive, and what happens takes a moment to be heard of,
// always in order, as on the platform channel.
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:call_engine/call_engine.dart';
import 'package:voiceplatform_app/engine/kept_account.dart';
import 'package:vp_linphone/vp_linphone.dart' show VpCommand, VpCommandFailure;

/// One thing the app asked of a call.
class Asked {
  const Asked(this.what, this.callId);
  final String what;
  final String? callId;

  @override
  String toString() => callId == null ? what : '$what $callId';
}

/// A register as the platform sees it.
class Registering {
  const Registering(this.at, this.user, this.password, this.refused);
  final DateTime at;
  final String user;
  final String password;
  final bool refused;
}

class _Call {
  _Call(this.id, this.number, {required this.incoming, required this.state});
  final String id;
  final String number;
  final bool incoming;
  CallState state;
  DateTime? connectedAt;
  bool merged = false;
}

class PhoneEngine implements CallEngine {
  PhoneEngine(this.random, this.now, {required this.ios});
  final Random random;
  final DateTime Function() now;

  /// The iPhone's rules where they differ.
  final bool ios;

  /// Whether the platform takes this sign-in.
  bool Function(String user, String password) accepts = (_, _) => true;
  bool network = true;
  bool microphone = true;

  /// The next command is refused at once, or accepted and failed later.
  bool refuseNext = false;
  bool failNext = false;

  final asked = <Asked>[];
  final registers = <Registering>[];

  /// The person's last tap, counted by the model.
  int tap = 0;

  /// Calls whose INVITE went out, by the tap they came from. One that CallKit
  /// refused never rang anybody.
  final wentOut = <int, int>{};

  /// [call] was asked to place an emergency number: the app's own check has to
  /// come first.
  bool emergencyReached = false;

  final _calls = StreamController<CallSnapshot>.broadcast();
  final _registration = StreamController<RegistrationEvent>.broadcast();
  final _audio = StreamController<AudioState>.broadcast();
  final failures = StreamController<VpCommandFailure>.broadcast();
  final _native = <String, _Call>{};
  final _heard = <String, CallSnapshot>{};
  final _timers = <Timer>{};
  bool _started = false;
  bool _disposed = false;
  bool muted = false;

  /// Why each call ended.
  final ends = <String, EndReason>{};
  AudioRoute route = AudioRoute.earpiece;
  Set<AudioRoute> routes = {AudioRoute.earpiece, AudioRoute.speaker};
  SipAccount? account;
  SipAccount? kept;
  DateTime? keptAt;
  bool registered = false;
  int _ids = 0;

  // ------------------------------------------------------------- the wire

  DateTime _lastDown = DateTime.utc(0);
  DateTime _lastUp = DateTime.utc(0);

  /// Nothing is on its way in either direction.
  bool get quiet => _timers.isEmpty;

  void later(Duration d, void Function() f) {
    late final Timer t;
    t = Timer(d, () {
      _timers.remove(t);
      if (!_disposed) f();
    });
    _timers.add(t);
  }

  Duration _lag(int most) => Duration(milliseconds: random.nextInt(most + 1));

  /// To the native side.
  Future<T> _down<T>(FutureOr<T> Function() f) {
    final done = Completer<T>();
    var at = now().add(_lag(random.nextInt(4) == 0 ? 80 : 5));
    if (at.isBefore(_lastDown)) at = _lastDown;
    _lastDown = at;
    later(at.difference(now()), () async {
      try {
        final r = f();
        final v = r is Future<T> ? await r : r;
        _up(() => done.complete(v));
      } catch (e) {
        _up(() => done.completeError(e));
      }
    });
    return done.future;
  }

  /// Back to the app.
  void _up(void Function() f) {
    var at = now().add(_lag(random.nextInt(4) == 0 ? 60 : 3));
    if (at.isBefore(_lastUp)) at = _lastUp;
    _lastUp = at;
    later(at.difference(now()), f);
  }

  CallSnapshot _snapshot(_Call c, {EndReason? reason}) => CallSnapshot(
    id: c.id,
    direction: c.incoming ? CallDirection.incoming : CallDirection.outgoing,
    state: c.state,
    remoteNumber: c.number,
    startedAt: now(),
    connectedAt: c.connectedAt,
    muted: muted,
    encrypted: c.connectedAt != null,
    hdAudio: c.connectedAt != null,
    incoming: c.incoming ? const IncomingInfo() : null,
    endReason: reason,
    merged: c.merged && c.state != CallState.ended,
  );

  void _tell(_Call c, {EndReason? reason}) {
    final s = _snapshot(c, reason: reason);
    _up(() {
      if (s.state == CallState.ended) {
        _heard.remove(s.id);
      } else {
        _heard[s.id] = s;
      }
      _calls.add(s);
    });
  }

  void _set(_Call c, CallState s) {
    if (!_native.containsKey(c.id)) return;
    c.state = s;
    if (s == CallState.connected) c.connectedAt ??= now();
    _tell(c);
  }

  void _end(_Call c, EndReason reason) {
    if (_native.remove(c.id) == null) return;
    c.state = CallState.ended;
    ends[c.id] = reason;
    _tell(c, reason: reason);
    // The last one left comes out of the merge.
    final left = [..._native.values.where((o) => o.merged)];
    if (left.length == 1) {
      left.single.merged = false;
      _tell(left.single);
    }
    if (_native.isEmpty && ios && muted) muted = false;
  }

  // ---------------------------------------------------------- what is so

  Map<String, CallState> get states => {
    for (final c in _native.values) c.id: c.state,
  };
  bool isMerged(String id) => _native[id]?.merged ?? false;
  bool get anyUp => _native.isNotEmpty;

  // ------------------------------------------------------- the far end

  /// iPhone, below the minimum version: nobody hears of a new call here.
  bool _refusesNew = false;
  Future<void> refuseNewCalls(bool on) async => _refusesNew = on && ios;

  /// Its id, or null when the engine takes no more calls.
  String? ring(String number) {
    if (_refusesNew) return null;
    final c = _Call(
      'c${'${++_ids}'.padLeft(4, '0')}',
      number,
      incoming: true,
      state: CallState.incoming,
    );
    _native[c.id] = c;
    _tell(c);
    return c.id;
  }

  // ----------------------------------------------- the phone's own screens

  /// Answered on Apple's screen: the app hears of it, and of what follows. What
  /// [show] does comes to the app in turn.
  void appleAnswers(String id, void Function() show) {
    final c = _native[id];
    if (c == null || c.state != CallState.incoming || !microphone) return;
    for (final o in [..._native.values]) {
      if (_unanswered.contains(o.state)) _end(o, EndReason.local);
    }
    _holdOthers(c);
    _up(show);
    later(_lag(150), () {
      if (c.state == CallState.incoming) _set(c, CallState.connected);
    });
  }

  /// Declined, or hung up, there.
  void appleEnds(String id) {
    final c = _native[id];
    if (c == null) return;
    _end(
      c,
      c.state == CallState.incoming ? EndReason.declined : EndReason.local,
    );
  }

  void appleMutes() {
    muted = !muted;
    _native.values.forEach(_tell);
  }

  /// The engine went on without the app, or a push started it first: what it has
  /// reaches the app a moment after its start.
  void goOnFrom(PhoneEngine before) {
    _started = before._started;
    _ids = before._ids;
    account = before.account;
    registered = before.registered;
    _refusedNow = before._refusedNow;
    muted = before.muted;
    route = before.route;
    routes = before.routes;
    // As syncState() on the phone.
    _say(
      RegistrationEvent(
        registered
            ? RegistrationState.ok
            : account == null
            ? RegistrationState.none
            : RegistrationState.progress,
      ),
    );
    for (final c in before._native.values) {
      _native[c.id] = c;
      _tell(c);
    }
    _tellAudio();
  }

  /// So that no call has the id of one before.
  void countFrom(PhoneEngine before) => _ids = before._ids;

  /// Every call it has is known to the app.
  Future<void> caughtUp() => _down(() {});

  void farRings(String id) =>
      _farEnd(id, {CallState.dialling}, (c) => _set(c, CallState.ringing));

  void farAnswers(String id) =>
      _farEnd(id, {CallState.dialling, CallState.ringing}, (c) {
        _holdOthers(c);
        _set(c, CallState.connected);
      });

  void farHolds(String id) => _farEnd(id, {
    CallState.connected,
  }, (c) => c.merged ? null : _set(c, CallState.heldByRemote));

  void farResumes(String id) => _farEnd(id, {CallState.heldByRemote}, (c) {
    // The person may be on another call by now, and nobody puts this one on hold.
    if (_native.values.any((o) => o.state == CallState.connected)) {
      stayedLive.add(id);
    }
    _set(c, CallState.connected);
  });

  void farEnds(String id, EndReason reason) =>
      _farEnd(id, CallState.values.toSet(), (c) => _end(c, reason));

  void _farEnd(String id, Set<CallState> from, void Function(_Call) f) {
    final c = _native[id];
    if (c != null && from.contains(c.state)) f(c);
  }

  void devices(Set<AudioRoute> available, AudioRoute now) {
    routes = {...available};
    route = now;
    _tellAudio();
  }

  void _tellAudio() {
    final s = AudioState(route: route, available: {...routes});
    _up(() => _audio.add(s));
  }

  void networkGoes() {
    network = false;
    if (account != null) {
      registered = false;
      _say(
        const RegistrationEvent(
          RegistrationState.failed,
          failure: RegistrationFailure.network,
        ),
      );
    }
  }

  void networkComes() {
    network = true;
    if (account != null && !_refusedNow) _register(account!);
  }

  // ----------------------------------------------------------- commands

  _Call _call(String id) => _native[id] ?? (throw NoSuchCall(id));

  static void _in(_Call c, Set<CallState> ok) {
    if (!ok.contains(c.state)) throw InvalidState('${c.id} is ${c.state.name}');
  }

  void _mayRefuse() {
    if (!refuseNext) return;
    refuseNext = false;
    throw const InvalidState('refused');
  }

  /// Accepted, and refused by the far end afterwards. Only the iPhone says so.
  bool _willFail(_Call c, VpCommand command, void Function() after) {
    if (!failNext) return false;
    failNext = false;
    later(_lag(400), () {
      if (!_native.containsKey(c.id)) return;
      if (ios) {
        final id = c.id;
        _up(() => failures.add(VpCommandFailure(id, command)));
      }
      after();
    });
    return true;
  }

  Future<T> _ask<T>(String what, String? id, FutureOr<T> Function() f) {
    asked.add(Asked(what, id));
    return _down(f);
  }

  /// Live beside another call, as Android's engine leaves it: their far end refused
  /// the hold, or took us off hold while the person was on the other one.
  final stayedLive = <String>{};

  /// One call, or one merge, has the sound: the others go on hold.
  void _holdOthers(_Call but) {
    for (final o in [..._native.values]) {
      if (o == but || (o.merged && but.merged)) continue;
      if (o.state != CallState.connected) continue;
      // Refused by its far end: two live calls that nobody merged. The iPhone's
      // engine doesn't leave it at that. We can always leave a merge.
      if (!ios && !o.merged && failNext) {
        failNext = false;
        stayedLive.add(o.id);
        continue;
      }
      _set(o, CallState.heldByMe);
    }
  }

  static const _unanswered = {CallState.dialling, CallState.ringing};
  bool get _ringsOut =>
      _native.values.any((c) => _unanswered.contains(c.state));

  @override
  Future<String> call(String number, {String? callerId}) {
    if (isEmergencyNumber(number)) {
      emergencyReached = true;
      return Future.error(const EmergencyNumberUseDialler());
    }
    final from = tap;
    void goesOut() => wentOut[from] = (wentOut[from] ?? 0) + 1;
    return _ask('call', number, () {
      if (!_started || !registered) throw const NotRegistered();
      if (!microphone) throw const MicrophoneDenied();
      if (_refusesNew) throw const InvalidState('the app must be updated');
      // liblinphone can't hold a call that rings out.
      if (_ringsOut) throw const InvalidState('Another call is ringing out');
      final late = ios && failNext;
      if (!late) _mayRefuse();
      failNext = false;
      final c = _Call(
        'c${'${++_ids}'.padLeft(4, '0')}',
        number,
        incoming: false,
        state: CallState.dialling,
      );
      _native[c.id] = c;
      _tell(c);
      if (!ios) {
        goesOut();
        _holdOthers(c);
        return c.id;
      }
      // CallKit is asked first, and may say no.
      final sent = Completer<String>();
      later(_lag(300), () {
        if (late && _native.containsKey(c.id)) {
          _end(c, EndReason.failed);
          return sent.completeError(const InvalidState('not started'));
        }
        // Not one that has been hung up meanwhile.
        if (_native.containsKey(c.id)) {
          goesOut();
          _holdOthers(c);
        }
        sent.complete(c.id);
      });
      return sent.future;
    });
  }

  @override
  Future<void> answer(String callId) => _ask('answer', callId, () {
    final c = _call(callId);
    _in(c, {CallState.incoming});
    if (!microphone) throw const MicrophoneDenied();
    _mayRefuse();
    if (_ringsOut) {
      if (!ios) throw const InvalidState('Answer failed');
      for (final o in [..._native.values]) {
        if (_unanswered.contains(o.state)) _end(o, EndReason.local);
      }
    }
    _holdOthers(c);
    later(_lag(150), () {
      if (c.state == CallState.incoming) _set(c, CallState.connected);
    });
  });

  @override
  Future<void> decline(String callId) => _ask('decline', callId, () {
    final c = _call(callId);
    _in(c, {CallState.incoming});
    _end(c, EndReason.declined);
  });

  @override
  Future<void> toVoicemail(String callId) => _ask('toVoicemail', callId, () {
    final c = _call(callId);
    _in(c, {CallState.incoming});
    _end(c, EndReason.toVoicemail);
  });

  @override
  Future<void> hangup(String callId) => _ask('hangup', callId, () {
    _end(_call(callId), EndReason.local);
  });

  @override
  Future<void> hold(String callId) => _ask('hold', callId, () {
    final c = _call(callId);
    _in(c, {CallState.connected, CallState.heldByRemote, CallState.heldByMe});
    if (c.state == CallState.heldByMe) return;
    _mayRefuse();
    if (c.merged) {
      for (final o in _native.values.where((o) => o.merged)) {
        _set(o, CallState.heldByMe);
      }
      return;
    }
    if (_willFail(c, VpCommand.hold, () {
      // The iPhone's engine holds it again when the person is on another call.
      final other = _native.values.any(
        (o) => o != c && o.state == CallState.connected,
      );
      if (!ios || !other) _set(c, CallState.connected);
    })) {
      ios ? _set(c, CallState.heldByMe) : stayedLive.add(c.id);
      return;
    }
    if (ios) return _set(c, CallState.heldByMe);
    later(_lag(150), () {
      if (c.state != CallState.connected) return;
      _set(c, CallState.heldByMe);
    });
  });

  /// The app asks for a resume.
  void Function(String callId) onResume = (_) {};

  @override
  Future<void> resume(String callId) {
    onResume(callId);
    return _resume(callId);
  }

  Future<void> _resume(String callId) => _ask('resume', callId, () {
    final c = _call(callId);
    _in(c, {CallState.heldByMe});
    _mayRefuse();
    if (_willFail(c, VpCommand.resume, () {})) return;
    if (c.merged) {
      _holdOthers(c);
      for (final o in _native.values.where((o) => o.merged)) {
        _set(o, CallState.connected);
      }
      return;
    }
    _holdOthers(c);
    later(_lag(150), () {
      if (c.state == CallState.heldByMe) _set(c, CallState.connected);
    });
  });

  @override
  Future<void> setMuted(bool on) => _ask('mute $on', null, () {
    _mayRefuse();
    muted = on;
    _native.values.forEach(_tell);
  });

  @override
  Future<void> sendDtmf(String callId, String digits) =>
      _ask('dtmf', callId, () {
        _in(_call(callId), {CallState.connected});
        _mayRefuse();
      });

  @override
  Future<void> transferBlind(String callId, String target) {
    if (isEmergencyNumber(target)) {
      return Future.error(const EmergencyNumberUseDialler());
    }
    return _ask('transfer', callId, () {
      final c = _call(callId);
      if (c.state == CallState.incoming) throw const InvalidState('ringing');
      _mayRefuse();
      if (_willFail(c, VpCommand.transfer, () {})) return;
      later(_lag(400), () => _end(c, EndReason.local));
    });
  }

  @override
  Future<void> transferAttended(String callId, String consultCallId) =>
      _ask('transferAttended', callId, () {
        final c = _call(callId);
        final consult = _call(consultCallId);
        _in(consult, {CallState.connected, CallState.heldByMe});
        _mayRefuse();
        _set(c, CallState.transferring);
        final failed = _willFail(
          c,
          VpCommand.transfer,
          () => _set(c, CallState.heldByMe),
        );
        if (failed) return;
        later(_lag(400), () {
          _end(consult, EndReason.local);
          _end(c, EndReason.local);
        });
      });

  @override
  Future<void> merge(String callIdA, String callIdB) => _ask(
    'merge',
    callIdA,
    () {
      final a = _call(callIdA);
      final b = _call(callIdB);
      const ok = {CallState.connected, CallState.heldByMe};
      _in(a, ok);
      _in(b, ok);
      _mayRefuse();
      // Android's merge doesn't fail later: the call that won't come back stays
      // on hold in it.
      final stays = !ios && failNext;
      if (stays) failNext = false;
      if (_willFail(a, VpCommand.merge, () {})) return;
      for (final c in [a, b]) {
        c.merged = true;
        // Both are told of it, the one that was live already too.
        if (stays || c.state == CallState.connected) {
          _tell(c);
        } else {
          _set(c, CallState.connected);
        }
      }
      if (stays) return;
      // Back in a merge on hold, with everybody; any other call gives way.
      _holdOthers(a);
      for (final o in [..._native.values]) {
        if (o.merged && o.state == CallState.heldByMe) {
          _set(o, CallState.connected);
        }
      }
    },
  );

  @override
  Future<void> setAudioRoute(AudioRoute r) => _ask('route ${r.name}', null, () {
    if (!routes.contains(r)) throw const InvalidState('no such route');
    _mayRefuse();
    route = r;
    _tellAudio();
  });

  // ------------------------------------------------------- registration

  /// The account in use has been refused: nothing goes out for it by itself.
  bool _refusedNow = false;
  int _turn = 0;

  void _say(RegistrationEvent e) => _up(() => _registration.add(e));

  void _register(SipAccount a) {
    account = a;
    _refusedNow = false;
    final turn = ++_turn;
    _say(const RegistrationEvent(RegistrationState.progress));
    later(_lag(300), () {
      if (turn != _turn || account != a) return;
      if (!network) {
        return _say(
          const RegistrationEvent(
            RegistrationState.failed,
            failure: RegistrationFailure.network,
          ),
        );
      }
      final ok = accepts(a.authUsername, a.password);
      registers.add(Registering(now(), a.authUsername, a.password, !ok));
      registered = ok;
      _refusedNow = !ok;
      _say(
        ok
            ? const RegistrationEvent(RegistrationState.ok, sipCode: 200)
            : const RegistrationEvent(
                RegistrationState.failed,
                failure: RegistrationFailure.forbidden,
                sipCode: 403,
              ),
      );
    });
  }

  @override
  Future<void> start() => _down(() => _started = true);

  @override
  Future<void> stop() => _down(() {
    for (final c in [..._native.values]) {
      _end(c, EndReason.local);
    }
    _started = false;
    if (account != null) {
      _say(const RegistrationEvent(RegistrationState.cleared));
    }
    account = null;
    registered = false;
    _turn++;
  });

  @override
  Future<void> register(SipAccount a) => _down(() {
    if (!_started) throw const InvalidState('Engine not started');
    _refusesNew = false;
    kept = a;
    keptAt = now();
    _register(a);
  });

  @override
  Future<void> unregister() => _down(() {
    kept = null;
    keptAt = null;
    if (account == null) return null;
    final done = Completer<void>();
    // Calls that are up end with stop(), as in both engines.
    later(registered ? _lag(400) : Duration.zero, () {
      account = null;
      registered = false;
      _turn++;
      _say(const RegistrationEvent(RegistrationState.cleared));
      done.complete();
    });
    return done.future;
  });

  @override
  Future<void> updatePush(PushParams push) async {}

  // ------------------------------------------------------------ streams

  @override
  Stream<RegistrationEvent> get registration => _registration.stream;
  @override
  Stream<CallSnapshot> get calls => _calls.stream;
  @override
  Stream<AudioState> get audio => _audio.stream;
  @override
  Stream<double> get inputLevel => const Stream.empty();
  @override
  List<CallSnapshot> get activeCalls => List.unmodifiable(_heard.values);
  @override
  Future<Uint8List> exportLastCallLog() async => Uint8List(0);

  void dispose() {
    _disposed = true;
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
  }
}

/// Android: the account the engine keeps for 7 days.
class PhoneKept implements KeptSipAccount {
  PhoneKept(this.engine);
  final PhoneEngine engine;

  @override
  Future<DateTime?> issuedAt() => engine._down(() => engine.keptAt);

  @override
  Future<bool> register({PushParams? push}) => engine._down(() {
    final a = engine.kept;
    if (a == null) return false;
    if (!engine._started) throw const InvalidState('Engine not started');
    engine._register(a);
    return true;
  });

  @override
  Future<void> wipe() => engine._down(() {
    engine.kept = null;
    engine.keptAt = null;
  });
}
