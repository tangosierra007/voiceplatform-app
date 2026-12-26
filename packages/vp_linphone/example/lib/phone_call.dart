// Calls between an iPhone and the test bench (tool/sip_bench), with the real
// engine and CallKit. No sign-in server, no push, no number entry: it can only
// call the bench's echo number, and be rung by the bench. A person can use it,
// or the UI tests in ios/HandsetUITests, which find everything by its words.
//
// The bench user comes from a file copied to the phone when the app is
// installed, Documents/bench-user.json, in the form of the bench's users.json.
// Its first user is the one used. It is never in the repo.
//
// Swift must be a debug build (only that trusts the bench's certificate, from
// VP_TEST_CA_B64) and Dart a profile one (a debug one needs a debugger).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:vp_linphone/vp_linphone.dart';

/// The bench's echo number, the only one this app can call. The echo comes a
/// second later, so you can hear that it isn't your own voice in the room.
const echoNumber = '720';

/// Every number this app may call. Checked before each call.
const benchNumbers = {echoNumber};

/// The bench's own domain. An account for any other server is refused.
const benchDomain = 'bench.voiceplatform.test';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(_writeAddress());
  final events = _file('events.txt')..writeAsStringSync('');
  void note(String line) => events.writeAsStringSync(
    '${DateTime.now().toUtc().toIso8601String()} $line\n',
    mode: FileMode.append,
    flush: true,
  );
  AppLifecycleListener(onStateChange: (s) => note('app ${s.name}'));
  runApp(
    PhoneCallApp(
      engine: VpLinphoneEngine(),
      readUser: readBenchUser,
      askMicrophone: _askMicrophone,
      note: note,
      systemHolds: () async => await _native.invokeMapMethod<String, bool>('callKitHolds') ?? const {},
      askSystem: (what, calls) => _native.invokeMethod<void>('callKitRequest', {'what': what, 'calls': calls}),
      keepLog: (log) async {
        final name = 'call-log-${DateTime.now().millisecondsSinceEpoch}.gz';
        await _file(name).writeAsBytes(log);
        note('log $name');
      },
    ),
  );
}

/// An iPhone app's tmp and Documents are side by side.
File _file(String name) => File('${Directory.systemTemp.parent.path}/Documents/$name');

/// The phone's own Wi-Fi address, which the bench needs before it opens. It asks
/// nobody's permission, so the app can be opened once for this, without a user file.
Future<void> _writeAddress() async {
  final wifi = [
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
      if (i.name == 'en0') ...i.addresses.map((a) => a.address),
  ];
  await _file('wifi-address.txt').writeAsString(wifi.join('\n'));
}

const _native = MethodChannel('vp_linphone_example/native');

Future<bool> _askMicrophone() async => await _native.invokeMethod<bool>('askMicrophone') ?? false;

/// Null when the file hasn't been copied to the phone.
Future<SipAccount?> readBenchUser() async {
  final file = _file('bench-user.json');
  return file.existsSync() ? parseBenchUser(await file.readAsString()) : null;
}

SipAccount parseBenchUser(String json) {
  final bench = jsonDecode(json) as Map<String, dynamic>;
  if (bench['domain'] != benchDomain) throw const FormatException('Not an account of the test bench');
  final user = (bench['users'] as List<dynamic>).first as Map<String, dynamic>;
  return SipAccount(
    authUsername: user['authUsername'] as String,
    password: user['password'] as String,
    domain: bench['domain'] as String,
    outboundProxy: bench['outboundProxy'] as String,
    displayName: user['displayName'] as String,
    expiresSeconds: user['expiresSeconds'] as int,
    instanceId: user['instanceId'] as String,
  );
}

class PhoneCallApp extends StatefulWidget {
  const PhoneCallApp({
    super.key,
    required this.engine,
    required this.readUser,
    required this.askMicrophone,
    required this.keepLog,
    this.note,
    this.systemHolds,
    this.askSystem,
  });

  final CallEngine engine;
  final Future<SipAccount?> Function() readUser;
  final Future<bool> Function() askMicrophone;

  /// The engine's own log of a call that ended, scrubbed and compressed.
  final Future<void> Function(Uint8List log) keepLog;

  /// One line for each thing that happened. No number, name or account in it.
  final void Function(String line)? note;

  /// The calls iOS has, by id, and whether it has them on hold.
  final Future<Map<String, bool>> Function()? systemHolds;

  /// Has iOS do what a button on Apple's call screen does (CallKitActions.swift).
  final Future<void> Function(String what, List<String> calls)? askSystem;

