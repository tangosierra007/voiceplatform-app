// Sign-out that is interrupted or can't clear its storage, what the unlock
// screen covers, and which answers end a session.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/platform/app_task.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';
import 'package:voiceplatform_app/screens/calls/transfer_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/app_harness.dart';
import '../support/phone.dart';

const _held = StoredSession(deviceId: 'device-a', refreshToken: 'refresh-a');
Object? _noNetwork(SeenRequest _) => throw StateError('no network');

Map<String, Object?> _tokens(String n) => {
  'accessToken': 'access-$n',
  'accessExpiresAt': '2099-01-01T00:00:00.000Z',
  'refreshExpiresAt': '2099-01-01T00:00:00.000Z',
  'refreshToken': 'refresh-$n',
};

/// The app ends, or the storage fails, as the session is being cleared.
class _Store extends MemorySessionStore {
  _Store(super.session);
  Future<void> Function()? onClear;

  @override
  Future<void> clear() => onClear?.call() ?? super.clear();
}

class _CountsResumes extends FakeCallEngine {
  _CountsResumes() : super(outgoing: OutgoingScript.manual);
  int resumes = 0;

  @override
  Future<void> resume(String callId) {
    resumes++;
    return super.resume(callId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  group('the unlock screen', () {
    late FakeCallEngine e;

    Future<void> lockedApp(WidgetTester tester) async {
      usePhone(tester);
      e = FakeCallEngine(outgoing: OutgoingScript.manual);
      await tester.pumpWidget(
        await appUnderTest(
          engine: e,
          biometricUnlock: true,
          biometrics: FakeBiometrics(pass: false),
        ),
      );
      await frames(tester);
      expect(find.text('Unlock').hitTestable(), findsOneWidget);
    }

    // CallFlow moves the router, which rebuilds nothing in AppLock by itself.
    testWidgets('makes way for a call that rings', (tester) async {
      await lockedApp(tester);
      final id = e.simulateIncoming(remoteNumber: '0491570156');
      await frames(tester);
      expect(find.byType(IncomingScreen), findsOneWidget);
      expect(find.text('Unlock').hitTestable(), findsNothing);
      e.remoteHangup(id);
      await frames(tester);
    });

    for (final leave in ['Add call', 'the end of the call']) {
      testWidgets('is back when $leave opens the tabs', (tester) async {
        usePhone(tester);
        e = FakeCallEngine(outgoing: OutgoingScript.manual);
        await tester.pumpWidget(
          await appUnderTest(
            engine: e,
            biometricUnlock: true,
            biometrics: FakeBiometrics(),
          ),
        );
        await frames(tester);
        await tester.tap(find.text('Unlock'));
        await frames(tester);
        final id = e.simulateIncoming(remoteNumber: '0491570156');
        await e.answer(id);
        await frames(tester);
        // To the background and back during the call: locked from here on.
        for (final s in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(s);
        }
        await frames(tester);
        expect(find.byType(InCallScreen), findsOneWidget);
        expect(find.text('Unlock'), findsNothing);
        if (leave == 'Add call') {
          await tester.tap(find.bySemanticsLabel(leave));
        } else {
          e.remoteHangup(id);
          await tester.pump(const Duration(seconds: 3));
        }
        await frames(tester);
        expect(find.byType(KeypadScreen), findsOneWidget);
        expect(find.text('Unlock').hitTestable(), findsOneWidget);
        if (leave == 'Add call') {
          // The call is still to be reached and ended, without unlocking.
          await tester.tap(find.text('Back to call').hitTestable());
          await frames(tester);
          expect(
            find.bySemanticsLabel('Hang up').hitTestable(),
            findsOneWidget,
          );
          expect(find.text('Unlock'), findsNothing);
          e.remoteHangup(id);
          await frames(tester);
          expect(find.text('Unlock').hitTestable(), findsOneWidget);
        }
        expect(find.text('Back to call').hitTestable(), findsNothing);
      });
    }

    group('Transfer', () {
      late String id;

      /// Locked, a call answered, and Transfer tapped.
      Future<void> onTransfer(WidgetTester tester, {bool pass = true}) async {
        usePhone(tester);
        e = _CountsResumes();
        await tester.pumpWidget(
          await appUnderTest(
            engine: e,
            biometricUnlock: true,
            biometrics: FakeBiometrics(pass: pass),
          ),
        );
        await frames(tester);
        id = e.simulateIncoming(remoteNumber: '0491570156');
        await e.answer(id);
        await frames(tester);
        expect(find.text('Unlock'), findsNothing);
        await tester.tap(find.bySemanticsLabel('Transfer'));
        await frames(tester);
        expect(find.byType(TransferScreen), findsOneWidget);
        expect(find.byType(TransferScreen).hitTestable(), findsNothing);
        expect(find.text('Unlock').hitTestable(), findsOneWidget);
        expect(e.activeCalls.single.state, CallState.heldByMe);
      }

      testWidgets('is covered, and Back to call takes the caller off hold', (
        tester,
      ) async {
        await onTransfer(tester, pass: false);
        // Nobody who can unlock it: the call isn't lost.
        await tester.tap(find.text('Unlock'));
        await frames(tester);
        expect(find.byType(TransferScreen).hitTestable(), findsNothing);

        await tester.tap(find.text('Back to call').hitTestable());
        await frames(tester);
        expect(find.byType(InCallScreen).hitTestable(), findsOneWidget);
        expect(find.byType(TransferScreen), findsNothing);
        expect(find.text('Unlock'), findsNothing);
        expect(e.activeCalls.single.id, id);
        expect(e.activeCalls.single.state, CallState.connected);
        // Once: a second one is refused, and the call screen would say so.
        expect((e as _CountsResumes).resumes, 1);
        e.remoteHangup(id);
        await frames(tester);
      });

      testWidgets('with a sheet open over it: the caller comes off hold too', (
        tester,
      ) async {
        await onTransfer(tester);
        unawaited(
          showModalBottomSheet<void>(
            context: tester.element(find.byType(TransferScreen)),
            builder: (_) => const Text('A sheet'),
          ),
        );
        await frames(tester);
        await tester.tap(find.text('Back to call').hitTestable());
        await frames(tester);
        expect(find.byType(InCallScreen).hitTestable(), findsOneWidget);
        expect(e.activeCalls.single.state, CallState.connected);
        e.remoteHangup(id);
        await frames(tester);
      });

      testWidgets('goes back to its own call, not to the other one', (
        tester,
      ) async {
        await onTransfer(tester);
        // Two calls up, and Transfer open for the second.
        final other = e.simulateIncoming(remoteNumber: '0491570157');
        await e.answer(other);
        await frames(tester);
        await tester.tap(find.bySemanticsLabel('Transfer'));
        await frames(tester);
        CallState of(String id) =>
            e.activeCalls.singleWhere((c) => c.id == id).state;
        expect(of(other), CallState.heldByMe);
        await tester.tap(find.text('Back to call').hitTestable());
        await frames(tester);
        final screen = tester.widget<InCallScreen>(find.byType(InCallScreen));
        expect(screen.callId, other);
        expect(of(other), CallState.connected);
        expect(of(id), CallState.heldByMe);
        e
          ..remoteHangup(id)
          ..remoteHangup(other);
        await frames(tester);
      });

      testWidgets('is there again after the unlock, with the call and what was '
          'typed', (tester) async {
        await onTransfer(tester);
        await tester.tap(find.text('Unlock'));
        await frames(tester);
        expect(find.byType(TransferScreen).hitTestable(), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'Jo');
        for (final s in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(s);
        }
        await frames(tester);
        expect(find.byType(TransferScreen).hitTestable(), findsNothing);
        await tester.tap(find.text('Unlock').hitTestable());
        await frames(tester);
        expect(find.byType(TransferScreen).hitTestable(), findsOneWidget);
        expect(find.text('Jo'), findsOneWidget);
        expect(e.activeCalls.single.state, CallState.heldByMe);

        // And its own Cancel still leads to the call.
        await tester.tap(find.bySemanticsLabel('Cancel'));
        await frames(tester);
        expect(find.byType(InCallScreen).hitTestable(), findsOneWidget);
        expect(e.activeCalls.single.state, CallState.connected);
        e.remoteHangup(id);
        await frames(tester);
      });

      testWidgets('whose caller hangs up leaves the lock, with no way back to '
          'a call', (tester) async {
        await onTransfer(tester);
        e.remoteHangup(id);
        await frames(tester);
        expect(find.byType(TransferScreen), findsNothing);
        expect(find.text('Unlock').hitTestable(), findsOneWidget);
        expect(find.text('Back to call'), findsNothing);
        await tester.tap(find.text('Unlock'));
        await frames(tester);
        expect(find.byType(KeypadScreen).hitTestable(), findsOneWidget);
      });
    });

    testWidgets('a call that rings can be answered, and the tabs behind it '
        'stay shut', (tester) async {
      await lockedApp(tester);
      final id = e.simulateIncoming(remoteNumber: '0491570156');
      await frames(tester);
      await tester.tap(find.bySemanticsLabel('Answer'));
      await frames(tester);
      expect(find.byType(InCallScreen).hitTestable(), findsOneWidget);
      expect(find.text('Unlock'), findsNothing);
      e.remoteHangup(id);
      await tester.pump();
      await tester.pump();
      expect(find.byType(InCallScreen), findsNothing);
      expect(find.text('Unlock').hitTestable(), findsOneWidget);
      await frames(tester);
    });

    testWidgets('covers an open dialog, which no key and no Back closes', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final left = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (c) async {
          if (c.method == 'SystemNavigator.pop') left.add(c.method);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      // FU485: MainActivity's channel, as on Android.
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        appTaskChannel,
        (c) async {
          left.add(c.method);
          return true;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          appTaskChannel,
          null,
        ),
      );
      usePhone(tester);
      e = FakeCallEngine(outgoing: OutgoingScript.manual);
      await tester.pumpWidget(
        await appUnderTest(
          engine: e,
          biometricUnlock: true,
          biometrics: FakeBiometrics(),
        ),
      );
      await frames(tester);
      await tester.tap(find.text('Unlock'));
      await frames(tester);
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(KeypadScreen)),
          builder: (context) => AlertDialog(
            content: const Text('Jordan Price'),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Close it'),
              ),
            ],
          ),
        ),
      );
      await frames(tester);
      expect(find.semantics.byLabel('Jordan Price'), findsOne);

      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await frames(tester);
      expect(find.text('Unlock').hitTestable(), findsOneWidget);
      expect(find.text('Close it').hitTestable(), findsNothing);
      expect(find.semantics.byLabel('Jordan Price'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.binding.handlePopRoute();
      await frames(tester);
      expect(
        left,
        ['moveTaskToBack'],
        reason: 'Back puts the app behind, as Home does (FU485)',
      );

      await tester.tap(find.text('Unlock'));
      await frames(tester);
      expect(find.text('Jordan Price').hitTestable(), findsOneWidget);
      semantics.dispose();
    });

