import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/fakes.dart';

/// The app lock (task 3433, from 3423 item 5). The route comes from a
/// notifier that nothing else listens to, so only the lock's own listener
/// can make it decide again.
void main() {
  late ValueNotifier<String> route;
  late SharedPreferences sp;
  final unlock = find.text('Unlock');
  const under = 'Under the lock';

  Future<void> pumpLock(
    WidgetTester tester,
    FakeBiometrics bio, {
    String at = '/recents',
    Widget extra = const SizedBox.shrink(),
  }) async {
    SharedPreferences.setMockInitialValues({
      BiometricUnlockNotifier.storageKey: true,
    });
    sp = await SharedPreferences.getInstance();
    route = ValueNotifier(at);
    addTearDown(route.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          biometricsProvider.overrideWithValue(bio),
          authProvider.overrideWith(
            () => ScriptedAuth(
              const SignedIn('60000000-0000-4000-8000-000000000001'),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: AppLock(
            location: () => route.value,
            routeChanges: route,
            child: Scaffold(
              body: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ElevatedButton(onPressed: () {}, child: const Text(under)),
                  extra,
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('5a: the lock follows each route change by itself', (
    tester,
  ) async {
    await pumpLock(tester, FakeBiometrics());
    expect(unlock, findsOneWidget);

    // A call arrives while locked: Answer is never covered.
    route.value = '/incoming/call-1';
    await tester.pump();
    expect(unlock, findsNothing);

    route.value = '/in-call/call-1';
    await tester.pump();
    expect(unlock, findsNothing);

    // The call ends: the lock is back, not left down.
    route.value = '/recents';
    await tester.pump();
    expect(unlock, findsOneWidget);
  });

  testWidgets('a route announced during a build is decided after that frame', (
    tester,
  ) async {
    // As the router does with its first route or a redirect: the change
    // comes while widgets under the lock are building.
    final tick = ValueNotifier(0);
    addTearDown(tick.dispose);
    await pumpLock(
      tester,
      FakeBiometrics(),
      extra: ValueListenableBuilder<int>(
        valueListenable: tick,
        builder: (context, n, _) {
          if (n == 1) route.value = '/incoming/call-2';
          return const SizedBox.shrink();
        },
      ),
    );
    expect(unlock, findsOneWidget);
    tick.value = 1;
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pump();
    expect(unlock, findsNothing);
  });

  testWidgets('5b: Transfer is covered', (tester) async {
    await pumpLock(tester, FakeBiometrics(), at: '/in-call/call-1/transfer');
    expect(unlock, findsOneWidget);
  });

  test('5b: only the incoming and call screens are left uncovered', () {
    expect(isUncoveredCallRoute('/incoming/call-1'), isTrue);
    expect(isUncoveredCallRoute('/in-call/call-1'), isTrue);
    expect(isUncoveredCallRoute('/in-call/call-1/transfer'), isFalse);
    expect(isUncoveredCallRoute('/in-call/'), isFalse);
    expect(isUncoveredCallRoute('/incoming'), isFalse);
    expect(isUncoveredCallRoute('/recents'), isFalse);
    expect(isUncoveredCallRoute('/incoming-x/call-1'), isFalse);
    // The router's own test for its call routes is unchanged.
    expect(isCallRoute('/in-call/call-1/transfer'), isTrue);
  });

  testWidgets('5c: TalkBack reaches nothing under the lock', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpLock(tester, FakeBiometrics());
    expect(find.bySemanticsLabel(under), findsNothing);

    await tester.tap(unlock);
    await tester.pumpAndSettle();
    expect(unlock, findsNothing);
    expect(find.bySemanticsLabel(under), findsOneWidget);
    semantics.dispose();
  });

  testWidgets(
    '5d: with no screen lock left on the phone, Unlock turns the lock off',
    (tester) async {
      final bio = FakeBiometrics(available: false, pass: false);
      await pumpLock(tester, bio);
      await tester.tap(unlock);
      await tester.pumpAndSettle();
      expect(unlock, findsNothing);
      expect(bio.asked, 0);
      expect(sp.getBool(BiometricUnlockNotifier.storageKey), isFalse);
    },
  );

  testWidgets('a failed check keeps the lock and the switch', (tester) async {
    final bio = FakeBiometrics(pass: false);
    await pumpLock(tester, bio);
    await tester.tap(unlock);
    await tester.pumpAndSettle();
    expect(unlock, findsOneWidget);
    expect(bio.asked, 1);
    expect(sp.getBool(BiometricUnlockNotifier.storageKey), isTrue);
  });
}