  @override
  State<PhoneCallApp> createState() => _PhoneCallAppState();
}

class _PhoneCallAppState extends State<PhoneCallApp> {
  final List<StreamSubscription<Object?>> _subs = [];
  String _state = 'Starting';
  bool _ready = false;
  AudioRoute _route = AudioRoute.earpiece;

  /// The calls that are up, and the order they came in: 1 for the first since
  /// the app was opened.
  final Map<String, CallSnapshot> _calls = {};
  final List<String> _seen = [];

  /// What iOS thinks, looked at while a call is up: it tells the app nothing.
  Map<String, bool> _inSystem = const {};
  Timer? _looking;

  /// The one the buttons act on: the one you can hear, then one that rings, then
  /// one on hold.
  CallSnapshot? get _current {
    int rank(CallSnapshot c) => switch (c.state) {
      CallState.incoming => 1,
      CallState.heldByMe => 2,
      _ => 0,
    };
    final up = [for (final id in _seen) ?_calls[id]]..sort((a, b) => rank(a).compareTo(rank(b)));
    return up.firstOrNull;
  }

  /// The other call, when it is on hold and there is one to swap with.
  CallSnapshot? get _held {
    final current = _current;
    return _calls.values.where((c) => c.id != current?.id && c.state == CallState.heldByMe).firstOrNull;
  }

