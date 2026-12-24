// iPhone: the keychain fails while the app is in front. The start screen tries
// again by itself, then says so. It is never taken for signed out.
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/first_run.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/screens/signin/starting_screen.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/fake_api.dart';
import '../support/fakes.dart';

class _FailingStore extends MemorySessionStore {
  _FailingStore()
    : super(const StoredSession(deviceId: 'd1', refreshToken: 'r'));
  bool locked = true;

  @override
  Future<StoredSession?> read() async => locked
      ? throw PlatformException(code: 'Unexpected security result code')
      : session;
}

void main() {
  late _FailingStore store;
  late StreamController<void> resumes;

  Future<ProviderContainer> start(
    WidgetTester tester, {
    Map<String, Object> prefs = const {installedKey: true},
  }) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues(prefs);
    final sp = await SharedPreferences.getInstance();
    store = _FailingStore();
    resumes = StreamController<void>.broadcast();
    addTearDown(resumes.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(
            MemoryPendingSignOutStore(),
          ),
          deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
          appResumesProvider.overrideWithValue(resumes.stream),
          // Signed in, it refreshes at once: no network, no timer left over.
          dioProvider.overrideWithValue(
            Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
              ..httpClientAdapter = FakeApi({}),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const StartingScreen(),
        ),
      ),
    );
    return ProviderScope.containerOf(
      tester.element(find.byType(StartingScreen)),
    );
  }

  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  final again = find.text('Try again');

  testWidgets('every time: says so, never signed out; Try again and coming '
      'back to the app both look again', (tester) async {
    final c = await start(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(again, findsNothing, reason: 'still trying by itself');
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(again, findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'fits at 200 %');
    expect(c.read(authProvider), isA<AuthStarting>());

    resumes.add(null);
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 2));
    }
    expect(again, findsOneWidget);
    expect(store.session, isNotNull);

    store.locked = false;
    await tester.ensureVisible(again);
    await tester.tap(again);
    await tester.pump();
    expect(c.read(authProvider), isA<SignedIn>());
    expect(store.session, isNotNull);
    // Its refresh ends.
    await tester.pump(const Duration(seconds: 1));
  }, variant: ios);

  testWidgets('once, on a new install: whoever had the app before is still '
      'signed out', (tester) async {
    final c = await start(tester, prefs: const {});
    store.locked = false;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(c.read(authProvider), isA<NotSignedIn>());
    expect(store.session, isNull);
  }, variant: ios);

  testWidgets('a sign-out made meanwhile stands', (tester) async {
    final c = await start(tester);
    await tester.pump();
    // Files go too, which needs real time.
    await tester.runAsync(() => c.read(authProvider.notifier).signOutLocally());
    store.locked = false;
    store.session = const StoredSession(deviceId: 'd1', refreshToken: 'r');
    resumes.add(null);
    await tester.pump(const Duration(seconds: 10));
    expect(c.read(authProvider), isA<NotSignedIn>());
  }, variant: ios);
}
