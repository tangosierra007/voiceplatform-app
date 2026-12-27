// FU485: Back on the Unlock screen puts the app behind (moveTaskToBack), as
// Home does, so the person is on the page they left after unlocking. Where
// that can't be done the app leaves as before (SystemNavigator.pop).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/platform/app_task.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> calls;

  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'SystemNavigator.pop') calls.add(c.method);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(appTaskChannel, null);
  });

  void android(Object? Function() answer) =>
      messenger.setMockMethodCallHandler(appTaskChannel, (c) async {
        calls.add(c.method);
        return answer();
      });

  test('Android: the task goes behind and nothing is finished', () async {
    android(() => true);
    await moveAppToBack();
    expect(calls, ['moveTaskToBack']);
  });

  test('Android said no: the app leaves as before', () async {
    android(() => false);
    await moveAppToBack();
    expect(calls, ['moveTaskToBack', 'SystemNavigator.pop']);
  });

  test('an error from Android: the app leaves as before', () async {
    android(() => throw PlatformException(code: 'refused'));
    await moveAppToBack();
    expect(calls, ['moveTaskToBack', 'SystemNavigator.pop']);
  });

  test('no such channel (not the Android activity): leaves as before', () async {
    await moveAppToBack();
    expect(calls, ['SystemNavigator.pop']);
  });

  test('MainActivity answers on the same channel with moveTaskToBack(true)', () {
    final activity = File(
      'android/app/src/main/kotlin/au/com/voiceplatform/app/MainActivity.kt',
    ).readAsStringSync();
    expect(activity, contains('"${appTaskChannel.name}"'));
    expect(
      activity,
      contains('"moveTaskToBack" -> result.success(moveTaskToBack(true))'),
    );
    expect(activity, isNot(contains('finish()')));
  });
}
