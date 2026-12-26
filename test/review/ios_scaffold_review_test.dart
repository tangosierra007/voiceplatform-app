// Faults found by the independent review of the iOS scaffold. Each test says
// what should happen and is marked as a known fault, so the suite stays green.
// When a fault is fixed its test fails with "fixed": take the mark off then.
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/fake_api.dart';
import '../support/fakes.dart';

/// Passes only while [body] fails an expectation. Any other error is a real one.
Future<void> knownFault(Future<void> Function() body) async {
  try {
    await body();
  } on TestFailure {
    return;
  }
  fail('fixed: take the knownFault mark off this test');
}

/// The phone has a session but no device key, as after a restore.
class _NoKey extends FakeDeviceKeys {
  @override
  Future<String> sign(String message) async =>
      throw PlatformException(code: 'no_key', message: 'No device key');
}

Future<ProviderContainer> _startWithSession(
  DeviceKeys keys, {
  Map<String, Object> settings = const {},
}) async {
  SharedPreferences.setMockInitialValues(settings);
  final c = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(
        await SharedPreferences.getInstance(),
      ),
      sessionStoreProvider.overrideWithValue(
        MemorySessionStore(
          const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
        ),
      ),
      pendingSignOutStoreProvider.overrideWithValue(
        MemoryPendingSignOutStore(),
      ),
      deviceKeysProvider.overrideWithValue(keys),
      dioProvider.overrideWithValue(
        Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
          ..httpClientAdapter = FakeApi({}),
      ),
    ],
  );
  addTearDown(c.dispose);
  c.read(authProvider);
  await pumpEventQueue();
  return c;
}

void main() {
  // The first start that misses it only writes it down: see
  // lost_key_and_lock_test.dart.
  test('a session whose device key is gone, and was at the last start, asks '
      'for sign-in', () async {
    final c = await _startWithSession(
      _NoKey(),
      settings: {keyMissingKey: 'd1'},
    );
    await untilSignedOut(c);
    expect(c.read(authProvider), isA<NotSignedIn>());
  });

  test('iPhone: a new install does not open on the last one\'s session '
      '(the keychain outlives a deleted app)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final c = await _startWithSession(FakeDeviceKeys());
    expect(c.read(authProvider), isA<NotSignedIn>());
  });

  test('iPhone: the refresh token stays on this phone and can be read while '
      'it is locked', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final levels = <Object?>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'write') {
        final options = (call.arguments as Map)['options'] as Map;
        levels.add(options['accessibility']);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await SecureSessionStore().write(
      const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
    );
    expect(levels, isNotEmpty);
    expect(levels, {'first_unlock_this_device'});
  });

  Future<void> pumpLocked(WidgetTester tester, FakeBiometrics b) async {
    SharedPreferences.setMockInitialValues({
      BiometricUnlockNotifier.storageKey: true,
    });
    final sp = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          biometricsProvider.overrideWithValue(b),
          authProvider.overrideWith(() => ScriptedAuth(const SignedIn('d1'))),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: AppLock(
            moves: ChangeNotifier(),
            location: () => '/recents',
            child: const Text('calls'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('iPhone: the app switcher picture shows no calls or messages', (
    tester,
  ) async {
    await pumpLocked(tester, FakeBiometrics());
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.text('Unlock'), findsNothing);

    // Flutter draws its last frame in `inactive`; from `hidden` on it draws
    // none, and iOS takes the picture after that.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    final coveredByDart = find.text('Unlock').evaluate().isNotEmpty;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(tester.binding.framesEnabled, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    final scene = File('ios/Runner/SceneDelegate.swift').readAsStringSync();
    final coveredBySwift = RegExp(
      'func (sceneWillResignActive|sceneDidEnterBackground)',
    ).hasMatch(scene);
    expect(coveredByDart || coveredBySwift, isTrue);
  });

  testWidgets('turning the phone\'s passcode off does not shut the user out', (
    tester,
  ) async {
    await pumpLocked(tester, FakeBiometrics(available: false, pass: false));
    if (find.text('Unlock').evaluate().isNotEmpty) {
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
    }
    expect(find.text('Unlock'), findsNothing);
  });

  test('the privacy manifest lists the phone number', () async {
    // The user's own mobile goes to the platform and is kept there.
    expect(
      File('lib/features/me/me_data.dart').readAsStringSync(),
      contains("'followMeTo': mobile"),
    );
    final manifest = File('ios/Runner/PrivacyInfo.xcprivacy')
        .readAsStringSync();
    expect(manifest, contains('NSPrivacyCollectedDataTypePhoneNumber'));
  });
}
