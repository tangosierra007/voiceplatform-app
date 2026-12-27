// iPhone: the offer to turn on notifications, Me's cards, the microphone's
// words, the token for ordinary notices and the number on the icon.
import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/engine/alerts.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';
import 'package:voiceplatform_app/screens/calls/microphone_sheet.dart';
import 'package:voiceplatform_app/shell/alerts_sheet.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/shell/vp_tab_bar.dart';
import 'package:voiceplatform_app/theme/app_theme.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/alerts_channel.dart';
import '../support/app_harness.dart';
import '../support/phone.dart';

final _ios = TargetPlatformVariant.only(TargetPlatform.iOS);
const _cardTitle = "Calls can't be answered on this phone";

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 3; i++) {
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }
}

Future<void> _open(WidgetTester t, String tab) async {
  await t.tap(
    find.descendant(of: find.byType(VpTabBar), matching: find.text(tab)),
  );
  await _settle(t);
}

Future<void> _leaveAndReturn(WidgetTester t) async {
  for (final s in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    t.binding.handleAppLifecycleStateChanged(s);
  }
  await _settle(t);
}

Future<FakeCallEngine> _engine() async {
  final e = FakeCallEngine(
    registerAfter: Duration.zero,
    outgoing: OutgoingScript.manual,
  );
  await e.start();
  return e;
}

VpAlerts _alerts() {
  final a = VpAlerts();
  addTearDown(a.close);
  return a;
}

/// Leaves no engine timer behind.
Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 5));
}

