// FU463: after a sign-out and a sign-in as someone else, nothing about the last
// person themselves is left either: their name, their status and its end, their
// caller IDs, the caller ID each call used, and their badge counts.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/features/me/me_data.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/net/events.dart';
import 'package:voiceplatform_app/net/live_events.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/fake_api.dart';
import '../support/fakes.dart';

/// Runs [during] while the sign-out waits for the key to go.
class _Keys extends FakeDeviceKeys {
  Future<void> Function()? during;

  @override
  Future<void> delete() async {
    await during?.call();
    await super.delete();
  }
}

void main() {
  late ProviderContainer c;
  late Completer<void> releaseB;
  late StreamController<ServerEvent> events;
  late _Keys keys;
  final dndEnd = DateTime.now().toUtc().add(const Duration(hours: 3));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    releaseB = Completer<void>();
    events = StreamController<ServerEvent>.broadcast();
    addTearDown(events.close);
    keys = _Keys();

    // The first person gets answers. The next one's are on their way, and then
    // fail.
    Object? forA(SeenRequest r, Object? body) =>
        r.headers['Authorization'] == 'Bearer first'
        ? body
        : releaseB.future.then(
            (_) => (503, const {'error': 'unavailable', 'message': 'Later'}),
          );
    final me = fx.me(status: 'dnd');
    final meOfA = {
      ...me,
      'status': {
        ...me['status']! as Map<String, Object?>,
        'dndUntil': dndEnd.toIso8601String(),
      },
    };
    final api = FakeApi({
      'POST /auth/qr/complete': (r) {
        final who = r.body.contains('first') ? 'first' : 'second';
        return {
          'accessToken': who,
          'accessExpiresAt': '2026-12-23T01:00:00Z',
          'refreshToken': 'r-$who',
          'refreshExpiresAt': '2027-01-23T01:00:00Z',
          'deviceId': 'd-$who',
          'me': fx.me(status: 'available'),
        };
      },
      'GET /me': (r) => forA(r, meOfA),
      'GET /me/caller-ids': (r) => forA(r, fx.callerIds),
    });
    c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(MemorySessionStore()),
        deviceKeysProvider.overrideWithValue(keys),
        apiConfigProvider.overrideWithValue(
          const ApiConfig(
            baseUrl: 'http://127.0.0.1:9/app/v1',
            platform: 'android',
            appVersion: '1.0.0',
          ),
        ),
        liveEventsProvider.overrideWithValue(
          LiveEvents(
            connect: () => events.stream,
            poll: (_) async => (items: null, etag: null),
          ),
        ),
        dioProvider.overrideWith(
          (ref) => buildSessionDio(ref)..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    c.read(authProvider);
    await pumpEventQueue();
    await c.read(authProvider.notifier).completeWithQr('first');
  });

  for (final onScreen in [true, false]) {
    test('the next person never sees the last one\'s name, status or caller '
        'IDs (${onScreen ? 'held by a screen' : 'read now and then'})', () async {
      if (onScreen) {
        c.listen(meProvider, (_, _) {});
        c.listen(myStatusProvider, (_, _) {});
        c.listen(dndUntilProvider, (_, _) {});
        c.listen(selectedCallerIdProvider, (_, _) {});
      }
      await c.read(meProvider.future);
      await c.read(callerIdsProvider.future);
      expect(c.read(meProvider).value?.name, isNotEmpty);
      expect(c.read(myStatusProvider), StatusStatus.dnd);
      expect(c.read(dndUntilProvider), isNotNull);
      expect(c.read(selectedCallerIdProvider), isNotNull);

      await c.read(authProvider.notifier).signOutLocally();
      await c.read(authProvider.notifier).completeWithQr('second');

      void nothing(String when) {
        expect(c.read(meProvider).value, isNull, reason: when);
        expect(c.read(myStatusProvider), isNull, reason: when);
        expect(c.read(dndUntilProvider), isNull, reason: when);
        expect(c.read(callerIdsProvider).value ?? const [], isEmpty);
        expect(c.read(selectedCallerIdProvider), isNull, reason: when);
      }

      nothing('at once');
      await pumpEventQueue();
      nothing('while the answers are on the way');
      releaseB.complete();
      await pumpEventQueue();
      nothing('after they failed');
      expect(c.read(meProvider).hasError, isTrue);
    });
  }

  test('the record of which caller ID each call used goes', () async {
    c.read(callBookProvider.notifier).usedCallerId('call-1', null);
    expect(c.read(callBookProvider).callerIds, isNotEmpty);
    await c.read(authProvider.notifier).signOutLocally();
    expect(c.read(callBookProvider).callerIds, isEmpty);
  });

  test('a badge count that arrives during the sign-out goes too', () async {
    c.listen(liveBadgesProvider, (_, _) {});
    c.read(liveEventsProvider).resume();
    await pumpEventQueue();
    keys.during = () async {
      events.add(const ServerEvent('badges', {'recents': 4, 'messages': 3}));
      await pumpEventQueue();
      expect(c.read(liveBadgesProvider)?.recents, 4);
    };
    await c.read(authProvider.notifier).signOutLocally();
    expect(c.read(liveBadgesProvider), isNull);
    c.read(liveEventsProvider).pause();
  });
}
