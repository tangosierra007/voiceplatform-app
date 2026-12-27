import 'dart:async';
import 'dart:convert';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'call_diagnostics.dart';
import 'incoming_headers.dart';
import 'messages.g.dart';
import 'platform_types.dart';
import 'push_channel.dart';

/// Maps liblinphone's record volume (dBm0) to the 0..1 waveform level:
/// -60 dBm0 and below is 0, 0 dBm0 is 1, linear in between.
double levelFromDbm0(double dbm0) {
  if (dbm0.isNaN) return 0;
  return ((dbm0 + 60) / 60).clamp(0.0, 1.0);
}

/// [CallEngine] on liblinphone (Android): one Core in a foreground service,
/// reached through the Pigeon channel in `messages.g.dart`.
///
/// Credentials are write-only: [register] passes the password to the
/// platform side once and keeps no reference to it.
final class VpLinphoneEngine implements CallEngine {
  /// [voicemailUser] is the user part "To voicemail" redirects to (302 to
  /// `sip:<voicemailUser>@<domain>`); `*97` until the platform supplies the
  /// target.
  VpLinphoneEngine({VpLinphoneHostApi? hostApi, BinaryMessenger? binaryMessenger, this.voicemailUser = '*97'})
    : _host = hostApi ?? VpLinphoneHostApi(binaryMessenger: binaryMessenger) {
    _events = _Events(this);
    VpLinphoneEventsApi.setUp(_events, binaryMessenger: binaryMessenger);
    // A push may have woken the engine before Flutter ran: catch up.
    unawaited(_host.syncState().catchError((Object _) {}));
  }

  final VpLinphoneHostApi _host;

  /// The voicemail target's user part, for example `*97`.
  final String voicemailUser;
  late final _Events _events;

  final _registration = StreamController<RegistrationEvent>.broadcast();
  final _calls = StreamController<CallSnapshot>.broadcast();
  final _audio = StreamController<AudioState>.broadcast();
  final _level = StreamController<double>.broadcast();
  final _pushes = StreamController<VpPushMessage>.broadcast();
  final _ui = StreamController<VpUiRequest>.broadcast();
  final _fsiDenied = StreamController<String>.broadcast();
  final _quality = StreamController<VpCallQuality>.broadcast();
  final Map<String, CallSnapshot> _active = {};

  /// The receiving end of the Kotlin events, for tests that play the platform.
  @visibleForTesting
  VpLinphoneEventsApi get events => _events;

  // ------------------------------------------------------------ lifecycle

  @override
  Future<void> start() => _guard(_host.start);

  @override
  Future<void> stop() => _guard(_host.stop);

  // ------------------------------------------------------------ registration

  @override
  Future<void> register(SipAccount account) => _guard(
    () => _host.register(
      account.authUsername,
      account.password,
      account.domain,
      account.outboundProxy,
      account.displayName,
      account.expiresSeconds,
      account.instanceId,
      account.push?.provider,
      account.push?.prid,
      account.push?.param,
    ),
  );

  @override
  Future<void> unregister() => _guard(_host.unregister);

  @override
  Future<void> updatePush(PushParams push) => _guard(() => _host.updatePush(push.provider, push.prid, push.param));

  @override
  Stream<RegistrationEvent> get registration => _registration.stream;

  // ------------------------------------------------------------ calls

  /// An emergency number ([isEmergencyNumber], the contract's one rule) throws
  /// [EmergencyNumberUseDialler] before anything else: no registration,
  /// microphone or engine check, and nothing is sent to the platform side, so
  /// no INVITE. The UI opens the phone's dialler (decision 139 as amended).
  @override
  Future<String> call(String number, {String? callerId}) {
    if (isEmergencyNumber(number)) return Future.error(const EmergencyNumberUseDialler());
    return _guard(() async {
      final id = await _host.call(number, callerId);
      await _whenSent(id);
      return id;
    });
  }

  @override
  Future<void> answer(String callId) => _guard(() => _host.answer(callId), callId: callId);

