// The guard itself: a run that would use the real launcher must fail before
// the app is on screen. Nothing here calls the real launcher or sends a
// message to the phone.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/app.dart';

import 'support/launcher_guard.dart';
import 'support/real_app.dart';

void main() {
  handsetTest('7', 'Guard: the real launcher stops the run at once', (
    app,
  ) async {
    await expectLater(
      app.start(launcher: RealApp.shippedLauncher),
      throwsA(isA<RealLauncherInUse>()),
    );
    expect(find.byType(VoicePlatformApp), findsNothing);
  });

  handsetTest('7', 'Guard: no message reaches a dialler', (app) async {
    final guard = LauncherGuard();
    var passed = 0;
    Future<ByteData?> pass() async {
      passed++;
      return null;
    }

    const codec = StandardMethodCodec();
    ByteData call(String method, [Object? arguments]) =>
        codec.encodeMethodCall(MethodCall(method, arguments));

    // By channel, whatever it carries, and by the link, whatever the channel.
    for (final (channel, message) in [
      ('voiceplatform/phone', call('openDialler', {'number': '000'})),
      ('dev.fluttercommunity.plus/android_intent', call('launch', {})),
      ('a/new/plugin', call('open', {'url': 'tel:000'})),
      ('a/new/plugin', call('open', {'url': 'TEL:112'})),
      ('a/new/plugin', call('open', {'url': 'telprompt:106'})),
    ]) {
      await expectLater(
        guard.handle(channel, message, pass),
        throwsA(isA<RealLauncherInUse>()),
      );
    }
    expect(passed, 0);
    expect(guard.blocked, hasLength(5));
    expect(guard.verify, throwsA(isA<RealLauncherInUse>()));

    final quiet = LauncherGuard();
    await quiet.handle('flutter/platform', call('HapticFeedback'), pass);
    await quiet.handle('flutter/lifecycle', null, pass);
    expect(passed, 2);
    quiet.verify();
  });
}