    // Android 16 sends the swipe as a gesture of its own, which a page may
    // take before anyone asks whether Back may go through.
    for (final swipe in [false, true]) {
      testWidgets('is what Back puts the app behind from, over the licences page '
          'too, by ${swipe ? 'swipe' : 'button'}', (tester) async {
        final left = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
          if (c.method == 'SystemNavigator.pop') left.add(c.method);
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        // FU485: MainActivity's channel, as on Android.
        messenger.setMockMethodCallHandler(appTaskChannel, (c) async {
          left.add(c.method);
          return true;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(appTaskChannel, null),
        );
        Future<void> send(String method, [Object? args]) =>
            messenger.handlePlatformMessage(
              SystemChannels.backGesture.name,
              SystemChannels.backGesture.codec.encodeMethodCall(
                MethodCall(method, args),
              ),
              (_) {},
            );
        Future<void> back() async {
          if (swipe) {
            await send('startBackGesture', {
              'touchOffset': [5.0, 300.0],
              'progress': 0.0,
              'swipeEdge': 0,
            });
            await tester.pump();
            await send('commitBackGesture');
          } else {
            await tester.binding.handlePopRoute();
          }
          await frames(tester);
        }

        usePhone(tester);
        await tester.pumpWidget(
          await appUnderTest(
            engine: FakeCallEngine(outgoing: OutgoingScript.manual),
            biometricUnlock: true,
            biometrics: FakeBiometrics(),
          ),
        );
        await frames(tester);
        await tester.tap(find.text('Unlock'));
        await frames(tester);
        showLicensePage(context: tester.element(find.byType(KeypadScreen)));
        await frames(tester);
        for (final s in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(s);
        }
        await frames(tester);
        final licences = find.byType(LicensePage, skipOffstage: false);
        await back();
        expect(left, ['moveTaskToBack'], reason: 'behind, as Home does');
        expect(licences, findsOneWidget);
        expect(find.text('Unlock').hitTestable(), findsOneWidget);

        await tester.tap(find.text('Unlock'));
        await frames(tester);
        await back();
        expect(licences, findsNothing);
        expect(left, ['moveTaskToBack'], reason: 'unlocked, Back closes the page');
      });
    }

    Future<int Function()> small(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({
        BiometricUnlockNotifier.storageKey: true,
      });
      final sp = await SharedPreferences.getInstance();
      var pressed = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(sp),
            biometricsProvider.overrideWithValue(FakeBiometrics(pass: false)),
            authProvider.overrideWith(() => ScriptedAuth(const SignedIn('d1'))),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: AppLock(
              moves: ChangeNotifier(),
              location: () => '/recents',
              child: Scaffold(
                body: TextButton(
                  onPressed: () => pressed++,
                  child: const Text('Voicemail from Jordan Price'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Unlock'), findsOneWidget);
      return () => pressed;
    }

    testWidgets('hides the app from a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      await small(tester);
      expect(find.bySemanticsLabel(RegExp('Voicemail from')), findsNothing);
      semantics.dispose();
    });

    testWidgets('keeps a keyboard out of the app', (tester) async {
      final pressed = await small(tester);
      for (var i = 0; i < 4; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
      }
      expect(pressed(), 0);
    });
  });

  group('the session', () {
    late FakeApi api;
    late _Store store;
    late FakeDeviceKeys keys;
    late MemoryPendingSignOutStore pending;
    late SharedPreferences sp;
    late DateTime now;

    setUp(() async {
      now = DateTime.utc(2026, 12, 22, 9);
      store = _Store(_held);
      keys = FakeDeviceKeys();
      pending = MemoryPendingSignOutStore();
      api = FakeApi({
        'POST /auth/refresh': _noNetwork,
        'POST /devices/me/sign-out': _noNetwork,
        'POST /auth/sign-out': _noNetwork,
        'POST /auth/qr/complete': (_) => {
          ..._tokens('b'),
          'deviceId': 'device-b',
          'me': fx.me(status: 'available'),
        },
      });
      SharedPreferences.setMockInitialValues({
        BiometricUnlockNotifier.storageKey: true,
      });
      sp = await SharedPreferences.getInstance();
    });

    Future<void> settle() => pumpEventQueue(times: 80);

    Future<ProviderContainer> open() async {
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          sessionStoreProvider.overrideWithValue(store),
          pendingSignOutStoreProvider.overrideWithValue(pending),
          deviceKeysProvider.overrideWithValue(keys),
          clockProvider.overrideWithValue(() => now),
          dioProvider.overrideWith(
            (ref) => buildSessionDio(ref)..httpClientAdapter = api,
          ),
        ],
      );
      addTearDown(c.dispose);
      c.read(authProvider);
      await settle();
      return c;
    }

    int count(String route) => api.requests.where((r) => '$r' == route).length;

    test('a sign-out the app ended in the middle of is finished at the next '
        'start', () async {
      final c = await open();
      store.onClear = () => Completer<void>().future;
      unawaited(c.read(authProvider.notifier).signOut());
      await settle();
      expect(pending.records, hasLength(1));
      expect(store.session, isNotNull);

      store.onClear = null;
      final again = await open();
      expect(again.read(biometricUnlockProvider), isFalse);
      expect(again.read(authProvider), isA<NotSignedIn>());
    });

    test('the app closed while a store never answers: the key still goes, and '
        'nothing is asked of what is closed', () {
      fakeAsync((async) {
        store.onClear = () => Completer<void>().future;
        final c = ProviderContainer(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(sp),
            sessionStoreProvider.overrideWithValue(store),
            pendingSignOutStoreProvider.overrideWithValue(pending),
            deviceKeysProvider.overrideWithValue(keys),
            localDataWipersProvider.overrideWithValue([sp.clear]),
            dioProvider.overrideWith(
              (ref) => buildSessionDio(ref)..httpClientAdapter = api,
            ),
          ],
        );
        c.read(authProvider);
        async.elapse(const Duration(seconds: 1));
        final failed = <Object>[];
        unawaited(
          c.read(authProvider.notifier).signOut().catchError(failed.add),
        );
        async.elapse(const Duration(seconds: 1));
        c.dispose();
        async.elapse(signOutStepLimit);
        expect(failed, isEmpty);
        expect(keys.deletes, 1);
      });
    });

    test('ended after the session went and before the settings did: they go '
        'at the next start', () async {
      store.session = null;
      await sp.setString(signingOutKey, 'device-a');
      final c = await open();
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(sp.getKeys(), isEmpty);
      expect(c.read(biometricUnlockProvider), isFalse);
    });

    test('the platform took the sign-out, and only then the app ended: still '
        'finished at the next start', () async {
      await sp.setString(signingOutKey, 'device-a');
      final c = await open();
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(store.session, isNull);
    });

    test('an old record for a phone given the same device id again signs '
        'nobody out', () async {
      pending.records = [
        const PendingSignOut(
          deviceId: 'device-a',
          refreshToken: 'refresh-before',
          timestamp: '2026-12-22T08:00:00.000Z',
          signature: 's',
        ),
      ];
      final c = await open();
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session, isNotNull);
    });

