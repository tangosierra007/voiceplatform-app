// Every screen, sheet and dialog in the app, and how to open it with the
// existing harness (test/support). One entry is one state worth drawing.
import 'dart:async';
import 'dart:io';

import 'package:call_engine/call_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/emergency/emergency.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/features/recents/greetings.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/nav/routes.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/screens/calls/in_call_screen.dart';
import 'package:voiceplatform_app/screens/calls/incoming_screen.dart';
import 'package:voiceplatform_app/screens/calls/microphone_sheet.dart';
import 'package:voiceplatform_app/screens/calls/not_connected_sheet.dart';
import 'package:voiceplatform_app/screens/contacts/contacts_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/screens/signin/update_screen.dart';
import 'package:voiceplatform_app/shell/alerts_sheet.dart';
import 'package:voiceplatform_app/shell/full_screen_sheet.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/app_harness.dart';
import '../support/held_answers_channel.dart';

const _account = SipAccount(
  authUsername: 'mock-202-iphone',
  password: 'test-password',
  domain: 'sip.demo-co.example',
  outboundProxy: 'sip:sip.voiceplatform.example:5061;transport=tls',
  displayName: 'Ava Nguyen',
  expiresSeconds: 600,
  instanceId: 'urn:uuid:60000000-0000-4000-8000-000000000001',
);

final iosNow = DateTime.utc(2026, 10, 27, 4, 40);

/// Longer than any artboard's, as real directories have.
const longName = 'Alexandria Konstantinopoulos-Featherstonehaugh';

/// Records nothing, but starts like the phone's recorder.
class _Recorder implements GreetingRecorder {
  @override
  Future<void> start() async {}
  @override
  Future<File?> stop() async => null;
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

/// One running app: what a screen's opener drives.
class Stage {
  Stage(this.tester);
  final WidgetTester tester;
  FakeCallEngine? engine;

  ProviderContainer get container =>
      ProviderScope.containerOf(tester.element(find.byType(Navigator).first));
  GoRouter get router => container.read(routerProvider);
  String get location =>
      router.routerDelegate.currentConfiguration.last.matchedLocation;

  Future<void> settle() async {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    // The router may take a frame to put the page up; the page then slides in.
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> start(Future<Widget> Function(FakeCallEngine e) app) async {
    final e = engine = FakeCallEngine(
      outgoing: OutgoingScript.manual,
      registerAfter: Duration.zero,
    );
    await e.start();
    await e.register(_account);
    // The harness has no recorder of its own; one scope, so every provider
    // still sees its overrides.
    final scope = await app(e) as ProviderScope;
    await tester.pumpWidget(
      ProviderScope(
        retry: scope.retry,
        overrides: [
          ...scope.overrides,
          greetingRecorderProvider.overrideWith((ref) => _Recorder()),
        ],
        child: scope.child,
      ),
    );
    await settle();
  }

  Future<void> go(String path) async {
    router.go(path);
    await settle();
  }

  Future<void> push(String path) async {
    unawaited(router.push(path));
    await settle();
  }

  /// Scrolls the page down until [f] is built: lists make rows as they come
  /// into view, which at 200% on a small phone is only a few.
  Future<void> reach(Finder f) async {
    for (var i = 0; i < 30 && f.evaluate().isEmpty; i++) {
      for (final s in tester.stateList<ScrollableState>(
        find.byType(Scrollable).hitTestable(),
      )) {
        final p = s.position;
        if (s.axisDirection != AxisDirection.down || !p.hasContentDimensions) {
          continue;
        }
        p.jumpTo((p.pixels + 300).clamp(0, p.maxScrollExtent));
      }
      await tester.pump();
    }
    await tester.ensureVisible(f.first);
    await tester.pump();
  }

  Future<void> tap(Finder f) async {
    await reach(f);
    await tester.tap(f.first);
    await settle();
  }

  Future<void> tapLabel(Pattern label) => tap(find.bySemanticsLabel(label));

  Future<void> incoming({
    String? number,
    String? name = 'Westgate Supplies',
    IncomingInfo? info,
  }) async {
    await tester.runAsync(
      () async => engine!.simulateIncoming(
        // A number in no address book, so a long name shows as it came.
        remoteNumber:
            number ?? (name == longName ? '+61355501999' : '+61355501987'),
        remoteName: name,
        info: info ?? _westgate,
      ),
    );
    await settle();
  }

  Future<void> answer() async {
    await tap(
      find.descendant(
        of: find.byType(IncomingScreen),
        matching: find.bySemanticsLabel('Answer'),
      ),
    );
  }

  Finder inCall(String label) => find.descendant(
    of: find.byType(InCallScreen),
    matching: find.bySemanticsLabel(label),
  );

  Future<void> end() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    await engine?.dispose();
    engine = null;
  }
}

final _westgate = IncomingInfo(
  calledNumber: '+61355501201',
  calledLabel: 'Sales group',
  alsoRinging: const ["Mia's desk phone"],
  repeatCount: 3,
  lastAnsweredBy: 'Tom Walsh',
  lastAnsweredAt: iosNow.subtract(const Duration(minutes: 30)),
);

final _long = IncomingInfo(
  calledNumber: '+61355501201',
  calledLabel: 'Commercial property management group',
  alsoRinging: const [
    "Mia's desk phone",
    "Tom's mobile app",
    'Warehouse front counter',
  ],
  repeatCount: 12,
  lastAnsweredBy: longName,
  lastAnsweredAt: iosNow.subtract(const Duration(days: 1)),
);

class IosScreen {
  const IosScreen(
    this.name,
    this.open, {
    this.ink = false,
    this.phoneWidth = false,
    this.atOnce = const [],
    this.atOnceLarge = const [],
    this.heading = true,
    this.iosOnly = false,
    this.androidOnly = false,
  });