  @override
  Future<void> decline(String callId) => _guard(() => _host.decline(callId), callId: callId);

  @override
  Future<void> toVoicemail(String callId) => _guard(() => _host.toVoicemail(callId, voicemailUser), callId: callId);

  @override
  Future<void> hangup(String callId) => _guard(() => _host.hangup(callId), callId: callId);

  @override
  Future<void> hold(String callId) => _guard(() => _host.hold(callId), callId: callId);

  @override
  Future<void> resume(String callId) => _guard(() => _host.resume(callId), callId: callId);

  @override
  Future<void> setMuted(bool muted) => _guard(() => _host.setMuted(muted));

  @override
  Future<void> sendDtmf(String callId, String digits) => _guard(() => _host.sendDtmf(callId, digits), callId: callId);

  /// A transfer to an emergency number is refused like a call to one: the app
  /// never sets one up.
  @override
  Future<void> transferBlind(String callId, String target) {
    if (isEmergencyNumber(target)) return Future.error(const EmergencyNumberUseDialler());
    return _guard(() => _host.transferBlind(callId, target), callId: callId);
  }

  @override
  Future<void> transferAttended(String callId, String consultCallId) =>
      _guard(() => _host.transferAttended(callId, consultCallId), callId: callId);

  @override
  Future<void> merge(String callIdA, String callIdB) => _guard(() => _host.merge(callIdA, callIdB), callId: callIdA);

  @override
  Future<void> setAudioRoute(AudioRoute route) => _guard(() => _host.setAudioRoute(AudioRouteMsg.values[route.index]));

  @override
  Stream<AudioState> get audio => _audio.stream;

  @override
  Stream<CallSnapshot> get calls => _calls.stream;

  @override
  List<CallSnapshot> get activeCalls => List.unmodifiable(_active.values);

  @override
  Stream<double> get inputLevel => _level.stream;

  /// The last call's log, gzipped, at most 2 MB (oldest lines cut first, with
  /// a marker). Scrubbed as written, again on the platform side, and again
  /// here; empty when no call has been logged. See [CallDiagnostics].
  @override
  Future<Uint8List> exportLastCallLog() async {
    final bytes = await _guard(_host.exportLastCallLog);
    if (bytes.isEmpty) return Uint8List(0);
    final text = utf8.decode(bytes, allowMalformed: true);
    return scrubAndPackCallLog(text);
  }

  // ------------------------------------------------------------ plumbing

  Future<T> _guard<T>(Future<T> Function() body, {String? callId}) async {
    try {
      return await body();
    } on PlatformException catch (e) {
      throw _error(e, callId);
    }
  }

  static CallEngineError _error(PlatformException e, String? callId) => switch (e.code) {
    'emergency_use_dialler' => const EmergencyNumberUseDialler(),
    'not_registered' => const NotRegistered(),
    'microphone_denied' => const MicrophoneDenied(),
    'no_such_call' => NoSuchCall(callId ?? '?'),
    _ => InvalidState(e.message ?? e.code),
  };

  void _onRegistration(RegistrationMsg m) {
    _registration.add(
      RegistrationEvent(
        RegistrationState.values[m.state.index],
        failure: m.failure == null ? null : RegistrationFailure.values[m.failure!.index],
        sipCode: m.sipCode,
      ),
    );
  }

  void _onCall(CallMsg m) {
    final s = CallSnapshot(
      id: m.id,
      direction: m.incoming ? CallDirection.incoming : CallDirection.outgoing,
      state: CallState.values[m.state.index],
      remoteNumber: m.remoteNumber,
      remoteName: m.remoteName,
      startedAt: _time(m.startedAtMs),
      connectedAt: _time(m.connectedAtMs),
      muted: m.muted,
      encrypted: m.encrypted,
      hdAudio: m.hdAudio,
      incoming: m.incoming
          ? IncomingHeaders.parse(
              called: m.headerCalled,
              alsoRinging: m.headerAlsoRinging,
              repeat: m.headerRepeat,
              lastAnswered: m.headerLastAnswered,
            )
          : null,
      endReason: m.endReason == null ? null : EndReason.values[m.endReason!.index],
      callerApplied: m.incoming ? null : parseCallerApplied(m.headerCallerApplied),
      merged: m.merged,
    );
    if (s.state == CallState.ended) {
      _active.remove(s.id);
    } else {
      _active[s.id] = s;
    }
    _calls.add(s);
  }

