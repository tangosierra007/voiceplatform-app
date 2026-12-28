import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'engine.dart';
import 'push_channel.dart';

enum VpPushProvider { fcm, apns }

/// Apple's two push services: a build run from Xcode gets sandbox tokens,
/// TestFlight and the App Store production ones. Each refuses the other's.
enum VpPushEnvironment { sandbox, production }

/// An iPhone has two tokens: PushKit's for calls, the ordinary one for
/// everything else (voicemail, messages, sign-out, config).
enum VpPushKind { voip, alert }

/// Either of an iPhone's tokens as the contract takes it: 64 to 200 hex
/// characters. The native side gives lower case. Any other is treated as none:
/// the API would refuse it, and so might the SIP edge, which would leave the
/// phone without calls.
bool isApnsToken(Object? token) => token is String && RegExp(r'^[0-9a-f]{64,200}$').hasMatch(token);

/// One push token as the platform needs to know it
/// (`PUT /devices/me/push-token`). [environment] and [kind] are APNs only.
@immutable
final class VpPushToken {
  const VpPushToken({required this.provider, required this.token, this.environment, this.kind});
  final VpPushProvider provider;
  final String token;
  final VpPushEnvironment? environment;
  final VpPushKind? kind;

  /// Never the token itself.
  @override
  String toString() => 'VpPushToken(${provider.name}, ${environment?.name}, ${kind?.name})';
}

/// Where the push token comes from (FCM, or PushKit on iPhone); faked in tests.
abstract interface class PushTokenSource {
  /// Null when push is unavailable (no Firebase config, no Play services, or
  /// PushKit hasn't given one yet).
  Future<String?> currentToken();
  Stream<String> get tokenRefresh;
}

/// firebase_messaging, for the token only: data messages are received
/// natively by the plugin (`PushReceiver`), so an incoming call never waits
/// for Flutter to start.
final class FirebasePushTokenSource implements PushTokenSource {
  bool _ready = false;

  Future<bool> _init() async {
    // Never on an iPhone, whoever asks: PushKit brings the token there.
    if (defaultTargetPlatform == TargetPlatform.iOS) return false;
    if (_ready) return true;
    try {
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
      _ready = true;
    } catch (_) {
      // No google-services config for this build (the example app): no push.
      _ready = false;
    }
    return _ready;
  }

  // The FCM registration token, as the contract's pn-prid. firebase_messaging 17
  // deprecates it for register()/onRegistered (a Firebase Installation ID as
  // the send target); moving needs the push gateway (WS2) to send that way.
  @override
  // ignore: deprecated_member_use
  Future<String?> currentToken() async => await _init() ? FirebaseMessaging.instance.getToken() : null;

  @override
  Stream<String> get tokenRefresh async* {
    // ignore: deprecated_member_use
    if (await _init()) yield* FirebaseMessaging.instance.onTokenRefresh;
  }
}

/// PushKit's VoIP token on iPhone, over the `voiceplatform/push` channel. No
/// Firebase on iPhone: nothing here starts it or waits for it.
///
/// The Swift side (a FlutterMethodChannel, standard codec) must hold to this:
///
/// - Dart asks `voipToken`, no arguments. The answer, at once, is the last
///   token PushKit gave, or nil when it hasn't given one yet:
///   `{"token": <lower-case hex>, "environment": "sandbox" | "production"}`.
///   The environment is the build's `aps-environment` entitlement
///   (`development` is sandbox).
/// - Swift calls `onVoipToken` with the same map each time
///   `pushRegistry(_:didUpdate:for:)` brings a token, and with nil when iOS
///   has withdrawn the last one.
/// - Asking `voipToken` while there is none makes Swift ask PushKit again.
/// - The token is never logged.
///
/// PushKit itself starts natively at launch, never from here: a call push may
/// start the app with no Flutter running.
final class PushKitTokenSource implements PushTokenSource {
  PushKitTokenSource({MethodChannel? channel}) : _channel = channel ?? const MethodChannel(channelName) {
    PushChannel.listen(_channel, 'onVoipToken', _onToken);
  }

  static const channelName = PushChannel.name;

  final MethodChannel _channel;
  final _refresh = StreamController<String>.broadcast();
  final _withdrawn = StreamController<void>.broadcast();
  VpPushEnvironment? _environment;

  /// Of the last token; null when the native side didn't say.
  VpPushEnvironment? get environment => _environment;

  /// iOS took the last token back. The next comes on [tokenRefresh].
  Stream<void> get withdrawn => _withdrawn.stream;

  void _onToken(Object? args) {
    if (args == null) return _withdrawn.add(null);
    final token = _read(args is Map ? args : null);
    if (token != null) _refresh.add(token);
  }

  String? _read(Map<Object?, Object?>? m) {
    final token = m?['token'];
    if (token is! String || !isApnsToken(token)) return null;
    _environment = switch (m?['environment']) {
      'sandbox' => VpPushEnvironment.sandbox,
      'production' => VpPushEnvironment.production,
      _ => null,
    };
    return token;
  }

  @override
  Future<String?> currentToken() async {
    try {
      return _read(await _channel.invokeMapMethod<Object?, Object?>('voipToken'));
    } on PlatformException {
      return null;
    } on MissingPluginException {
      // A build without the push side: registers without push.
      return null;
    }
  }

  @override
  Stream<String> get tokenRefresh => _refresh.stream;

  Future<void> close() async {
    PushChannel.stop(_channel, 'onVoipToken', _onToken);
    await _withdrawn.close();
    await _refresh.close();
  }
}

