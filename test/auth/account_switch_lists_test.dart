// FU463: after a sign-out and a sign-in as someone else, no list shows the
// last person's items: not while the new account's first answer is on its
// way, and not after it failed.
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_matches.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

const tokenA = 'token-a';
const tokenB = 'token-b';

/// A list as a screen reads it: its value, and its future to wait on.
typedef ListRead = ({
  String name,
  ProviderListenable<AsyncValue<Object?>> value,
  ProviderListenable<Future<Object?>> future,
});

void main() {
  late ProviderContainer c;
  late Completer<void> releaseB;
  late StreamController<ServerEvent> events;
  final threadId = fixtureThreads().items.first.id;
  final number = fixtureHistory().items.first.number;

  final lists = <ListRead>[
    (
      name: 'Recents All',
      value: historyProvider(RecentsFilter.all),
      future: historyProvider(RecentsFilter.all).future,
    ),
    (
      name: 'Recents Missed',
      value: historyProvider(RecentsFilter.missed),
      future: historyProvider(RecentsFilter.missed).future,
    ),
    (
      name: 'calls with a number',
      value: callsWithProvider(number),
      future: callsWithProvider(number).future,
    ),
    (
      name: 'voicemail boxes',
      value: voicemailBoxesProvider,
      future: voicemailBoxesProvider.future,
    ),
    (
      name: 'voicemail messages',
      value: voicemailMessagesProvider(null),
      future: voicemailMessagesProvider(null).future,
    ),
    (
      name: 'SMS lines',
      value: smsLinesProvider,
      future: smsLinesProvider.future,
    ),
    (
      name: 'Messages threads',
      value: threadsProvider(null),
      future: threadsProvider(null).future,
    ),
    (
      name: 'a thread\'s messages',
      value: threadMessagesProvider(threadId),
      future: threadMessagesProvider(threadId).future,
    ),
    (
      name: 'colleague directory',
      value: colleagueDirectoryProvider,
      future: colleagueDirectoryProvider.future,
    ),
    (
      name: 'colleagues',
      value: colleaguesProvider,
      future: colleaguesProvider.future,
    ),
    (name: 'teams', value: teamsProvider, future: teamsProvider.future),
    (
      name: 'shared contacts',
      value: sharedContactsProvider,
      future: sharedContactsProvider.future,
    ),
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    releaseB = Completer<void>();
    events = StreamController<ServerEvent>.broadcast();
    addTearDown(events.close);

    // Account A gets its lists. Anyone else waits for [releaseB], then gets a
    // 503: the next account's first answer, on its way, then failed.
    Object? forA(SeenRequest r, Object? Function() body) =>
        r.headers['Authorization'] == 'Bearer $tokenA'
        ? body()
        : releaseB.future.then(
            (_) => (503, const {'error': 'unavailable', 'message': 'Later'}),
          );
    final api = FakeApi({
      'GET /history': (r) => forA(
        r,
        () => fixtureHistory(filter: r.uri.queryParameters['filter'] ?? 'all'),
      ),
      'GET /voicemail/boxes': (r) => forA(r, fixtureBoxes),
      'GET /voicemail/messages': (r) =>
          forA(r, () => {'items': fixtureVoicemails()}),
      'GET /messages/lines': (r) => forA(r, fixtureLines),
      'GET /messages/threads': (r) => forA(r, fixtureThreads),
      'GET /messages/threads/$threadId/messages': (r) =>
          forA(r, () => {'items': fixtureThreadMessages(threadId)}),
      'GET /directory/colleagues': (r) => forA(r, fixtureDirectory),
      'GET /directory/teams': (r) => forA(r, fixtureTeams),
      'GET /directory/shared-contacts': (r) => forA(r, fixtureShared),
    });

    c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        liveEventsProvider.overrideWithValue(
          LiveEvents(
            connect: () => events.stream,
            poll: (_) async => (items: null, etag: null),
          ),
        ),
        dioProvider.overrideWith(
          (ref) => Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
            ..httpClientAdapter = api
            ..interceptors.add(
              AppHeadersInterceptor(
                appHeader: 'android/1.0.0',
                accessToken: () => ref.read(accessTokenProvider),
              ),
            ),
        ),
      ],
    );
    addTearDown(c.dispose);
    // Let the controller read the (empty) store.
    c.read(authProvider);
    await pumpEventQueue();
  });

  AuthController auth() => c.read(authProvider.notifier);
  void signIn(String token) => c.read(accessTokenProvider.notifier).set(token);

  /// A screen showing [l] until its answer is in, then going away.
  Future<void> showAndLeave(ListRead l) async {
    final sub = c.listen(l.value, (_, _) {});
    await c.read(l.future);
    expect(c.read(l.value).value, isNotNull, reason: '${l.name}: A sees it');
    sub.close();
    await pumpEventQueue();
  }

  /// The lists whose value is set (it can only be A's: B's never answers).
  List<String> withAValue() => [
    for (final l in lists)
      if (c.read(l.value).value != null) l.name,
  ];

  test('lists A saw and left are empty for B while B loads, and after '
      'B\'s first answer fails', () async {
    signIn(tokenA);
    for (final l in lists) {
      await showAndLeave(l);
    }

    await auth().signOutLocally();
    await pumpEventQueue();
    signIn(tokenB);
    final subs = [for (final l in lists) c.listen(l.value, (_, _) {})];
    await pumpEventQueue();
    expect(withAValue(), isEmpty, reason: 'while B\'s answers are on the way');

    releaseB.complete();
    await pumpEventQueue();
    expect(withAValue(), isEmpty, reason: 'after B\'s answers failed');
    for (final l in lists) {
      expect(c.read(l.value).hasError, isTrue, reason: '${l.name}: B failed');
    }
    for (final s in subs) {
      s.close();
    }
  });

  test('lists held by presence, the contact matcher and the keypad matches '
      'are dropped too', () async {
    signIn(tokenA);
    final ext = fixtureColleagues().first.extensionValue;
    final held = [
      c.listen(presenceProvider, (_, _) {}),
      c.listen(contactMatcherProvider, (_, _) {}),
      c.listen(keypadMatchesProvider(ext), (_, _) {}),
    ];
    for (final l in lists) {
      await showAndLeave(l);
    }
    expect(c.read(contactMatcherProvider).match(ext), isNotNull);
    expect(c.read(presenceProvider), isNotEmpty);
    for (final s in held) {
      s.close();
    }
    await pumpEventQueue();

    await auth().signOutLocally();
    await pumpEventQueue();
    signIn(tokenB);
    final subs = [
      for (final l in lists) c.listen(l.value, (_, _) {}),
      c.listen(presenceProvider, (_, _) {}),
      c.listen(contactMatcherProvider, (_, _) {}),
      c.listen(keypadMatchesProvider(ext), (_, _) {}),
    ];
    await pumpEventQueue();
    expect(withAValue(), isEmpty);
    expect(c.read(contactMatcherProvider).match(ext), isNull);
    expect(c.read(presenceProvider), isEmpty);
    expect(c.read(keypadMatchesProvider(ext)), isEmpty);
    for (final s in subs) {
      s.close();
    }
  });

  test(
    'a list on screen through the sign-out never shows A\'s items to B',
    () async {
      signIn(tokenA);
      final all = lists.first;
      final seen = <Object?>[];
      final sub = c.listen<AsyncValue<Object?>>(
        all.value,
        (_, v) => seen.add(v.value),
      );
      await c.read(all.future);
      final aItems = c.read(all.value).value;

      await auth().signOutLocally();
      await pumpEventQueue();
      seen.clear();
      signIn(tokenB);
      await pumpEventQueue();
      releaseB.complete();
      await pumpEventQueue();
      expect(c.read(all.value).hasError, isTrue);
      expect(seen.where((v) => identical(v, aItems)), isEmpty);
      sub.close();
    },
  );

  test('sign-out resets the picked line, box and message, the Recents '
      'filter, the live badges and pending voicemail changes', () async {
    signIn(tokenA);
    final listening = [
      c.listen(liveBadgesProvider, (_, _) {}),
      c.listen(voicemailPendingProvider, (_, _) {}),
    ];
    c.read(liveEventsProvider).resume();
    await pumpEventQueue();
    events.add(const ServerEvent('badges', {'recents': 4, 'messages': 3}));
    await pumpEventQueue();
    c.read(messagesLineProvider.notifier).set('line-a');
    c.read(voicemailBoxProvider.notifier).set('box-a');
    c.read(openVoicemailProvider.notifier).set('vm-a');
    c.read(recentsFilterProvider.notifier).set(RecentsFilter.missed);
    c.read(voicemailPendingProvider.notifier).add('vm-a', 'box-a', -1);
    expect(c.read(liveBadgesProvider)?.recents, 4);
    expect(c.read(voicemailPendingProvider), isNotEmpty);

    await auth().signOutLocally();
    await pumpEventQueue();
    signIn(tokenB);
    expect(c.read(messagesLineProvider), isNull);
    expect(c.read(voicemailBoxProvider), isNull);
    expect(c.read(openVoicemailProvider), isNull);
    expect(c.read(recentsFilterProvider), RecentsFilter.all);
    expect(c.read(liveBadgesProvider), isNull);
    expect(c.read(voicemailPendingProvider), isEmpty);
    for (final s in listening) {
      s.close();
    }
    c.read(liveEventsProvider).pause();
  });
}