void main() {
  setUpAll(loadAppFonts);

  group('the offer', () {
    testWidgets('first visit to Recents; "Not now" is for good', (t) async {
      usePhone(t);
      final native = FakeAlertsChannel();
      await t.pumpWidget(await appUnderTest(alerts: _alerts()));
      await _settle(t);
      expect(find.byType(AlertsSheet), findsNothing, reason: 'on Keypad');
      await _open(t, 'Recents');
      expect(find.text('Turn on notifications?'), findsOneWidget);
      expect(find.text(AlertsSheet.withMessages), findsOneWidget);
      await t.tap(find.text('Not now'));
      await _settle(t);
      expect(find.byType(AlertsSheet), findsNothing);
      for (final tab in ['Messages', 'Keypad', 'Recents']) {
        await _open(t, tab);
        await _leaveAndReturn(t);
        expect(find.byType(AlertsSheet), findsNothing, reason: tab);
      }
      expect(native.prompts, 0);
      await _end(t);
    }, variant: _ios);

    testWidgets('first visit to Messages; "Turn on" brings iOS\'s prompt', (
      t,
    ) async {
      usePhone(t);
      final native = FakeAlertsChannel();
      await t.pumpWidget(await appUnderTest(alerts: _alerts()));
      await _settle(t);
      await _open(t, 'Messages');
      expect(native.prompts, 0);
      await t.tap(find.text('Turn on'));
      await _settle(t);
      expect(native.prompts, 1);
      expect(find.byType(AlertsSheet), findsNothing);
      await _open(t, 'Me');
      expect(find.text('Notifications are off'), findsNothing);
      await _end(t);
    }, variant: _ios);

    testWidgets('no SMS line: the words leave messages out', (t) async {
      usePhone(t);
      FakeAlertsChannel();
      await t.pumpWidget(
        await appUnderTest(alerts: _alerts(), status: const ShellStatus()),
      );
      await _settle(t);
      await _open(t, 'Recents');
      expect(find.text(AlertsSheet.voicemailOnly), findsOneWidget);
      await _end(t);
    }, variant: _ios);

    testWidgets('never with a call up; the next visit after it asks', (
      t,
    ) async {
      usePhone(t);
      final native = FakeAlertsChannel();
      final e = await _engine();
      await t.pumpWidget(await appUnderTest(alerts: _alerts(), engine: e));
      await _settle(t);
      // The call starts while Swift is asked, which then counts the sheet as
      // shown.
      late String id;
      native.duringStep = () async {
        native.duringStep = null;
        id = e.simulateIncoming(remoteNumber: '+61491570737');
      };
      await _open(t, 'Recents');
      expect(find.byType(IncomingScreen), findsOneWidget);
      expect(find.byType(AlertsSheet), findsNothing);
      expect(native.offered, isTrue);
      await t.runAsync(() async => e.decline(id));
      await _settle(t);
      // Back on Recents, the visit the call cut short.
      expect(find.byType(AlertsSheet), findsOneWidget);
      await _end(t);
    }, variant: _ios);

    testWidgets('a call that comes takes an open sheet away', (t) async {
      usePhone(t);
      FakeAlertsChannel();
      final e = await _engine();
      await t.pumpWidget(await appUnderTest(alerts: _alerts(), engine: e));
      await _settle(t);
      await _open(t, 'Recents');
      expect(find.byType(AlertsSheet), findsOneWidget);
      late String id;
      await t.runAsync(
        () async => id = e.simulateIncoming(remoteNumber: '+61491570737'),
      );
      await _settle(t);
      expect(find.byType(IncomingScreen), findsOneWidget);
      expect(find.byType(AlertsSheet), findsNothing);
      await t.runAsync(() async => e.decline(id));
      await _settle(t);
      expect(find.byType(AlertsSheet), findsNothing, reason: 'shown once');
      await _end(t);
    }, variant: _ios);

    test('Android and the fake engine have none of it', () {
      final c = ProviderContainer(
        overrides: [callEngineProvider.overrideWithValue(FakeCallEngine())],
      );
      addTearDown(c.dispose);
      expect(c.read(alertsProvider), isNull);
      expect(c.read(alertStatusProvider), isNull);
      expect(c.read(microphoneRefusedProvider), isFalse);
    });
  });

  group('Me', () {
    testWidgets('notifications not asked yet: Turn on asks', (t) async {
      usePhone(t);
      final native = FakeAlertsChannel(allowWhenAsked: false);
      await t.pumpWidget(await appUnderTest(alerts: _alerts()));
      await _settle(t);
      await _open(t, 'Me');
      expect(find.text('Notifications are off'), findsOneWidget);
      expect(
        find.text(
          "Calls still ring. You won't be told about new voicemail or "
          'messages.',
        ),
        findsOneWidget,
      );
      await t.tap(find.text('Turn on'));
      await _settle(t);
      expect(native.prompts, 1);
      // Refused: only Settings now, and the card goes once they are on.
      await t.tap(find.text('Open Settings'));
      await _settle(t);
      expect(native.settings, 1);
      native.status = 'allowed';
      await _leaveAndReturn(t);
      expect(find.text('Notifications are off'), findsNothing);
      await _end(t);
    }, variant: _ios);

    testWidgets('the microphone card, only while it is refused', (t) async {
      usePhone(t);
      final mic = FakeMic(granted: false);
      await t.pumpWidget(await appUnderTest(mic: mic));
      await _settle(t);
      await _open(t, 'Me');
      expect(find.text(_cardTitle), findsNothing, reason: 'not asked yet');
      mic.refused = true;
      await _leaveAndReturn(t);
      expect(find.text(_cardTitle), findsOneWidget);
      await t.tap(find.text('Open Settings'));
      expect(mic.settingsOpened, 1);
      mic.refused = false;
      await _leaveAndReturn(t);
      expect(find.text(_cardTitle), findsNothing);
      await _end(t);
    }, variant: _ios);

    testWidgets('no microphone card on Android', (t) async {
      usePhone(t);
      await t.pumpWidget(
        await appUnderTest(mic: FakeMic(granted: false)..refused = true),
      );
      await _settle(t);
      await _open(t, 'Me');
      expect(find.text(_cardTitle), findsNothing);
      await _end(t);
    });
  });

  group('the microphone sheet', () {
    testWidgets('a lost answer is explained once, when the app opens', (
      t,
    ) async {
      usePhone(t);
      final native = FakeAlertsChannel()..microphoneRequest = true;
      final mic = FakeMic(granted: false);
      await t.pumpWidget(await appUnderTest(alerts: _alerts(), mic: mic));
      await _settle(t);
      expect(find.textContaining('A call you answered was lost'), findsOne);
      expect(find.text('Call from my desk phone instead'), findsNothing);
      await t.tap(find.text('Open Settings'));
      expect(mic.settingsOpened, 1);
      await t.tap(find.text('Not now'));
      await _settle(t);
      await _leaveAndReturn(t);
      expect(find.byType(MicrophoneSheet), findsNothing);
      // The next one, with the app only in the background, too.
      native.microphoneRequest = true;
      await _leaveAndReturn(t);
      expect(find.byType(MicrophoneSheet), findsOneWidget);
      // Back with the microphone on: it closes and nothing is called.
      mic.granted = true;
      await _leaveAndReturn(t);
      expect(find.byType(MicrophoneSheet), findsNothing);
      await _end(t);
    }, variant: _ios);

    testWidgets('lost while the app runs: at once in front, and only when it '
        'opens from behind the lock screen', (t) async {
      usePhone(t);
      final native = FakeAlertsChannel();
      await t.pumpWidget(
        await appUnderTest(alerts: _alerts(), mic: FakeMic(granted: false)),
      );
      await _settle(t);
      await native.microphoneNeeded();
      await _settle(t);
      expect(find.byType(MicrophoneSheet), findsOneWidget);
      await t.tap(find.text('Not now'));
      await _settle(t);
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await native.microphoneNeeded();
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(native.microphoneRequest, isTrue, reason: 'still with Swift');
      for (final s in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await _settle(t);
      expect(find.byType(MicrophoneSheet), findsOneWidget);
      await _end(t);
    }, variant: _ios);

    for (final (name, answer, ios, words) in [
      ('iPhone, calling', null, true, 'turn on Microphone, then call again.'),
      (
        'iPhone, answering',
        'c1',
        true,
        'turn on Microphone. This call may end, so call them back.',
      ),
      (
        'Android',
        null,
        false,
        'turn on Microphone. Come back here and the call starts.',
      ),
    ]) {
      testWidgets(
        'words: $name',
        (t) async {
          usePhone(t);
          await t.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: AppTheme.light(),
                home: Scaffold(
                  body: MicrophoneSheet(
                    number: '0491570737',
                    answerCallId: answer,
                  ),
                ),
              ),
            ),
          );
          expect(find.textContaining(words, findRichText: true), findsOne);
          if (ios) {
            expect(
              find.textContaining('the call starts', findRichText: true),
              findsNothing,
            );
          }
        },
        variant: TargetPlatformVariant.only(
          ios ? TargetPlatform.iOS : TargetPlatform.android,
        ),
      );
    }
  });

  group('the token and the icon', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    Future<
      ({
        ProviderContainer c,
        FakeApi api,
        ScriptedAuth auth,
        FakeAlertsChannel native,
        StreamController<void> resumes,
      })
    >
    start({
      AuthState auth = const AuthStarting(),
      Future<Me?> Function()? me,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final sp = await SharedPreferences.getInstance();
      final native = FakeAlertsChannel()
        ..token = apnsToken('ab12')
        ..environment = 'sandbox';
      final api = FakeApi({'PUT /devices/me/push-token': (_) => null});
      final a = ScriptedAuth(auth);
      final resumes = StreamController<void>.broadcast();
      final c = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(sp),
          alertsProvider.overrideWithValue(_alerts()),
          authProvider.overrideWith(() => a),
          liveEventsProvider.overrideWithValue(quietLiveEvents()),
          appResumesProvider.overrideWithValue(resumes.stream),
          dioProvider.overrideWith(
            (ref) =>
                Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
                  ..httpClientAdapter = api,
          ),
          meProvider.overrideWith((ref) async => await me?.call()),
        ],
      );
      addTearDown(c.dispose);
      c.listen(alertLinkProvider, (_, _) {});
      await pumpEventQueue();
      return (c: c, api: api, auth: a, native: native, resumes: resumes);
    }

    const signedIn = SignedIn('60000000-0000-4000-8000-000000000001');

    test('the token goes to the API once per sign-in, with its environment '
        'and kind', () async {
      final s = await start();
      expect(s.api.requests, isEmpty);
      s.auth.state = signedIn;
      await pumpEventQueue();
      expect(s.api.requests, isEmpty, reason: 'no access token yet');
      s.c.read(accessTokenProvider.notifier).set('t1');
      await pumpEventQueue();
      expect(jsonDecode(s.api.requests.single.body), {
        'provider': 'apns',
        'token': apnsToken('ab12'),
        'environment': 'sandbox',
        'kind': 'alert',
      });
      s.c.read(accessTokenProvider.notifier).set('t2');
      s.resumes.add(null);
      await pumpEventQueue();
      expect(s.api.requests, hasLength(1));
      await s.native.newToken(apnsToken('cd34'));
      await pumpEventQueue();
      expect(s.api.requests.last.body, contains('cd34'));
      // Somebody signs in again: a new device for the platform.
      s.auth.state = const NotSignedIn();
      s.c.read(accessTokenProvider.notifier).set(null);
      await pumpEventQueue();
      s.auth.state = signedIn;
      s.c.read(accessTokenProvider.notifier).set('t3');
      await pumpEventQueue();
      expect(s.api.requests, hasLength(3));
    });

    test('a token that comes while the last one is asked for is the one '
        'that goes', () async {
      final s = await start(auth: signedIn);
      s.native.duringToken = () => s.native.newToken(apnsToken('cd34'));
      s.c.read(accessTokenProvider.notifier).set('t1');
      await pumpEventQueue();
      expect(s.api.requests.last.body, contains('cd34'));
    });

    test('a failed send is tried again when the app opens', () async {
      final s = await start(auth: signedIn);
      s.api.routes['PUT /devices/me/push-token'] = (_) => (503, {});
      s.c.read(accessTokenProvider.notifier).set('t1');
      await pumpEventQueue();
      s.api.routes['PUT /devices/me/push-token'] = (_) => null;
      s.resumes.add(null);
      await pumpEventQueue();
      s.resumes.add(null);
      await pumpEventQueue();
      expect(s.api.requests, hasLength(2));
    });

    test('a token the API refuses is sent once per sign-in; a new one '
        'goes', () async {
      final s = await start(auth: signedIn);
      s.api.routes['PUT /devices/me/push-token'] = (_) => (400, {});
      s.c.read(accessTokenProvider.notifier).set('t1');
      await pumpEventQueue();
      for (var i = 0; i < 3; i++) {
        s.resumes.add(null);
        s.c.read(accessTokenProvider.notifier).set('again$i');
        await pumpEventQueue();
      }
      expect(s.api.requests, hasLength(1));
      await s.native.newToken(apnsToken('cd34'));
      await pumpEventQueue();
      expect(s.api.requests, hasLength(2));
      s.auth.state = const NotSignedIn();
      s.c.read(accessTokenProvider.notifier).set(null);
      await pumpEventQueue();
      s.auth.state = signedIn;
      s.c.read(accessTokenProvider.notifier).set('t2');
      await pumpEventQueue();
      expect(s.api.requests, hasLength(3));
    });

    test('the icon: nothing until counts are known, each change, and 0 at '
        'sign-out', () async {
      final answer = Completer<Me?>();
      final s = await start(auth: signedIn, me: () => answer.future);
      expect(s.native.badges, isEmpty, reason: "the platform's number stays");
      answer.complete(Me.fromJson(fx.me(status: 'available')));
      await pumpEventQueue();
      expect(s.native.badges.last, '2 1 true');
      final before = s.native.badges.length;
      s.c.read(voicemailPendingProvider.notifier).add('m1', 'b1', -1);
      await pumpEventQueue();
      expect(s.native.badges.sublist(before), ['1 1 true']);
      s.auth.state = const NotSignedIn();
      await pumpEventQueue();
      expect(s.native.badges.last, '0 0 false');
    });

    test('GET /me failed: the icon is left alone', () async {
      final s = await start(
        auth: signedIn,
        me: () async => throw const MeUnavailable(),
      );
      expect(s.native.badges, isEmpty);
    });
  });
}