/// Whether the API still needs the token: the background registration (after
/// a phone restart or an app update) may have put a rotated token in the SIP
/// contact with no app running to send it. Faked in tests.
abstract interface class PushTokenLedger {
  Future<bool> unsent();
  Future<void> markSent();
}

final class _EngineLedger implements PushTokenLedger {
  const _EngineLedger(this.engine);
  final VpLinphoneEngine engine;

  @override
  Future<bool> unsent() => engine.pushTokenUnsent();

  @override
  Future<void> markSent() => engine.markPushTokenSent();
}

/// The push token for RFC 8599 and the API (spec 22, decision 138): FCM's, or
/// PushKit's on iPhone.
///
/// An iPhone uses push only once the platform can send through APNs, which it
/// says by serving an APNs `pushParam` with the SIP credentials
/// ([usePlatformParam]). Until then it registers with no push parameters and
/// PushKit's token goes nowhere: nothing could use it, and a VoIP push for a call
/// that the phone hasn't registered for would ring with nobody there. The
/// ordinary token doesn't wait (`VpAlerts`).
///
/// [start] gives the current token. On every refresh the engine's contact is
/// updated without dropping calls (`CallEngine.updatePush`), and [tokens]
/// emits it so the app can `PUT /devices/me/push-token` (WS4 wires the call).
final class VpPushTokens {
  VpPushTokens({required this.engine, PushTokenSource? source, PushTokenLedger? ledger})
    : _source =
          source ?? (defaultTargetPlatform == TargetPlatform.iOS ? PushKitTokenSource() : FirebasePushTokenSource()),
      _ledger = ledger ?? (engine is VpLinphoneEngine ? _EngineLedger(engine) : null);

  static const provider = 'fcm';
  static const param = 'voiceplatform-app';

  final CallEngine engine;
  final PushTokenSource _source;
  final PushTokenLedger? _ledger;
  final _tokens = StreamController<String>.broadcast();
  StreamSubscription<String>? _sub;
  StreamSubscription<void>? _withdrawnSub;
  String? _current;

  /// The `pn-param` the platform served for APNs; null until it has.
  String? _apnsParam;

  bool get isApns => _source is PushKitTokenSource;

  /// Every token after [start]: the refreshed ones, for the API.
  Stream<String> get tokens => _tokens.stream;

  /// The token now, for `SipAccount.push` and the first PUT; null without push.
  String? get current => _current;

  static PushParams paramsFor(String token) => PushParams(provider: provider, prid: token, param: param);

  /// RFC 8599's form for a VoIP push: `<Team ID>.<bundle ID>.voip`. The FCM
  /// constant an older platform serves to every phone doesn't match.
  static bool isApnsParam(String? v) => v != null && RegExp(r'^[A-Z0-9]{10}\.[A-Za-z0-9.-]+\.voip$').hasMatch(v);

  /// What the API served as `pushParam` with the SIP credentials: called with
  /// each answer, before [registerParams]. Nothing changes for FCM, whose
  /// param is a constant.
  void usePlatformParam(String? pushParam) {
    if (isApns) _apnsParam = isApnsParam(pushParam) ? pushParam : null;
  }

  /// The contact's push parameters for [token]; null registers without push.
  PushParams? registerParams(String? token) {
    if (token == null) return null;
    if (!isApns) return paramsFor(token);
    final param = _apnsParam;
    return param == null ? null : PushParams(provider: 'apns', prid: token, param: param);
  }

  /// [token] for `PUT /devices/me/push-token`; null while the platform can't
  /// use it.
  VpPushToken? forApi(String token) {
    final source = _source;
    if (source is! PushKitTokenSource) return VpPushToken(provider: VpPushProvider.fcm, token: token);
    if (_apnsParam == null) return null;
    return VpPushToken(
      provider: VpPushProvider.apns,
      token: token,
      environment: source.environment,
      kind: VpPushKind.voip,
    );
  }

  Future<String?> start() async {
    final before = _current;
    final asked = await _source.currentToken();
    // One that came meanwhile, or that iOS withdrew, is newer than the answer.
    if (_current == before) _current = asked;
    _sub ??= _source.tokenRefresh.listen(_onRefresh);
    final source = _source;
    if (source is PushKitTokenSource) {
      _withdrawnSub ??= source.withdrawn.listen((_) => _current = null);
    }
    return _current;
  }

  /// iPhone, after [start] gave no token: asks for it again. One that is there
  /// now is treated as any that comes late, in the contact and on [tokens].
  Future<void> askAgain() async {
    if (!isApns || _current != null) return;
    final token = await _source.currentToken();
    if (token != null) await _onRefresh(token);
  }

  Future<void> _onRefresh(String token) async {
    if (token == _current) return;
    _current = token;
    final params = registerParams(token);
    if (params != null) {
      try {
        await engine.updatePush(params);
      } on CallEngineError {
        // Not registered yet: the next register() carries the new token.
      }
    }
    _tokens.add(token);
  }

  /// True when the token in the SIP contact hasn't reached the API yet
  /// (`PUT /devices/me/push-token`); false when unknown.
  Future<bool> tokenUnsent() async {
    try {
      return await _ledger?.unsent() ?? false;
    } catch (_) {
      return false;
    }
  }

  /// The API has the token now.
  Future<void> markTokenSent() async {
    try {
      await _ledger?.markSent();
    } catch (_) {
      // Sent again on the next start.
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
    await _withdrawnSub?.cancel();
    _withdrawnSub = null;
    final source = _source;
    if (source is PushKitTokenSource) await source.close();
    await _tokens.close();
  }
}
