import 'package:flutter/services.dart';

/// Who hears what Swift says on `voiceplatform/push`. A channel has one handler
/// in Dart, and this one has two listeners: PushKit's token (`PushKitTokenSource`)
/// and the ordinary notifications (`VpAlerts`). Kept by channel, so any other
/// may use it too.
abstract final class PushChannel {
  static const name = 'voiceplatform/push';

  static final _listeners = <String, Map<String, void Function(Object? arguments)>>{};

  static void listen(MethodChannel channel, String method, void Function(Object? arguments) listener) {
    (_listeners[channel.name] ??= {})[method] = listener;
    channel.setMethodCallHandler((call) async {
      final heard = _listeners[channel.name]?[call.method];
      if (heard == null) throw MissingPluginException();
      heard(call.arguments);
    });
  }

  /// How many lines the user has (`userLines`). Nothing without the native side.
  static Future<void> tellLines(int count) async {
    try {
      await const MethodChannel(name).invokeMethod<void>('userLines', {'count': count});
    } on PlatformException {
      // Told again with the next registration.
    } on MissingPluginException {
      // A build without the push side.
    }
  }

  /// Whether iOS's screen has a call of ours (`hasPushedCall`), also one whose INVITE
  /// isn't here yet. False without the native side.
  static Future<bool> hasPushedCall() async {
    try {
      return await const MethodChannel(name).invokeMethod<bool>('hasPushedCall') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Whether iOS has the app anywhere but in front (`inBackground`): inactive counts
  /// as the background too (`AppFront.isAway`). iOS is asked, since Flutter has no
  /// state yet, or not the right one, when iOS started the app there.
  ///
  /// False when there is no answer, or no native side: somebody may be using the
  /// app, and waiting for ever there would be worse than one refresh too early.
  static Future<bool> inBackground() async {
    try {
      return await const MethodChannel(name).invokeMethod<bool>('inBackground') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Registers with the account kept for pushes, if it is this device's
  /// (`registerStored`). False when there is none, it was refused a short time
  /// ago, or there is no native side.
  static Future<bool> registerStored(String deviceId) async {
    try {
      return await const MethodChannel(name).invokeMethod<bool>('registerStored', {'deviceId': deviceId}) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// A line for the engine's call log (`logLine`), which "Send call logs to
  /// support" sends. The caller keeps personal things out of it; the log's
  /// scrubber is only the second net. [signingIn]: of someone signing in, so it is
  /// kept while the log is shut after a sign-out. Never throws.
  static Future<void> addToCallLog(String line, {required bool signingIn}) async {
    try {
      await const MethodChannel(name).invokeMethod<void>('logLine', {'line': line, 'signingIn': signingIn});
    } catch (_) {
      // No native side, or no binding yet: a lost line, never a failure.
    }
  }

  /// Nothing happens when another listener has taken [listener]'s place.
  static void stop(MethodChannel channel, String method, void Function(Object? arguments) listener) {
    final here = _listeners[channel.name];
    if (here == null || here[method] != listener) return;
    here.remove(method);
    if (here.isEmpty) channel.setMethodCallHandler(null);
  }
}
