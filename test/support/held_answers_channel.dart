import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vp_linphone/vp_linphone.dart';

/// Swift's end of `voiceplatform/push` for answers that wait for their call
/// (VpCore's `HeldAnswerBox`). Give [dart] to the app.
class FakeHeldAnswers {
  FakeHeldAnswers({this.before = const []}) {
    _messenger.setMockMethodCallHandler(_channel, _handle);
    addTearDown(() => _messenger.setMockMethodCallHandler(_channel, null));
    addTearDown(dart.close);
  }

  static const _channel = MethodChannel('voiceplatform/push');
  static TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// From before the app was there: id and news.
  final List<(String, String)> before;
  late final dart = VpHeldAnswers();

  /// Hung up in the app.
  final ended = <String>[];

  Future<Object?> _handle(MethodCall call) async {
    switch (call.method) {
      case 'takeHeldAnswers':
        return [
          for (final (id, what) in before) {'id': id, 'what': what},
        ];
      case 'endHeldAnswer':
        ended.add(call.arguments as String);
        await say(ended.last, 'ended');
        return null;
    }
    throw MissingPluginException();
  }

  Future<void> say(String id, String what, {String? callId}) =>
      _messenger.handlePlatformMessage(
        _channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('onHeldAnswer', {
            'id': id,
            'what': what,
            'callId': ?callId,
          }),
        ),
        (_) {},
      );
}