  void _onAudio(AudioMsg m) {
    _audio.add(
      AudioState(
        route: AudioRoute.values[m.route.index],
        available: {for (final r in m.available) AudioRoute.values[r.index]},
      ),
    );
  }

  void _onInputLevel(double dbm0) => _level.add(levelFromDbm0(dbm0));

  void _onPush(PushMsg m) {
    final p = _pushFrom(m);
    if (p != null) _pushes.add(p);
  }

  /// Live when something listens; otherwise kept for [takeUiRequest], so a
  /// request that arrives before the app's screens subscribe (a cold start
  /// from the full-screen intent) is not lost.
  void _onUiRequest(UiRequestMsg m) {
    final r = _uiFrom(m);
    final tap = _isTap(r);
    if (_ui.hasListener) {
      if (tap) {
        _heldTap = null;
      } else {
        _held = null;
      }
      _ui.add(r);
    } else if (tap) {
      _heldTap = r;
    } else {
      _held = r;
    }
  }

  /// A call's request and a tapped notice are kept apart: neither may take the
  /// other's place.
  VpUiRequest? _held;
  VpUiRequest? _heldTap;

  static bool _isTap(VpUiRequest r) =>
      r.kind == VpUiRequestKind.showVoicemail || r.kind == VpUiRequestKind.showMessages;

  static VpPushMessage? _pushFrom(PushMsg m) {
    final type = switch (m.type) {
      PushTypeMsg.voicemail => VpPushType.voicemail,
      PushTypeMsg.message => VpPushType.message,
      PushTypeMsg.signedOut => VpPushType.signedOut,
      PushTypeMsg.config => VpPushType.config,
      PushTypeMsg.incomingCall || PushTypeMsg.callCancelled => null,
    };
    if (type == null) return null;
    return VpPushMessage(type, m.pushId, sentAt: m.sentAt == null ? null : DateTime.tryParse(m.sentAt!)?.toUtc());
  }

  static VpUiRequest _uiFrom(UiRequestMsg m) => VpUiRequest(switch (m.kind) {
    UiRequestKindMsg.showIncoming => VpUiRequestKind.showIncoming,
    UiRequestKindMsg.showCall => VpUiRequestKind.showCall,
    UiRequestKindMsg.showVoicemail => VpUiRequestKind.showVoicemail,
    UiRequestKindMsg.showMessages => VpUiRequestKind.showMessages,
  }, m.callId);

  // ------------------------------------------------------------ iPhone extras

  /// `MicrophoneChannel` in Swift, which the Pigeon API that Android shares has
  /// no part in.
  static const _iphone = MethodChannel('voiceplatform/microphone');