    test('a session that will not clear still signs the app out', () async {
      final c = await open();
      api.routes['POST /auth/refresh'] = (_) => _tokens('a');
      expect(await c.read(authProvider.notifier).refresh(), isTrue);
      store.onClear = () => throw StateError('storage');
      await c.read(authProvider.notifier).signOut();
      await settle();
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(c.read(accessTokenProvider), isNull);
      expect(keys.deletes, 1);
    });

    test('what would not clear is cleared by the next start, or by the next '
        'sign-in, and that one stays', () async {
      var c = await open();
      store.onClear = () => throw StateError('storage');
      api.routes['POST /auth/sign-out'] = (_) => null;
      await c.read(authProvider.notifier).signOut();
      await settle();
      expect(pending.records, isEmpty, reason: 'the platform was told');
      expect(store.session, isNotNull);
      store.onClear = null;
      c.dispose();
      c = await open();
      expect(c.read(authProvider), isA<NotSignedIn>());
      expect(store.session, isNull);
      expect(sp.getKeys(), isEmpty);

      await c.read(authProvider.notifier).completeWithQr('qr');
      store.onClear = () => throw StateError('storage');
      await c.read(authProvider.notifier).signOut();
      await c.read(authProvider.notifier).completeWithQr('qr');
      store.onClear = null;
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session!.deviceId, 'device-b');
      expect(sp.getString(signingOutKey), isNull);
    });

    test('what would not clear is tried again while the app is open', () async {
      final c = await open();
      store.onClear = () => throw StateError('storage');
      await c.read(authProvider.notifier).signOut();
      expect(store.session, isNotNull);
      store.onClear = null;
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(store.session, isNull);
      expect(sp.getString(signingOutKey), isNull);
    });

    test('the platform\'s own refusal still ends the session', () async {
      final c = await open();
      api.routes['POST /auth/refresh'] = (_) =>
          (403, {'error': 'licence_basic', 'message': 'Basic has no app.'});
      await c.read(authProvider.notifier).refresh();
      expect(c.read(authProvider), isA<LicenceRefused>());
      expect(store.session, isNull);
    });

    // The contract's 403 here is `licence_basic` alone.
    test('a 403 that is not a licence refusal signs nobody out', () async {
      final c = await open();
      api.routes['POST /auth/refresh'] = (_) => (403, {'message': 'Forbidden'});
      await c.read(authProvider.notifier).refresh();
      expect(c.read(authProvider), isA<SignedIn>());
      expect(store.session, isNotNull);
    });

    test('one person\'s request is never sent again as the next', () async {
      final c = await open();
      api.routes['POST /auth/refresh'] = (_) => _tokens('a');
      expect(await c.read(authProvider.notifier).refresh(), isTrue);
      final late = Completer<Object?>();
      api.routes['POST /messages'] = (_) => late.future;
      final sending = c
          .read(dioProvider)
          .post<Object?>('/messages')
          .then<void>((_) {}, onError: (Object _) {});
      await settle();
      await c.read(authProvider.notifier).signOut();
      await c.read(authProvider.notifier).completeWithQr('qr');
      expect(c.read(accessTokenProvider), 'access-b');
      api.routes['POST /auth/refresh'] = (_) => _tokens('b2');
      api.routes['POST /messages'] = (_) => null;
      late.complete((401, {'error': 'unauthorized', 'message': 'x'}));
      await sending;
      expect(
        [
          for (final r in api.requests)
            if ('$r' == 'POST /messages') r.headers['Authorization'],
        ],
        ['Bearer access-a'],
      );
    });

    // The platform refuses one that is too old itself.
    test('a phone whose clock is wrong at the next start still sends the '
        'record', () async {
      final c = await open();
      await c.read(authProvider.notifier).signOut();
      await settle();
      expect(pending.records, hasLength(1));
      api.routes['POST /auth/sign-out'] = (_) => null;
      now = DateTime.utc(2027, 3);
      final before = count('POST /auth/sign-out');
      await open();
      expect(count('POST /auth/sign-out'), before + 1);
    });
  });
}
