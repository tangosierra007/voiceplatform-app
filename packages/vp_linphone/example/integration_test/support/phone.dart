import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vp_linphone/vp_linphone.dart';

import 'bench.dart';

/// liblinphone's own counters for one live call (EngineAccess.swift).
final class NativeCall {
  NativeCall(Map<Object?, Object?> m)
    : sent = m['sent']! as int,
      received = m['received']! as int,
      playVolume = m['playVolume']! as double,
      codec = '${m['codec']! as String}/${m['clockRate']! as int}'.toLowerCase(),
      srtp = m['srtp']! as bool;

  /// RTP packets.
  final int sent;
  final int received;

  /// What the speaker is given, in dBm0: about -120 for silence.
  final double playVolume;
  final String codec;
  final bool srtp;
}

/// The real engine, and everything it has said, for tests to wait on.
final class TestPhone {
  TestPhone(this.bench) {
    engine.registration.listen((e) {
      registrations.add(e);
      _note('registration ${e.state.name} ${e.failure?.name ?? ''} ${e.sipCode ?? ''}');
    });
    engine.calls.listen((c) {
      (history[c.id] ??= []).add(c);
      _note('${c.id} ${c.state.name} ${c.endReason?.name ?? ''}${c.encrypted ? ' encrypted' : ''}');
    });
    engine.callQuality.listen(quality.add);
  }

  final Bench bench;
  final VpLinphoneEngine engine = VpLinphoneEngine();
  final List<RegistrationEvent> registrations = [];
  final Map<String, List<CallSnapshot>> history = {};
  final List<VpCallQuality> quality = [];
  final List<String> _log = [];
  static const _native = MethodChannel('vp_linphone_example/native');

  void _note(String line) {
    _log.add('${DateTime.now().toIso8601String().substring(11, 23)} $line');
    if (_log.length > 40) _log.removeAt(0);
  }

  Future<Map<String, Object?>> facts() async => (await _native.invokeMapMethod<String, Object?>('facts'))!;

  Future<List<NativeCall>> nativeCalls() async => [
    for (final m in (await _native.invokeListMethod<Map<Object?, Object?>>('calls'))!) NativeCall(m),
  ];

