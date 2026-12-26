// Two people on one phone: what the first one saw is never shown to the second,
// not even while the second one's own lists are still on their way.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/features/me/me_data.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/call_fakes.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  late ProviderContainer c;
  late StreamController<ServerEvent> stream;

  /// Only the first person's requests are answered: the second one's lists are
  /// still loading.
  Object? forFirst(SeenRequest r, Object? answer) =>
      r.headers['Authorization'] == 'Bearer first'
      ? answer
      : Completer<Object?>().future;

  Future<void> signIn(String who) async {
    await c.read(authProvider.notifier).completeWithQr(who);
    expect(c.read(authProvider), isA<SignedIn>());
    expect(c.read(accessTokenProvider), who);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    stream = StreamController<ServerEvent>.broadcast();
    addTearDown(stream.close);
    final live = LiveEvents(
      connect: () => stream.stream,
      poll: (_) async => (items: null, etag: null),
      refreshToken: () async => true,
    );
    final api = FakeApi({
      'POST /auth/qr/complete': (r) {
        final who = r.body.contains('first') ? 'first' : 'second';
        return {
          'accessToken': who,
          'accessExpiresAt': '2026-12-23T01:00:00Z',
          'refreshToken': 'r-$who',
          'refreshExpiresAt': '2027-01-23T01:00:00Z',
          'deviceId': 'd-$who',
          'me': {
            ...fx.me(status: 'available'),
            'badges': {'recents': 0, 'messages': 0},
          },
        };
      },
      'POST /devices/me/sign-out': (_) => null,
      'GET /me': (r) => forFirst(r, fx.me(status: 'available')),
      'GET /me/caller-ids': (r) => forFirst(r, fx.callerIds),
      'GET /me/devices': (r) => forFirst(r, fx.devices),
      'GET /history': (r) => forFirst(r, {
        'items': fx.history,
        'counts': {'missed': 1, 'voicemail': 1},
      }),
      'GET /voicemail/boxes': (r) => forFirst(r, fx.voicemailBoxes),
      'GET /voicemail/messages': (r) => forFirst(r, {'items': fx.voicemails}),
      'GET /messages/threads': (r) =>
          forFirst(r, {'items': fx.threads, 'unreadTotal': 1}),
      'GET /directory/colleagues': (r) =>
          forFirst(r, fixtureDirectory().toJson()),
      'GET /directory/shared-contacts': (r) => forFirst(r, fx.sharedContacts),
      'GET /recordings': (r) => forFirst(r, {'items': fx.recordings}),
    });
    c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
        phoneContactsSourceProvider.overrideWithValue(FixedPhoneContacts([])),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
        liveEventsProvider.overrideWithValue(live),
        apiConfigProvider.overrideWithValue(
          const ApiConfig(
            baseUrl: 'http://127.0.0.1:9/app/v1',
            platform: 'ios',
            appVersion: '1.0.0',
          ),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.read(authProvider);
    await pumpEventQueue();
    await signIn('first');
  });

  /// The lists a person opens, each with how many entries it holds now.
  final lists = <String, int? Function()>{
    'Recents': () =>
        c.read(historyProvider(RecentsFilter.all)).value?.items.length,
    'voicemail': () => c.read(voicemailMessagesProvider(null)).value?.length,
    'voicemail boxes': () => c.read(voicemailBoxesProvider).value?.length,
    'conversations': () => c.read(threadsProvider(null)).value?.items.length,
    'colleagues': () => c.read(colleaguesProvider).value?.length,
    'shared phonebook': () => c.read(sharedContactsProvider).value?.length,
    'my own page': () => c.read(meProvider).value?.name.length,
    'calls with a number': () =>
        c.read(callsWithProvider('+61491570737')).value?.length,
    'caller IDs': () => c.read(callerIdsProvider).value?.length,
    'recordings': () => c.read(recordingsProvider).value?.length,
    'devices': () => c.read(devicesProvider).value?.length,
  };

  Future<void> firstLooks() async {
    // Pages that are open until they have their answer.
    final open = [
      c.listen(recordingsProvider, (_, _) {}),
      c.listen(devicesProvider, (_, _) {}),
    ];
    for (final l in lists.values) {
      l();
    }
    await pumpEventQueue(times: 50);
    for (final page in open) {
      page.close();
    }
    for (final MapEntry(:key, :value) in lists.entries) {
      expect(value() ?? 0, greaterThan(0), reason: key);
    }
  }

  test('a list the first person opened is empty for the second', () async {
    await firstLooks();
    await c.read(authProvider.notifier).signOut();
    await signIn('second');
    final left = [
      for (final MapEntry(:key, :value) in lists.entries)
        if ((value() ?? 0) > 0) key,
    ];
    expect(left, isEmpty);
    await pumpEventQueue();
    final later = [
      for (final MapEntry(:key, :value) in lists.entries)
        if ((value() ?? 0) > 0) key,
    ];
    expect(later, isEmpty);
  });

  test('every provider that fetches for a person is one sign-out empties', () {
    final loose = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final text = f.readAsStringSync();
      for (final m in RegExp(
        r'ref\s*\.watch\(accessTokenProvider\) == null',
      ).allMatches(text)) {
        final from = text.lastIndexOf('\nfinal ', m.start) + 7;
        final end = text.indexOf('\nfinal ', m.end);
        final body = text.substring(from, end < 0 ? text.length : end);
        // AccountCache lets go of it, or AuthController asks it again.
        if (body.contains(RegExp(r'ref\s*\.keep(ForAccount|OnceAnswered)\('))) {
          continue;
        }
        loose.add(body.split(' ').first);
      }
    }
    expect(loose, ['callerIdsProvider']);
  });

  test("the first person's badges don't show for the second", () async {
    c.listen(liveBadgesProvider, (_, _) {});
    c.read(liveEventsProvider).resume();
    await pumpEventQueue();
    stream.add(const ServerEvent('badges', {'recents': 4, 'messages': 3}));
    await pumpEventQueue();
    expect(c.read(shellStatusProvider).recentsBadge, 4);
    await c.read(authProvider.notifier).signOut();
    await signIn('second');
    final s = c.read(shellStatusProvider);
    expect((s.recentsBadge, s.messagesBadge), (0, 0));
    expect(c.read(myStatusProvider), isNull);
  });

  test("a filter the first person picked isn't the second's", () async {
    c.read(voicemailBoxProvider.notifier).set('box-first');
    c.read(messagesLineProvider.notifier).set('line-first');
    c.read(openVoicemailProvider.notifier).set('message-first');
    c.read(recentsFilterProvider.notifier).set(RecentsFilter.voicemail);
    await c.read(authProvider.notifier).signOut();
    await signIn('second');
    expect(c.read(voicemailBoxProvider), isNull);
    expect(c.read(messagesLineProvider), isNull);
    expect(c.read(openVoicemailProvider), isNull);
    expect(c.read(recentsFilterProvider), RecentsFilter.all);
  });
}