  String _describe(CallSnapshot c) =>
      '${_seen.indexOf(c.id) + 1}:${c.direction.name}:${c.state.name}:${c.muted ? 'muted' : 'open'}:'
      '${switch (_inSystem[c.id]) {
        null => 'ios-none',
        true => 'ios-held',
        false => 'ios-live',
      }}';

  /// For the UI tests, which read it as one line. Facts.swift has the same form.
  String get _facts => [
    'facts',
    'ready=${_ready ? 'yes' : 'no'}',
    'route=${_route.name}',
    'calls=${_calls.length}',
    for (final id in _seen)
      if (_calls[id] case final c?) _describe(c),
  ].join(' ');

  @override
  void initState() {
    super.initState();
    _subs
      ..add(widget.engine.registration.listen(_registration))
      ..add(widget.engine.calls.listen(_call))
      ..add(widget.engine.audio.listen(_audio));
    unawaited(_start());
  }

  @override
  void dispose() {
    _looking?.cancel();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    super.dispose();
  }

  Future<void> _look() async {
    try {
      final now = await widget.systemHolds!();
      if (mounted && !mapEquals(now, _inSystem)) setState(() => _inSystem = now);
    } catch (e) {
      debugPrint("iOS's calls can't be read (${e.runtimeType})");
    }
  }

  void _audio(AudioState a) {
    if (!mounted) return;
    if (a.route != _route) widget.note?.call('route ${a.route.name}');
    setState(() => _route = a.route);
  }

  void _show(String state) {
    if (mounted) setState(() => _state = state);
  }

  /// The microphone first, so its question never lands on top of the local
  /// network one, which registering brings up.
  Future<void> _start() async {
    try {
      final user = await widget.readUser();
      if (user == null) return _show('No bench user on this phone');
      if (!await widget.askMicrophone()) return _show('The microphone is off: turn it on in Settings');
      await widget.engine.start();
      await widget.engine.register(user);
    } catch (e) {
      // The type only: an error could quote the user file.
      _show('Could not start (${e.runtimeType})');
    }
  }

  void _registration(RegistrationEvent e) {
    widget.note?.call('registration ${e.state.name}');
    if (!mounted) return;
    setState(() {
      _ready = e.state == RegistrationState.ok;
      if (_calls.isNotEmpty) return;
      _state = switch (e.state) {
        RegistrationState.ok => 'Ready',
        RegistrationState.failed => 'Not connected to the bench (${e.failure?.name ?? 'unknown'})',
        RegistrationState.none || RegistrationState.cleared => 'Not connected to the bench',
        RegistrationState.progress => 'Connecting to the bench',
      };
    });
  }

  void _call(CallSnapshot c) {
    if (!_seen.contains(c.id)) _seen.add(c.id);
    widget.note?.call('call ${_describe(c)}${c.endReason == null ? '' : ':${c.endReason!.name}'}');
    if (!mounted) return;
    setState(() {
      final ended = c.state == CallState.ended;
      ended ? _calls.remove(c.id) : _calls[c.id] = c;
      _state = ended
          ? 'Call ended (${c.endReason?.name ?? 'unknown'})'
          : 'Call ${c.state.name}${c.encrypted ? ', encrypted' : ''}';
    });
    if (_calls.isEmpty) {
      _looking?.cancel();
      _looking = null;
    } else if (widget.systemHolds != null) {
      _looking ??= Timer.periodic(const Duration(milliseconds: 300), (_) => unawaited(_look()));
    }
    if (c.state == CallState.ended) unawaited(_keepLog());
  }

  Future<void> _keepLog() async {
    try {
      await widget.keepLog(await widget.engine.exportLastCallLog());
    } catch (e) {
      debugPrint('no call log (${e.runtimeType})');
    }
  }

  /// What a button does. Its error is shown by type or code only.
  Future<void> _do(String what, Future<void> Function() action) async {
    widget.note?.call('pressed $what');
    try {
      await action();
    } catch (e) {
      final failed = '$what failed (${e is PlatformException ? e.code : e.runtimeType})';
      widget.note?.call(failed);
      _show(failed);
    }
  }

  void _switchSpeaker() => unawaited(
    _do(
      'Speaker',
      () => widget.engine.setAudioRoute(_route == AudioRoute.speaker ? AudioRoute.earpiece : AudioRoute.speaker),
    ),
  );

  void _dial(String number) => unawaited(
    _do('Call', () async {
      // The engine refuses emergency numbers by the shared rule; so does this,
      // and then anything that isn't one of the bench's.
      if (isEmergencyNumber(number)) throw const EmergencyNumberUseDialler();
      if (!benchNumbers.contains(number)) throw const InvalidState('Not a number of the test bench');
      await widget.engine.call(number);
    }),
  );

  void _hangUp(CallSnapshot c) => unawaited(_do('Hang up', () => widget.engine.hangup(c.id)));

  void _mute(CallSnapshot c) => unawaited(_do('Mute', () => widget.engine.setMuted(!c.muted)));

  void _hold(CallSnapshot c) => unawaited(
    _do('Hold', () => c.state == CallState.heldByMe ? widget.engine.resume(c.id) : widget.engine.hold(c.id)),
  );

  /// As the app's own call screen does it.
  void _swap(CallSnapshot current, CallSnapshot held) => unawaited(
    _do('Swap', () async {
      if (current.state == CallState.connected) await widget.engine.hold(current.id);
      await widget.engine.resume(held.id);
    }),
  );

  /// The same through iOS, as if pressed on Apple's call screen.
  Widget _system(String what, List<CallSnapshot>? calls) => OutlinedButton(
    onPressed: calls == null || widget.askSystem == null
        ? null
        : () => unawaited(_do('iOS $what', () => widget.askSystem!(what, [for (final c in calls) c.id]))),
    child: Text('iOS $what'),
  );

  @override
  Widget build(BuildContext context) {
    final call = _current;
    final held = _held;
    final talking = switch (call?.state) {
      CallState.connected || CallState.heldByMe || CallState.heldByRemote => true,
      _ => false,
    };
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_state, textAlign: TextAlign.center, style: const TextStyle(fontSize: 22)),
              const SizedBox(height: 40),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(220, 72)),
                onPressed: call != null ? () => _hangUp(call) : (_ready ? () => _dial(echoNumber) : null),
                child: Text(call == null ? 'Call $echoNumber' : 'Hang up', style: const TextStyle(fontSize: 22)),
              ),
              const SizedBox(height: 24),
              OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size(220, 56)),
                onPressed: call == null ? null : _switchSpeaker,
                child: Text('Sound: ${_route.name}', style: const TextStyle(fontSize: 18)),
              ),
              const SizedBox(height: 24),
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 12,
                children: [
                  OutlinedButton(
                    onPressed: talking ? () => _mute(call!) : null,
                    child: Text(call?.muted ?? false ? 'Unmute' : 'Mute'),
                  ),
                  OutlinedButton(
                    onPressed: talking ? () => _hold(call!) : null,
                    child: Text(call?.state == CallState.heldByMe ? 'Resume' : 'Hold'),
                  ),
                  OutlinedButton(
                    onPressed: call != null && held != null ? () => _swap(call, held) : null,
                    child: const Text('Swap'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  _system(call?.muted ?? false ? 'unmute' : 'mute', talking ? [call!] : null),
                  _system(call?.state == CallState.heldByMe ? 'resume' : 'hold', talking ? [call!] : null),
                  _system('swap', call?.state == CallState.connected && held != null ? [call!, held] : null),
                  _system('end', call == null ? null : [call]),
                ],
              ),
              const SizedBox(height: 24),
              Text(_facts, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11)),
            ],
          ),
        ),
      ),
    );
  }
}
