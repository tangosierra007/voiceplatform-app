import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/platform/phone.dart';

/// Records what the app hands to the phone, and opens nothing.
class RecordingLauncher implements PhoneLauncher {
  final dialled = <String>[];
  final opened = <String>[];

  @override
  Future<bool> canDial() async => true;

  @override
  Future<void> openDialler(String number) async => dialled.add(number);

  @override
  Future<void> openUrl(String url) async => opened.add(url);

  @override
  Future<bool> openTestFlight() async => false;
}

/// The run would reach the phone's own dialler. On an iPhone the next tap
/// after that is a real emergency call (IOS-3).
class RealLauncherInUse extends Error {
  RealLauncherInUse(this.what);
  final String what;

  @override
  String toString() =>
      'RealLauncherInUse: $what. These tests may only use RecordingLauncher.';
}

/// Two locks on the way to the dialler. [requireFake] stops a test before the
/// app is drawn unless the launcher is the recording one. [handle], on every
/// platform message, stops anything that would reach the dialler past it.
class LauncherGuard {
  /// What was stopped. Anything here fails the test, even when the app
  /// swallowed the error.
  final blocked = <String>[];

  /// The channels that open links, ours and those of the packages that could.
  static const channels = [
    'voiceplatform/phone',
    'dev.fluttercommunity.plus/android_intent',
    'plugins.flutter.io/url_launcher',
    'dev.flutter.pigeon.url_launcher',
  ];

  static void requireFake(PhoneLauncher launcher) {
    // The exact class: a subclass could pass a number on.
    if (launcher.runtimeType != RecordingLauncher) {
      throw RealLauncherInUse('the launcher is ${launcher.runtimeType}');
    }
  }

  void install(TestDefaultBinaryMessenger messenger) {
    messenger.allMessagesHandler = (channel, handler, message) => handle(
      channel,
      message,
      () => handler == null
          ? messenger.delegate.send(channel, message)
          : handler(message),
    );
  }

  static void remove(TestDefaultBinaryMessenger messenger) =>
      messenger.allMessagesHandler = null;

  Future<ByteData?>? handle(
    String channel,
    ByteData? message,
    Future<ByteData?>? Function() pass,
  ) {
    final opens = channels.any(channel.startsWith);
    if (opens || _hasDialLink(message)) {
      // Never the number: it goes in no log.
      blocked.add(channel);
      return Future.error(RealLauncherInUse('a message to $channel'));
    }
    return pass();
  }

  static bool _hasDialLink(ByteData? message) {
    if (message == null) return false;
    final text = latin1
        .decode(
          message.buffer.asUint8List(
            message.offsetInBytes,
            message.lengthInBytes,
          ),
        )
        .toLowerCase();
    return text.contains('tel:') || text.contains('telprompt:');
  }

  void verify() {
    if (blocked.isNotEmpty) {
      throw RealLauncherInUse('stopped: ${blocked.join(', ')}');
    }
  }
}
