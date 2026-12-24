import 'dart:async';

import 'package:flutter/services.dart';

import 'push_channel.dart';
import 'push_tokens.dart';

/// Where the app would offer notifications. The names are Swift's
/// (`AlertPermission.Moment`).
enum VpAlertMoment { recents, messages, turnOn }

/// What to show now (`AlertPermission.Step`): nothing, our own sheet, iOS's
/// prompt, or the Settings page.
enum VpAlertStep { nothing, explain, systemPrompt, openSettings }

enum VpAlertStatus { notAsked, refused, allowed }

/// Ordinary notifications on an iPhone (voicemail, messages, signed out), over
/// `voiceplatform/push`: docs/ios/NOTIFICATIONS.md, section 8. The rules are in
/// VpCore. Where the native side is missing or fails, nothing is shown.
///
/// Also the one other thing Swift may ask the app to say, on its own channel:
/// a call was lost because the microphone is off (`MicrophoneChannel`).
final class VpAlerts {
  VpAlerts() {
    PushChannel.listen(_channel, 'onAlertToken', _onToken);
    PushChannel.listen(microphoneChannel, 'onMicrophoneNeeded', _onMicrophone);
  }

  static const _channel = MethodChannel(PushChannel.name);
  static const microphoneChannel = MethodChannel('voiceplatform/microphone');

  final _microphone = StreamController<void>.broadcast();
  final _tokens = StreamController<VpPushToken>.broadcast();

  /// Each new token. For the API only, never for the SIP contact.
  Stream<VpPushToken> get tokens => _tokens.stream;

  void _onToken(Object? arguments) {
    final t = _read(arguments);
    if (t != null) _tokens.add(t);
  }

  void _onMicrophone(Object? _) => _microphone.add(null);

  static VpPushToken? _read(Object? m) {
    final token = m is Map ? m['token'] : null;
    if (token is! String || !isApnsToken(token)) return null;
    return VpPushToken(
      provider: VpPushProvider.apns,
      token: token,
      environment: VpPushEnvironment.values.asNameMap()[(m! as Map)['environment']],
      kind: VpPushKind.alert,
    );
  }

  Future<Object?> _ask(String method, [Object? arguments, MethodChannel channel = _channel]) async {
    try {
      return await channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Null until Apple has given one.
  Future<VpPushToken?> token() async => _read(await _ask('alertToken'));

  /// [VpAlertStep.explain] comes once per sign-in: Swift counts the sheet as
  /// shown from this answer on.
  Future<VpAlertStep> step(VpAlertMoment moment, {required bool callUp}) async =>
      VpAlertStep.values.asNameMap()[await _ask('alertStep', {'moment': moment.name, 'callUp': callUp})] ??
      VpAlertStep.nothing;

  /// Null when it can't be told.
  Future<VpAlertStatus?> status() async => VpAlertStatus.values.asNameMap()[await _ask('alertStatus')];

  /// iOS's own prompt, which it shows once ever. True when allowed.
  Future<bool> ask() async => await _ask('askAlerts') == true;

  Future<void> openSettings() => _ask('openAlertSettings');

  /// The number on the app's icon. Swift adds the two, and leaves [messages]
  /// out for someone without the Messages tab.
  Future<void> setBadge({required int recents, required int messages, required bool showsMessages}) =>
      _ask('setBadge', {'recents': recents, 'messages': messages, 'showsMessages': showsMessages});

  /// True once after a call answered on the lock screen was lost because the
  /// microphone is off for this app, and only while it still is.
  Future<bool> takeMicrophoneRequest() async =>
      await _ask('takeMicrophoneRequest', null, microphoneChannel) == true;

  /// It happened just now, with Flutter running: [takeMicrophoneRequest] is due.
  Stream<void> get microphoneNeeded => _microphone.stream;

  Future<void> close() async {
    PushChannel.stop(_channel, 'onAlertToken', _onToken);
    PushChannel.stop(microphoneChannel, 'onMicrophoneNeeded', _onMicrophone);
    await _tokens.close();
    await _microphone.close();
  }
}