  /// iPhone: CallKit must accept a call before it goes out, and iOS can refuse.
  /// Until then the call shows as dialling. Then [call] throws like any other
  /// call that didn't start, with the same codes, also when the phone didn't
  /// register in time. Hung up while it waits, it isn't an error.
  Future<void> _whenSent(String callId) async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    try {
      await _iphone.invokeMethod<void>('whenSent', callId);
    } on MissingPluginException {
      // Tests with no iPhone behind them.
    }
  }

  /// The app must be updated: the calls that are up may finish, and new ones are
  /// refused by the engine itself, a call from a contact's card or a car too.
  /// [register] turns it off again. Nothing happens on Android, which has no
  /// such call yet: there the app declines a new call once it hears of it.
  Future<void> refuseNewCalls(bool on) async {
    try {
      await _iphone.invokeMethod<void>('refuseNewCalls', on);
    } on MissingPluginException {
      // Android.
    } on PlatformException {
      // As if it weren't there.
    }
  }

  /// Whether iOS has a call that isn't one of ours, on hold or not. False on
  /// Android, which tells no app without a permission this one doesn't ask for.
  Future<bool> hasOtherCall() async {
    try {
      return await _iphone.invokeMethod<bool>('hasOtherCall') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      // Not known: as if there were one, so nothing goes on by itself.
      return true;
    }
  }

  /// A hold, resume, transfer or merge that the engine had accepted and that then
  /// failed: the far end refused it, or didn't answer in 10 seconds. The call's
  /// state is right already. iPhone only.
  Stream<VpCommandFailure> get commandFailures => _failures.stream;

  late final _failures = StreamController<VpCommandFailure>.broadcast(
    onListen: () => PushChannel.listen(_iphone, 'onCommandFailed', _onCommandFailed),
    onCancel: () => PushChannel.stop(_iphone, 'onCommandFailed', _onCommandFailed),
  );

  void _onCommandFailed(Object? m) {
    if (m is! Map) return;
    final (id, command) = (m['callId'], VpCommand.values.asNameMap()[m['command']]);
    final reason = m['reason'];
    if (id is String && command != null) {
      _failures.add(VpCommandFailure(id, command, reason: reason is String ? reason : null));
    }
  }

  /// A push has put a call on the screen that isn't in [calls] yet: the user can
  /// answer it before the platform sends it. Whatever records must stop now.
  /// iPhone only.
  Stream<void> get callsComing => _coming.stream;

  late final _coming = StreamController<void>.broadcast(
    onListen: () => PushChannel.listen(_push, 'onCallComing', _onCallComing),
    onCancel: () => PushChannel.stop(_push, 'onCallComing', _onCallComing),
  );
  static const _push = MethodChannel(PushChannel.name);

  void _onCallComing(Object? _) => _coming.add(null);

  // ------------------------------------------------------------ Android extras (WS4)

  /// Audio quality of each connected call every 2 s (MOS hooks for v1.x;
  /// optional, nothing sends it).
  Stream<VpCallQuality> get callQuality => _quality.stream;

  /// Pushes for the app (`voicemail`, `message`, `signed_out`, `config`) while it runs.
  Stream<VpPushMessage> get pushMessages => _pushes.stream;

  /// Pushes that arrived while the app was not running, oldest first; once.
  Future<List<VpPushMessage>> takePendingPushes() async => [
    for (final m in await _guard(_host.takePendingPushes)) ?_pushFrom(m),
  ];

  /// Screen requests from the incoming-call notification (the route hook for
  /// AppIncoming and AppInCall) and, on an iPhone, from a tapped notice.
  Stream<VpUiRequest> get uiRequests => _ui.stream;

  /// The request the app was launched with (a cold start from the
  /// notification), once; null when there is none.
  ///
  /// On an iPhone a call and a tapped notice can both be waiting. The call is the
  /// answer, and the tap follows on [uiRequests], so its tab opens after the
  /// call.
  Future<VpUiRequest?> takeUiRequest() async {
    var call = _held;
    var tap = _heldTap;
    _held = _heldTap = null;
    // An iPhone may still have the other of the two.
    if (call == null || defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        final m = await _guard(_host.takeUiRequest);
        final asked = m == null ? null : _uiFrom(m);
        if (asked != null && _isTap(asked)) {
          tap = asked;
        } else {
          call ??= asked;
        }
      } on CallEngineError {
        if (call == null && tap == null) rethrow;
      }
    }
    // Once the caller has dealt with the call.
    if (call != null && tap != null) Timer.run(() => _ui.add(tap!));
    return call ?? tap;
  }

  /// Call ids shown as a heads-up notification because Android 14+ refused
  /// the full-screen intent; the app can explain and offer the setting.
  Stream<String> get fullScreenIntentDenied => _fsiDenied.stream;

  Future<bool> canUseFullScreenIntent() => _guard(_host.canUseFullScreenIntent);
  Future<void> openFullScreenIntentSettings() => _guard(_host.openFullScreenIntentSettings);

  /// The lock screen is up (shown, or covered by the call screen): a system
  /// dialog such as a permission prompt would open behind it (FU69).
  Future<bool> isKeyguardLocked() => _guard(_host.isKeyguardLocked);

  /// The last call ended with its screen showing: back to the app or lock
  /// screen that was in front when it rang, if it was opened from its
  /// notification (B989). True if the app went to the back.
  Future<bool> moveToBackAfterCall() => _guard(_host.moveToBackAfterCall);

  Future<VpBatteryStatus> batteryStatus() async {
    final b = await _guard(_host.batteryStatus);
    return VpBatteryStatus(
      ignoringOptimizations: b.ignoringOptimizations,
      lateWakesLastWeek: b.lateWakesLastWeek,
      manufacturer: b.manufacturer,
    );
  }

  /// Android's battery optimisation list (no permission, no exemption request).
  Future<void> openBatteryOptimizationSettings() => _guard(_host.openBatteryOptimizationSettings);

  /// True when the background registration (after a restart or an update)
  /// put a new FCM token in the SIP contact that the API hasn't been sent.
  Future<bool> pushTokenUnsent() => _guard(_host.pushTokenUnsent);

  /// The token reached the API (`PUT /devices/me/push-token`).
  Future<void> markPushTokenSent() => _guard(_host.markPushTokenSent);

  /// When the account the native side keeps was issued (the last
  /// [register]); null when none is kept. The password never comes back
  /// (APP4, Q356-1).
  Future<DateTime?> keptAccountIssuedAt() async => _time(await _guard(_host.keptAccountIssuedAt));

  /// Registers with the kept account, the password staying native, with
  /// [push] replacing the kept params when given. False when none is kept.
  Future<bool> registerKept({PushParams? push}) =>
      _guard(() => _host.registerKept(push?.provider, push?.prid, push?.param));

  /// Deletes the kept account from the phone (the sign-out wipe).
  Future<void> forgetKeptAccount() => _guard(_host.forgetKeptAccount);

  /// iPhone: how many lines the user has. With more than one, the system's call
  /// screen says which was called. Kept until the sign-out.
  Future<void> userHasLines(int count) => PushChannel.tellLines(count);

  /// iPhone: a push has put a call on the screen, though its INVITE may not be here
  /// yet, so that [activeCalls] doesn't have it.
  Future<bool> hasPushedCall() => PushChannel.hasPushedCall();

  /// iPhone: whether iOS has the app in the background. False on Android.
  Future<bool> inBackground() => PushChannel.inBackground();

  /// iPhone: registers with the account kept for pushes, if it is [deviceId]'s.
  /// False when it isn't there or may not be tried. Android has [registerKept].
  Future<bool> registerStored(String deviceId) => PushChannel.registerStored(deviceId);

  /// iPhone: one of the app's own lines, among the engine's in the call log.
  static Future<void> addToCallLog(String line, {required bool signingIn}) =>
      PushChannel.addToCallLog(line, signingIn: signingIn);

  static DateTime? _time(int? ms) => ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
}

final class _Events implements VpLinphoneEventsApi {
  _Events(this._engine);
  final VpLinphoneEngine _engine;

  @override
  void onRegistration(RegistrationMsg event) => _engine._onRegistration(event);

  @override
  void onCall(CallMsg call) => _engine._onCall(call);

  @override
  void onAudio(AudioMsg audio) => _engine._onAudio(audio);

  @override
  void onInputLevel(double dbm0) => _engine._onInputLevel(dbm0);

  @override
  void onPush(PushMsg push) => _engine._onPush(push);

  @override
  void onUiRequest(UiRequestMsg request) => _engine._onUiRequest(request);

  @override
  void onFullScreenIntentDenied(String callId) => _engine._fsiDenied.add(callId);

  @override
  void onCallQuality(QualityMsg quality) => _engine._quality.add(
    VpCallQuality(
      callId: quality.callId,
      quality: quality.quality,
      jitterMs: quality.jitterMs,
      localLossPercent: quality.localLossPercent,
      remoteLossPercent: quality.remoteLossPercent,
      roundTripMs: quality.roundTripMs,
    ),
  );
}