  /// As the tables in docs/ios/SCREENS.md name it.
  final String name;
  final Future<void> Function(Stage s) open;

  /// Always dark at the top, whatever the theme: light status bar text.
  final bool ink;

  /// No wide artboard: "centred at phone width" on an open
  /// folding iPhone.
  final bool phoneWidth;

  /// What must be in view on every phone before any scrolling: at 100%, and
  /// still at 200%.
  final List<String> atOnce;
  final List<String> atOnceLarge;

  /// Has a heading for VoiceOver's rotor (sheets of choices needn't).
  final bool heading;

  /// Never shown on the other one (test/every_screen walks both).
  final bool iosOnly;
  final bool androidOnly;
}

final _phoneBook = [
  const PhoneContact(
    'Jordan Price',
    ['0491 570 737', '03 5550 1987'],
    labels: ['mobile', 'work'],
    id: 'jp',
  ),
  const PhoneContact(longName, ['0491 571 266'], labels: ['mobile'], id: 'ak'),
];

FakeApi _api() => FakeApi({
  for (final t in fx.threads)
    'POST /messages/threads/${t['id']}/read': (_) => null,
});

Future<void> _signedIn(
  Stage s, {
  bool offline = false,
  bool notConnected = false,
  FakeMic? mic,
  FakeHeldAnswers? held,
}) => s.start(
  (e) => appUnderTest(
    engine: e,
    held: held?.dart,
    clock: () => iosNow,
    api: _api(),
    offline: offline,
    notConnected: notConnected,
    mic: mic,
    phoneContacts: _phoneBook,
    history: _history,
  ),
);

/// The fixture calls, with one long name at the top.
final _history = [
  HistoryEntry.fromJson({
    ...fx.history.first,
    'id': '99999999-0000-4000-8000-000000000001',
    'name': longName,
  }),
  for (final h in fx.history) HistoryEntry.fromJson(h),
];

PendingSignIn _pending() => PendingSignIn(
  email: 'ava.nguyen@democo.example',
  requestId: 'r1',
  secret: 's',
  resendAt: iosNow.subtract(const Duration(seconds: 1)),
  expiresAt: iosNow.add(const Duration(minutes: 9)),
);

Future<void> _signIn(Stage s, {String? notice, PendingSignIn? pending}) =>
    s.start(
      (e) => appUnderTest(
        engine: e,
        clock: () => iosNow,
        authController: ScriptedAuth(
          NotSignedIn(notice: notice),
          script: (call, _) => call == 'completeWithCode'
              ? throw const SignInFailure('That code is wrong or has expired.')
              : null,
        ),
        pending: pending,
        appVersion: '1.0.7',
        appBuild: '463',
      ),
    );

Future<void> _call(Stage s, {IncomingInfo? info, String? name}) async {
  await _signedIn(s);
  await s.incoming(info: info, name: name ?? 'Westgate Supplies');
  await s.answer();
}

Future<void> _contacts(Stage s, ContactsTab tab) async {
  await _signedIn(s);
  await s.go(Routes.contacts);
  s.container.read(contactsTabProvider.notifier).set(tab);
  if (tab == ContactsTab.phone) {
    await s.container.read(phoneAccessProvider.notifier).onTabOpened();
  }
  await s.settle();
}

/// On iOS's screen, before the platform has sent the call.
Future<void> _answered(Stage s) async {
  final swift = FakeHeldAnswers();
  await _signedIn(s, held: swift);
  await swift.say('h1', 'waiting');
  await s.settle();
}

const _controls = [
  'Westgate Supplies',
  'Mute',
  'Keypad',
  'Speaker',
  'Hold',
  'Transfer',
  'Add call',
  'Hang up',
];

final iosScreens = <IosScreen>[
  // Getting in.
  IosScreen('Sign in', atOnce: ['Email me a sign-in link'], phoneWidth: true, (
    s,
  ) async {
    await _signIn(s, notice: SignInFailure.notThisPhone);
    await s.tester.enterText(find.byType(TextField), 'ava');
    await s.tapLabel('Email me a sign-in link');
    FocusManager.instance.primaryFocus?.unfocus();
    await s.settle();
  }),
  IosScreen('Check your email', phoneWidth: true, (s) async {
    await _signIn(s, pending: _pending());
    await s.push(Routes.signInCode);
    await s.tester.enterText(find.byType(TextField), '481902');
    await s.settle();
  }),
  IosScreen('Scan the QR code', ink: true, (s) async {
    await _signIn(s);
    await s.push(Routes.signInQr);
  }),
  IosScreen('Scan the QR code, camera off', ink: true, (s) async {
    await _signIn(s);
    await s.push(Routes.signInQr);
    // The scanner takes a moment to say there is no camera.
    for (var i = 0; i < 10; i++) {
      await s.tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await s.tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Open Settings'), findsOneWidget);
  }),
  IosScreen("The app couldn't finish opening", phoneWidth: true, (s) async {
    await s.start(
      (e) =>
          appUnderTest(engine: e, auth: const AuthStarting(unreadable: true)),
    );
    expect(find.text('Try again'), findsOneWidget);
  }),
  IosScreen('Basic licence', phoneWidth: true, (s) async {
    await s.start(
      (e) =>
          appUnderTest(engine: e, auth: const LicenceRefused(warehouseRefusal)),
    );
  }),
  IosScreen('Basic licence, asked', phoneWidth: true, (s) async {
    await s.start(
      (e) =>
          appUnderTest(engine: e, auth: const LicenceRefused(warehouseRefusal)),
    );
    // iPhone's words, or Android's.
    await s.tapLabel(RegExp('^(Contact|Ask) my admin'));
  }),
  IosScreen('Signed out', phoneWidth: true, (s) async {
    await s.start(
      (e) => appUnderTest(
        engine: e,
        clock: () => iosNow,
        auth: SignedOutRemotely(
          SignedOut.fromJson({
            'error': 'device_revoked',
            'message': "You've been signed out",
            'revokedBy': 'Priya Shah, your admin',
            'revokedAt': '2026-10-27T04:12:00Z',
            'extension': '202',
            'support': fx.support,
          }),
        ),
      ),
    );
  }),
  IosScreen('Update', atOnce: ['Update now'], phoneWidth: true, (s) async {
    await s.start(
      (e) => appUnderTest(
        engine: e,
        updateRequired: configWithMinimum('1.0.2'),
        appVersion: '1.0.1',
      ),
    );
  }),
  IosScreen('Update, by hand', phoneWidth: true, iosOnly: true, (s) async {
    await s.start(
      (e) => appUnderTest(
        engine: e,
        updateRequired: configWithMinimum('1.0.2'),
        appVersion: '1.0.1',
      ),
    );
    await s.tapLabel('Update now');
    expect(find.text(updateByHand), findsOneWidget);
  }),
  IosScreen('Unlock', heading: false, phoneWidth: true, (s) async {
    await s.start(
      (e) => appUnderTest(
        engine: e,
        biometricUnlock: true,
        biometrics: FakeBiometrics(pass: false),
      ),
    );
  }),

  // Keypad.
  IosScreen('Keypad', heading: false, atOnce: ['Hash', 'Call', 'Delete'], (
    s,
  ) async {
    await _signedIn(s);
    s.container.read(dialledProvider.notifier).set('+61491570737');
    await s.settle();
  }),
  IosScreen(
    'Keypad, offline',
    heading: false,
    (s) => _signedIn(s, offline: true),
  ),
  IosScreen(
    'Keypad, not connected',
    heading: false,
    (s) => _signedIn(s, notConnected: true),
  ),
  IosScreen('Keypad, update banner and Me failed', heading: false, (s) async {
    await s.start(
      (e) => appUnderTest(
        engine: e,
        status: null,
        me: () async => throw StateError('offline'),
        config: configWithMinimum('1.0.0', recommended: '1.0.9'),
      ),
    );
  }),
  IosScreen('Keypad, on a call', heading: false, (s) async {
    await _call(s, name: longName);
    await s.go('${Routes.keypad}?add=1');
  }),
  IosScreen('Status sheet', heading: false, (s) async {
    await _signedIn(s);
    unawaited(
      showStatusSheet(
        s.tester.element(find.byType(KeypadScreen)),
        s.tester.element(find.byType(KeypadScreen)) as WidgetRef,
        StatusStatus.available,
      ),
    );
    await s.settle();
  }),
  IosScreen('Caller ID sheet', heading: false, (s) async {
    await _signedIn(s);
    // On the short keypad it is under More.
    final change = find.bySemanticsLabel(RegExp('Change caller ID'));
    if (change.evaluate().isEmpty) await s.tapLabel('More');
    await s.tap(change);
  }),
  IosScreen(
    'Emergency',
    atOnce: ['Call 000 now', 'Cancel'],
    atOnceLarge: ['Call 000 now'],
    (s) async {
      await _signedIn(s);
      unawaited(
        showEmergencySheet(s.tester.element(find.byType(KeypadScreen)), '000'),
      );
      await s.settle();
    },
  ),
  IosScreen('Emergency, no dialler', (s) async {
    await s.start(
      (e) => appUnderTest(engine: e, phone: FakePhone(hasDialler: false)),
    );
    unawaited(
      showEmergencySheet(s.tester.element(find.byType(KeypadScreen)), '000'),
    );
    await s.settle();
  }),
  IosScreen('Keypad, matches', heading: false, (s) async {
    await _signedIn(s);
    s.container.read(dialledProvider.notifier).set('0491');
    await s.settle();
  }),
  IosScreen('Keypad, More', heading: false, (s) async {
    await _signedIn(s, notConnected: true);
    final more = find.bySemanticsLabel('More');
    // Only the short keypad has it.
    if (more.evaluate().isNotEmpty) await s.tap(more);
  }),
  IosScreen('Full-screen calls', androidOnly: true, (s) async {
    await _signedIn(s);
    unawaited(showFullScreenSheet(s.tester.element(find.byType(KeypadScreen))));
    await s.settle();
  }),
  IosScreen('Turn on notifications', iosOnly: true, (s) async {
    await _signedIn(s);
    unawaited(showAlertsSheet(s.tester.element(find.byType(KeypadScreen))));
    await s.settle();
  }),
  IosScreen('Microphone, an answer lost', iosOnly: true, (s) async {
    await _signedIn(s);
    unawaited(showLostAnswerSheet(s.tester.element(find.byType(KeypadScreen))));
    await s.settle();
  }),
  IosScreen("The call didn't connect", iosOnly: true, (s) async {
    await _signedIn(s);
    unawaited(
      showNotConnectedSheet(s.tester.element(find.byType(KeypadScreen))),
    );
    await s.settle();
  }),
  IosScreen('Microphone', (s) async {
    await _signedIn(s, mic: FakeMic(granted: false, grantOnRequest: false));
    s.container.read(dialledProvider.notifier).set('0491570737');
    await s.settle();
    await s.tapLabel('Call');
    await s.tapLabel('Call from my desk phone instead');
  }),

  // Calls.
  IosScreen(
    'Incoming',
    atOnce: ['Westgate Supplies', 'Decline', 'To voicemail', 'Answer'],
    atOnceLarge: ['Westgate Supplies', 'Decline', 'Answer'],
    ink: true,
    phoneWidth: true,
    (s) async {
      await _signedIn(s);
      await s.incoming();
    },
  ),
  IosScreen('Incoming, long names', ink: true, phoneWidth: true, (s) async {
    await _signedIn(s);
    await s.incoming(name: longName, info: _long);
  }),
  IosScreen('In call, calling', ink: true, (s) async {
    await _signedIn(s);
    await s.tester.runAsync(() => s.engine!.call('0491570737'));
    await s.settle();
  }),
  IosScreen(
    'In call',
    atOnce: _controls,
    atOnceLarge: ['Hang up'],
    ink: true,
    _call,
  ),
  IosScreen(
    'In call, answered and not here yet',
    iosOnly: true,
    atOnce: ['Incoming call', 'Mute', 'Add call', 'Hang up'],
    atOnceLarge: ['Incoming call', 'Hang up'],
    ink: true,
    _answered,
  ),
  IosScreen(
    'In call, another answered and not here yet',
    iosOnly: true,
    atOnce: _controls,
    atOnceLarge: ['Hang up'],
    ink: true,
    (s) async {
      await _answered(s);
      await s.incoming(name: 'Westgate Supplies');
      await s.answer();
    },
  ),
  IosScreen('In call, long names', ink: true, (s) async {
    await _call(s, name: longName, info: _long);
  }),
  IosScreen(
    'In call, keypad',
    atOnce: ['Hash', 'Hide keypad', 'Hang up'],
    atOnceLarge: ['Hang up'],
    ink: true,
    (s) async {
      await _call(s);
      await s.tap(s.inCall('Keypad'));
      for (final k in ['1', '9', 'Hash']) {
        await s.tap(s.inCall(k));
      }
    },
  ),
  IosScreen('In call, two calls', ink: true, (s) async {
    await _call(s, name: longName);
    await s.tester.runAsync(() async {
      await s.engine!.hold(s.engine!.activeCalls.first.id);
      await s.engine!.call('0491570737');
    });
    await s.settle();
  }),
  IosScreen('In call, merged', ink: true, (s) async {
    await _call(s, name: longName);
    await s.tester.runAsync(() async {
      final first = s.engine!.activeCalls.first.id;
      await s.engine!.hold(first);
      final second = await s.engine!.call('0491570737');
      s.engine!.remoteAnswer(second);
    });
    await s.settle();
    await s.tap(s.inCall('Merge'));
  }),
  IosScreen('Audio route sheet', heading: false, ink: true, (s) async {
    await _call(s);
    s.engine!.simulateAudioDevices({
      AudioRoute.earpiece,
      AudioRoute.speaker,
      AudioRoute.bluetooth,
    }, route: AudioRoute.bluetooth);
    await s.settle();
    await s.tap(s.inCall('Audio: Bluetooth'));
  }),
  IosScreen('Transfer', ink: true, phoneWidth: true, (s) async {
    await _call(s, name: longName);
    await s.tap(s.inCall('Transfer'));
    await s.tap(find.bySemanticsLabel(RegExp('^Mia Rossi, ')));
  }),

  // Recents.
  IosScreen('Recents', (s) async {
    await _signedIn(s);
    await s.go(Routes.recents);
  }),
  IosScreen('Call details', (s) async {
    await _signedIn(s);
    await s.go(Routes.recents);
    s.container
        .read(pickedRecentProvider.notifier)
        .pick(
          fx.history.firstWhere((h) => h['voicemailId'] != null)['id']!
              as String,
        );
    await s.settle();
  }),
  IosScreen('Voicemail', (s) async {
    await _signedIn(s);
    await s.go(Routes.recents);
    s.container
        .read(recentsFilterProvider.notifier)
        .set(RecentsFilter.voicemail);
    await s.settle();
  }),
  IosScreen('Delete voicemail', (s) async {
    await _signedIn(s);
    await s.go(Routes.recents);
    s.container
        .read(recentsFilterProvider.notifier)
        .set(RecentsFilter.voicemail);
    await s.settle();
    await s.tapLabel('Delete');
  }),
  IosScreen('Greeting', phoneWidth: true, (s) async {
    await _signedIn(s);
    await s.go(Routes.greeting);
  }),
  IosScreen('Record greeting', (s) async {
    await _signedIn(s);
    await s.go(Routes.greeting);
    await s.tapLabel(RegExp('^Record'));
    await s.tapLabel('Stop');
  }),

  // Contacts.
  IosScreen('Colleagues', (s) => _contacts(s, ContactsTab.colleagues)),
  IosScreen('Teams', (s) async {
    await _contacts(s, ContactsTab.teams);
    s.container
        .read(contactsOpenTeamsProvider.notifier)
        .toggle(fx.teams.first['id']! as String);
    await s.settle();
  }),
  IosScreen('Phone contacts', (s) => _contacts(s, ContactsTab.phone)),
  IosScreen('Phone contacts, refused', (s) async {
    await s.start(
      (e) => appUnderTest(
        engine: e,
        clock: () => iosNow,
        phoneSource: FixedPhoneContacts(
          const [],
          granted: false,
          grantOnRequest: false,
        ),
      ),
    );
    await s.go(Routes.contacts);
    s.container.read(contactsTabProvider.notifier).set(ContactsTab.phone);
    await s.container.read(phoneAccessProvider.notifier).onTabOpened();
    await s.settle();
  }),
  IosScreen('Colleague', (s) async {
    await _contacts(s, ContactsTab.colleagues);
    await s.tap(find.text('Mia Rossi'));
  }),
  IosScreen('Phone contact', (s) async {
    await _contacts(s, ContactsTab.phone);
    await s.tap(find.text(longName));
  }),

  // Messages.
  IosScreen('Messages', (s) async {
    await _signedIn(s);
    await s.go(Routes.messages);
  }),
  IosScreen('Conversation', (s) async {
    await _signedIn(s);
    await s.go(Routes.messages);
    await s.tap(find.text('Olivia Chen'));
    await s.tester.enterText(find.byType(TextField), 'On my way now');
    FocusManager.instance.primaryFocus?.unfocus();
    await s.settle();
  }),
  IosScreen('New message', phoneWidth: true, (s) async {
    await _signedIn(s);
    await s.go(Routes.messages);
    await s.push('/new-message');
    await s.tester.enterText(find.byType(TextField).first, '0491570737');
    await s.tester.enterText(find.byType(TextField).last, 'On my way now');
    FocusManager.instance.primaryFocus?.unfocus();
    await s.settle();
  }),

  // Me.
  IosScreen('Me', phoneWidth: true, (s) async {
    await _signedIn(s);
    await s.go(Routes.me);
  }),
  IosScreen("When I don't answer", phoneWidth: true, (s) async {
    await _signedIn(s);
    await s.go('/me/call-settings');
  }),
  IosScreen('Recordings', phoneWidth: true, (s) async {
    await _signedIn(s);
    await s.go('/me/recordings');
  }),
  IosScreen('Signed-in devices', phoneWidth: true, (s) async {
    await _signedIn(s);
    await s.go('/me/devices');
  }),
  IosScreen('Ask to delete my account', phoneWidth: true, (s) async {
    await _signedIn(s);
    await s.go('/me/delete-account');
  }),
  IosScreen('Sign out another device', (s) async {
    await _signedIn(s);
    await s.go('/me/devices');
    await s.tap(find.text('Sign out'));
  }),
  IosScreen('Do not disturb sheet', (s) async {
    await _signedIn(s);
    await s.go(Routes.me);
    await s.tapLabel('Do not disturb');
  }),
  IosScreen('Office hours sheet', (s) async {
    await _signedIn(s);
    await s.go(Routes.me);
    await s.tapLabel('Change');
  }),
  IosScreen('Sign out', (s) async {
    await _signedIn(s);
    await s.go(Routes.me);
    await s.tapLabel('Sign out');
  }),
  IosScreen('Open source licences', (s) async {
    await _signedIn(s);
    await s.go(Routes.me);
    await s.tapLabel('Open source licences');
  }),
];
