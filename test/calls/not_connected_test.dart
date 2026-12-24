// "Not connected": every registration failure that isn't a lost network, after
// a grace, so a normal reconnect never shows it. The same on both phones.
import 'dart:async';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';

import '../support/app_harness.dart';
import '../support/phone.dart';

const _detail = "Calls won't ring on this phone right now. We'll keep trying.";
const _grace = NotConnectedNotifier.grace;
const _bit = Duration(milliseconds: 100);

class _Engine extends FakeCallEngine {
  final events = StreamController<RegistrationEvent>.broadcast();
  @override
  Stream<RegistrationEvent> get registration => events.stream;
}

class _Auth extends ScriptedAuth {
  _Auth() : super(const SignedIn('d1'));
  void leave() => state = const NotSignedIn();
  void enter() => state = const SignedIn('d2');
}

void main() {
  setUpAll(loadAppFonts);

  late _Engine engine;
  late StreamController<void> resumes;
  late ProviderContainer c;
  late List<bool> seen;
  late _Auth auth;

  void setUpState() {
    auth = _Auth();
    engine = _Engine();
    resumes = StreamController<void>.broadcast();
    c = ProviderContainer(
      overrides: [
        callEngineProvider.overrideWithValue(engine),
        appResumesProvider.overrideWithValue(resumes.stream),
        authProvider.overrideWith(() => auth),
      ],
    );
    addTearDown(c.dispose);
    seen = [];
    c.listen(notConnectedProvider, (_, now) => seen.add(now));
  }

  void say(RegistrationState s, [RegistrationFailure? f]) =>
      engine.events.add(RegistrationEvent(s, failure: f));

  for (final f in RegistrationFailure.values) {
    final network = f == RegistrationFailure.network;
    testWidgets('$f: ${network ? 'offline, not this' : 'not connected'}', (
      t,
    ) async {
      setUpState();
      say(RegistrationState.failed, f);
      await t.pump(_grace - _bit);
      expect(c.read(notConnectedProvider), isFalse);
      await t.pump(_bit * 2);
      expect(c.read(notConnectedProvider), !network);
      say(RegistrationState.ok);
      await t.pump();
      expect(c.read(notConnectedProvider), isFalse);
    });
  }

  testWidgets('a reconnect that fails once shows nothing', (t) async {
    setUpState();
    say(RegistrationState.progress);
    say(RegistrationState.failed, RegistrationFailure.timeout);
    await t.pump(const Duration(seconds: 1));
    say(RegistrationState.progress);
    await t.pump(const Duration(seconds: 1));
    say(RegistrationState.ok);
    await t.pump(_grace * 2);
    expect(seen, isEmpty);
  });

  testWidgets('it stays while the engine tries again and again', (t) async {
    setUpState();
    for (var i = 0; i < 6; i++) {
      say(RegistrationState.failed, RegistrationFailure.tls);
      await t.pump(const Duration(seconds: 2));
      say(RegistrationState.progress);
      await t.pump(const Duration(seconds: 2));
    }
    expect(seen, [true], reason: 'shown once, and no flicker');
    say(RegistrationState.ok);
    await t.pump();
    expect(seen, [true, false]);
  });

  testWidgets('a failure in the background waits for the return to the '
      'front', (t) async {
    setUpState();
    addTearDown(
      () => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    say(RegistrationState.failed, RegistrationFailure.timeout);
    await t.pump(const Duration(hours: 1));
    expect(seen, isEmpty);
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    resumes.add(null);
    await t.pump(const Duration(seconds: 1));
    say(RegistrationState.ok);
    await t.pump(_grace * 2);
    expect(seen, isEmpty);
  });

  testWidgets('cleared while signed in (the engine stopped): not connected', (
    t,
  ) async {
    setUpState();
    say(RegistrationState.ok);
    say(RegistrationState.cleared);
    await t.pump(_grace - _bit);
    expect(seen, isEmpty, reason: 'it may start again at once');
    await t.pump(_bit * 2);
    expect(seen, [true]);
    say(RegistrationState.ok);
    await t.pump();
    expect(seen, [true, false]);
  });

  for (final first in [RegistrationState.none, RegistrationState.progress]) {
    testWidgets('${first.name} for 10 s: not connected', (t) async {
      setUpState();
      say(RegistrationState.ok);
      say(first);
      await t.pump(const Duration(seconds: 6));
      say(RegistrationState.progress);
      await t.pump(const Duration(milliseconds: 3900));
      expect(seen, isEmpty);
      await t.pump(_bit * 2);
      expect(seen, [true]);
      say(RegistrationState.ok);
      await t.pump();
      expect(seen, [true, false]);
    });
  }

  testWidgets('before the engine has said anything it claims nothing', (
    t,
  ) async {
    setUpState();
    await t.pump(const Duration(minutes: 1));
    expect(seen, isEmpty);
  });

  testWidgets("signed out, it goes, and the engine's last words don't bring "
      'it back', (t) async {
    setUpState();
    say(RegistrationState.failed, RegistrationFailure.forbidden);
    await t.pump(_grace + _bit);
    expect(seen, [true]);
    auth.leave();
    say(RegistrationState.cleared);
    say(RegistrationState.none);
    await t.pump(const Duration(minutes: 1));
    expect(seen, [true, false]);
    // The next person starts afresh.
    auth.enter();
    await t.pump(const Duration(minutes: 1));
    expect(seen, [true, false]);
  });

  testWidgets('signed out with no word from the engine, it goes too', (
    t,
  ) async {
    setUpState();
    say(RegistrationState.failed, RegistrationFailure.forbidden);
    await t.pump(_grace + _bit);
    auth.leave();
    await t.pump();
    expect(seen, [true, false]);
  });

  testWidgets('no credentials: after the same grace, until it registers', (
    t,
  ) async {
    setUpState();
    void missing(bool on) =>
        c.read(credentialsMissingProvider.notifier).set(on);
    missing(true);
    await t.pump(_grace - _bit);
    expect(seen, isEmpty);
    await t.pump(_bit * 2);
    expect(seen, [true]);
    // The new account's own first words.
    missing(false);
    say(RegistrationState.none);
    say(RegistrationState.progress);
    await t.pump(_grace);
    expect(seen, [true], reason: "it doesn't ring yet");
    say(RegistrationState.ok);
    await t.pump();
    expect(seen, [true, false]);
  });

  testWidgets('no new credentials, while the engine is registered with the '
      'ones it kept: calls ring, so nothing shows', (t) async {
    setUpState();
    say(RegistrationState.ok);
    await t.pump();
    c.read(credentialsMissingProvider.notifier).set(true);
    await t.pump(_grace * 2);
    expect(seen, isEmpty);
    say(RegistrationState.failed, RegistrationFailure.forbidden);
    await t.pump(_grace + _bit);
    expect(seen, [true]);
  });

  testWidgets('no credentials for a moment shows nothing', (t) async {
    setUpState();
    c.read(credentialsMissingProvider.notifier).set(true);
    await t.pump(const Duration(seconds: 2));
    c.read(credentialsMissingProvider.notifier).set(false);
    say(RegistrationState.ok);
    await t.pump(_grace * 2);
    expect(seen, isEmpty);
  });

  testWidgets(
    'the keypad says so, still takes a number, and the status can '
    'be changed',
    (tester) async {
      final h = tester.ensureSemantics();
      usePhone(tester);
      final now = RegisterNow();
      var asked = 0;
      now.asked.listen((_) => asked++);
      await tester.pumpWidget(
        await appUnderTest(notConnected: true, registerNow: now),
      );
      await tester.pumpAndSettle();
      expect(find.text('Not connected'), findsOneWidget);
      expect(find.text('Available'), findsNothing);
      expect(find.textContaining(_detail, findRichText: true), findsOneWidget);
      await tester.tap(find.bySemanticsLabel(RegExp('^5 JKL')));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Delete'), findsOneWidget);
      await tester.tap(
        find.bySemanticsLabel('Not connected. Status: Available'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Do not disturb'), findsOneWidget);
      expect(asked, 1, reason: 'a tap also tries again');
      h.dispose();
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets('with no internet, only the offline words show', (tester) async {
    usePhone(tester);
    await tester.pumpWidget(
      await appUnderTest(offline: true, notConnected: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('Not connected'), findsNothing);
    expect(find.textContaining(_detail, findRichText: true), findsNothing);
  });
}
