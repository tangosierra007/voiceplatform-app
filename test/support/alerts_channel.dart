import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vp_linphone/vp_linphone.dart';

/// An APNs token of the contract's shape that begins with [start].
String apnsToken(String start) => start.padRight(64, '0');

/// Swift's end of `voiceplatform/push` for ordinary notifications, with the
/// rules of VpCore's AlertPermission.
class FakeAlertsChannel {
  FakeAlertsChannel({this.status = 'notAsked', this.allowWhenAsked = true}) {
    for (final c in [_channel, VpAlerts.microphoneChannel]) {
      _messenger.setMockMethodCallHandler(c, _handle);
      addTearDown(() => _messenger.setMockMethodCallHandler(c, null));
    }
  }

  static const _channel = MethodChannel(PushKitTokenSource.channelName);
  static TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  String status;
  bool allowWhenAsked;
  bool offered = false;
  bool microphoneRequest = false;
  String? token;
  String? environment;

  /// iOS's prompt and the Settings page, as often as they were opened.
  int prompts = 0;
  int settings = 0;
  final badges = <String>[];
  final calls = <String>[];

  /// Runs while Dart waits for the token.
  Future<void> Function()? duringToken;

  /// Runs while Dart waits for the step.
  Future<void> Function()? duringStep;

  Future<Object?> _handle(MethodCall call) async {
    calls.add(call.method);
    switch (call.method) {
      case 'alertToken':
        final now = token;
        await duringToken?.call();
        return now == null
            ? null
            : {'token': now, 'kind': 'alert', 'environment': ?environment};
      case 'alertStatus':
        return status;
      case 'alertStep':
        final args = call.arguments as Map;
        final step = _step(args['moment'] as String, args['callUp'] as bool);
        if (step == 'explain') offered = true;
        await duringStep?.call();
        return step;
      case 'askAlerts':
        prompts++;
        status = allowWhenAsked ? 'allowed' : 'refused';
        return allowWhenAsked;
      case 'openAlertSettings':
        settings++;
        return null;
      case 'setBadge':
        final m = call.arguments as Map;
        badges.add('${m['recents']} ${m['messages']} ${m['showsMessages']}');
        return null;
      case 'takeMicrophoneRequest':
        final due = microphoneRequest;
        microphoneRequest = false;
        return due;
    }
    throw MissingPluginException();
  }

  String _step(String moment, bool callUp) {
    if (status == 'allowed') return 'nothing';
    if (moment == 'turnOn') {
      return status == 'refused' ? 'openSettings' : 'systemPrompt';
    }
    if (status == 'refused' || offered || callUp) return 'nothing';
    return 'explain';
  }

  /// A call was just lost to the microphone, with Flutter running.
  Future<void> microphoneNeeded() {
    microphoneRequest = true;
    return _messenger.handlePlatformMessage(
      VpAlerts.microphoneChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onMicrophoneNeeded'),
      ),
      (_) {},
    );
  }

  /// Apple gave a token while the app runs.
  Future<void> newToken(String value) => _messenger.handlePlatformMessage(
    _channel.name,
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('onAlertToken', {'token': token = value, 'kind': 'alert'}),
    ),
    (_) {},
  );
}