  /// Waits for [probe] to give something. A failure says what was awaited and
  /// what the engine had said last.
  Future<T> until<T extends Object>(
    String what,
    FutureOr<T?> Function() probe, {
    Duration within = const Duration(seconds: 10),
  }) async {
    final clock = Stopwatch()..start();
    while (true) {
      final got = await probe();
      if (got != null) return got;
      if (clock.elapsed > within) {
        // Before the next test clears it.
        final saw = await bench.summary();
        fail(
          'No $what within ${within.inSeconds} s. The engine said:\n${_log.join('\n')}\n'
          'The bench saw (its times are UTC):\n$saw',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }

  Future<void> untilTrue(
    String what,
    FutureOr<bool> Function() probe, {
    Duration within = const Duration(seconds: 10),
  }) => until<bool>(what, () async => await probe() ? true : null, within: within);

  // ---- registration

  Future<RegistrationEvent> register(SipAccount account, {RegistrationState until = RegistrationState.ok}) async {
    await engine.start();
    final from = registrations.length;
    await engine.register(account);
    final event = await nextRegistration(until, from: from);
    // Only now: a new device id makes the engine start its Core again.
    if (await _native.invokeMethod<bool>('toneForMicrophone') ?? false) _note('a tone is sent, not the microphone');
    return event;
  }

  Future<RegistrationEvent> nextRegistration(
    RegistrationState state, {
    required int from,
    Duration within = const Duration(seconds: 15),
  }) => until(
    'registration ${state.name}',
    () => registrations.skip(from).where((e) => e.state == state).firstOrNull,
    within: within,
  );

  // ---- calls

  CallSnapshot? latest(String id) => history[id]?.lastOrNull;

  Future<CallSnapshot> state(String id, CallState state, {Duration within = const Duration(seconds: 10)}) =>
      until('${state.name} for $id', () {
        final now = latest(id);
        return now?.state == state ? now : null;
      }, within: within);

  Future<CallSnapshot> ended(String id, EndReason reason, {Duration within = const Duration(seconds: 10)}) async {
    final s = await state(id, CallState.ended, within: within);
    expect(s.endReason, reason, reason: _log.join('\n'));
    return s;
  }

  /// Dials [number] and waits for it to be answered, with SRTP running.
  Future<String> connect(String number, {String? callerId}) async {
    final id = await engine.call(number, callerId: callerId);
    await state(id, CallState.connected);
    await encrypted(id);
    return id;
  }

  Future<void> encrypted(String id) => untilTrue('encrypted audio for $id', () => latest(id)?.encrypted ?? false);

  /// The next incoming call the engine reports, from [script].
  Future<String> rung(Incoming script) async {
    final before = history.keys.toSet();
    await bench.ring(script);
    return until(
      'incoming call',
      () => history.entries
          .where((e) => !before.contains(e.key) && e.value.first.direction == CallDirection.incoming)
          .firstOrNull
          ?.key,
    );
  }

  /// Every live call has had sound both ways. The first packets wait for the audio
  /// session, and the far end's for its own side: the bench answers a call first
  /// and then joins it to the echo or tone.
  Future<void> audioRuns({int calls = 1}) => untilTrue('audio on $calls call(s)', () async {
    final now = await nativeCalls();
    return now.length == calls && now.every((c) => c.sent > 10 && c.received > 10);
  });

  /// Audio really flows on every live call, both ways: liblinphone's counters go
  /// up by about 50 packets a second, and the bench says it could decrypt ours.
  /// Not [bothWays] when the far end has reason to be silent.
  Future<void> audioFlows({int calls = 1, Duration during = const Duration(seconds: 2), bool bothWays = true}) async {
    await audioRuns(calls: calls);
    final before = await nativeCalls();
    await Future<void>.delayed(during);
    final after = await nativeCalls();
    expect(after, hasLength(calls));
    final least = during.inMilliseconds ~/ 20 ~/ 2;
    for (var i = 0; i < calls; i++) {
      expect(after[i].srtp, isTrue, reason: 'liblinphone says SRTP');
      expect(after[i].sent - before[i].sent, greaterThan(least), reason: 'packets sent');
      if (bothWays) expect(after[i].received - before[i].received, greaterThan(least), reason: 'packets received');
    }
  }

  /// Between tests: no call left, on either side.
  Future<void> hangUpAll() async {
    for (final c in engine.activeCalls) {
      try {
        await engine.hangup(c.id);
      } on CallEngineError {
        // Ended by itself just now.
      }
    }
    await untilTrue('end of every call', () => engine.activeCalls.isEmpty);
    await untilTrue('release of every call', () async => (await nativeCalls()).isEmpty);
  }
}

/// A suite against the bench. [body] gets a phone that is registered before
/// each test unless [registered] is false. The bench's trace and facts start
/// empty in every test.
void benchSuite(void Function(TestPhone Function() phone) body, {bool registered = true}) {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late TestPhone phone;

  setUpAll(() async {
    phone = TestPhone(await Bench.connect());
    final facts = await phone.facts();
    if (facts['microphone'] != true) {
      fail(
        'This app may not use the microphone. tool/ios/call_tests.sh allows it in the simulator; on a phone, allow it once.',
      );
    }
    if (facts['coreFound'] != true) fail('The engine has changed inside: update EngineAccess.core');
  });

  setUp(() async {
    if (registered && phone.registrations.lastOrNull?.state != RegistrationState.ok) {
      await phone.register(phone.bench.account());
    }
    await phone.bench.reset();
  });

  tearDown(() => phone.hangUpAll());

  tearDownAll(() async {
    await phone.engine.unregister();
    await phone.engine.stop();
  });

  body(() => phone);
}

/// One test against the bench. A stuck call must not hang the run. [first]: in
/// the short set that `call_tests.sh --first` runs.
void benchTest(String name, Future<void> Function() body, {int seconds = 60, bool first = false}) => test(
  name,
  body,
  timeout: Timeout(Duration(seconds: seconds)),
  tags: first ? 'first' : null,
);

/// Something the simulator can't show. It is listed in the results as left for a
/// phone, never as passed. [why] names the item in docs/mobile-ios-handset-tests.md.
void phoneOnly(String name, String why) => test(name, () {}, skip: 'PHONE: $why');
