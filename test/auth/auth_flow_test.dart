// Sign-in, licence gating, refresh and the version gate, end to end against
// the mock server (real HTTP on a local socket), with a fake device key and
// an in-memory session store.
import 'dart:convert';
import 'dart:io' show HttpOverrides;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/pending_sign_out.dart';
import 'package:voiceplatform_app/auth/session_store.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/screens/contacts/colleague_detail.dart';
import 'package:voiceplatform_app/screens/contacts/contacts_screen.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_matches.dart';
import 'package:voiceplatform_app/screens/keypad/keypad_screen.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart';
import '../../tool/mock_server/server.dart';
import '../support/fake_api.dart';
import '../support/fakes.dart';

void main() {
  late MockServer server;
  var now = DateTime.now();
  DateTime clock() => now;

  setUpAll(() async {
    HttpOverrides.global = null;
    server = await MockServer.start(
      port: 0,
      now: clock,
      resendAfter: const Duration(seconds: 60),
      accessLifetime: const Duration(minutes: 15),
      minimumVersion: '1.0.0',
      recommendedVersion: '1.0.2',
    );
  });
  tearDownAll(() => server.close());

  late ProviderContainer c;
  late MemorySessionStore store;
  late FakeDeviceKeys keys;

  Future<ProviderContainer> make({
    String version = '1.0.0',
    List<Future<void> Function()> Function(Ref ref)? wipers,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final sp = await SharedPreferences.getInstance();
    store = MemorySessionStore();
    keys = FakeDeviceKeys();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(sp),
        sessionStoreProvider.overrideWithValue(store),
        pendingSignOutStoreProvider.overrideWithValue(
          MemoryPendingSignOutStore(),
        ),
        if (wipers != null) localDataWipersProvider.overrideWith(wipers),
        deviceKeysProvider.overrideWithValue(keys),
        clockProvider.overrideWithValue(clock),
        apiConfigProvider.overrideWithValue(
          ApiConfig(
            baseUrl: server.baseUri.toString(),
            platform: 'android',
            appVersion: version,
            deviceModel: 'Pixel 8',
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    // Let the controller read the (empty) store.
    container.read(authProvider);
    await pumpEventQueue();
    return container;
  }

  setUp(() async {
    now = DateTime.now();
    c = await make();
  });

  AuthController auth() => c.read(authProvider.notifier);

  Future<SignInFailure> failure(Future<void> f) async {
    try {
      await f;
    } on SignInFailure catch (e) {
      return e;
    }
    fail('expected a SignInFailure');
  }

  test('starts signed out with an empty store', () {
    expect(c.read(authProvider), isA<NotSignedIn>());
  });

  group('email and code', () {
    test(
      'the secret is 32 random bytes, kept in memory, and the code signs in',
      () async {
        await auth().requestEmail(SignInFixtures.advancedEmail);
        final p = c.read(pendingSignInProvider)!;
        expect(base64Url.decode(base64Url.normalize(p.secret)), hasLength(32));
        expect(p.resendAt.difference(now), const Duration(seconds: 60));
        expect(p.toString(), isNot(contains(p.secret)));

        await auth().completeWithCode(SignInFixtures.code);
        expect(c.read(authProvider), isA<SignedIn>());
        expect(c.read(accessTokenProvider), isNotNull);
        expect(c.read(pendingSignInProvider), isNull, reason: 'secret dropped');
        expect(store.session!.deviceId, uid(0x6, 1));
        expect(
          store.session.toString(),
          isNot(contains(store.session!.refreshToken)),
        );
      },
    );

    test('the session\'s own me sets the tab set before GET /me answers; '
        'sign-out forgets it', () async {
      expect(c.read(lastKnownShellProvider).hasSmsLine, isNull);
      await auth().requestEmail(SignInFixtures.advancedEmail);
      await auth().completeWithCode(SignInFixtures.code);
      // Read straight after sign-in: no /me request has answered yet.
      expect(c.read(lastKnownShellProvider).hasSmsLine, isTrue);
      final sp = c.read(sharedPreferencesProvider);
      expect(sp.getBool(LastKnownShellNotifier.storageKey), isTrue);
      await auth().signOutLocally();
      expect(c.read(lastKnownShellProvider).hasSmsLine, isNull);
      expect(sp.getKeys(), isEmpty);
    });

    test(
      'sign-out forgets the half-typed number and the picked match',
      () async {
        await auth().requestEmail(SignInFixtures.advancedEmail);
        await auth().completeWithCode(SignInFixtures.code);
        c.read(dialledProvider.notifier).set('0491570737');
        c.read(pickedMatchProvider.notifier).set((
          number: '0491570737',
          label: 'Jordan Price, Harbour Cafe',
          query: '0491',
        ));
        await auth().signOutLocally();
        expect(c.read(dialledProvider), isEmpty);
        expect(c.read(pickedMatchProvider), isNull);
      },
    );

    test('sign-out forgets every pick and list place in Recents and Contacts; '
        'the next sign-in starts with none', () async {
      await auth().requestEmail(SignInFixtures.advancedEmail);
      await auth().completeWithCode(SignInFixtures.code);
      c.read(pickedRecentProvider.notifier).pick('call-1');
      c.read(pickedColleagueProvider.notifier).pick('user-302');
      c.read(pickedTeamMemberProvider.notifier).pick('user-302');
      c.read(pickedPhoneContactProvider.notifier).pick('phone:7');
      c.read(contactsListPlacesProvider)[ContactsTab.colleagues] = 240;
      c.read(contactsOpenTeamsProvider.notifier).toggle('team-1');
      await auth().signOutLocally();
      await auth().requestEmail(SignInFixtures.advancedEmail);
      await auth().completeWithCode(SignInFixtures.code);
      expect(c.read(authProvider), isA<SignedIn>());
      expect(c.read(pickedRecentProvider), isNull);
      expect(c.read(pickedColleagueProvider), isNull);
      expect(c.read(pickedTeamMemberProvider), isNull);
      expect(c.read(pickedPhoneContactProvider), isNull);
      expect(c.read(contactsListPlacesProvider), isEmpty);
      expect(c.read(contactsOpenTeamsProvider), isEmpty);
    });

    test('a GET /me answer landing mid sign-out never brings the tab set '
        'back', () async {
      c = await make(
        wipers: (ref) => [
          // The settings wiper, as the app's own.
          () async {
            await ref.read(sharedPreferencesProvider).clear();
            ref.invalidate(lastKnownShellProvider);
          },
          // A later wiper awaiting while the token is still held, and the
          // /me answer that lands meanwhile.
          () async {
            await pumpEventQueue();
            ref
                .read(lastKnownShellProvider.notifier)
                .record(Me.fromJson(me(status: 'available')));
          },
        ],
      );
      await auth().requestEmail(SignInFixtures.advancedEmail);
      await auth().completeWithCode(SignInFixtures.code);
      final sp = c.read(sharedPreferencesProvider);
      await auth().signOutLocally();
      expect(sp.getBool(LastKnownShellNotifier.storageKey), isNull);
      expect(c.read(lastKnownShellProvider).hasSmsLine, isNull);
      // And any answer after sign-out is ignored.
      c
          .read(lastKnownShellProvider.notifier)
          .record(Me.fromJson(me(status: 'available')));
      expect(sp.getBool(LastKnownShellNotifier.storageKey), isNull);
      expect(c.read(lastKnownShellProvider).hasSmsLine, isNull);
    });

    test(
      'an unknown email gets the same 202, and no code works for it',
      () async {
        await auth().requestEmail('nobody@democo.example');
        expect(c.read(pendingSignInProvider), isNotNull);
        final e = await failure(auth().completeWithCode(SignInFixtures.code));
        expect(e.code, 'invalid_code');
        expect(c.read(authProvider), isA<NotSignedIn>());
      },
    );

    test('five wrong codes lock the request', () async {
      await auth().requestEmail(SignInFixtures.advancedEmail);
      for (var i = 4; i >= 1; i--) {
        final e = await failure(auth().completeWithCode('000000'));
        expect(e.code, 'invalid_code');
        expect(e.message, contains('$i'));
      }
      final locked = await failure(auth().completeWithCode('000000'));
      expect(locked.code, 'request_locked');
      final after = await failure(auth().completeWithCode(SignInFixtures.code));
      expect(after.code, 'request_locked');
    });

    test('a code older than 10 minutes has expired', () async {
      await auth().requestEmail(SignInFixtures.advancedEmail);
      now = now.add(const Duration(minutes: 10, seconds: 1));
      final e = await failure(auth().completeWithCode(SignInFixtures.code));
      expect(e.code, 'code_expired');
    });

    test(
      'Send again waits for resendAfterSeconds, then restarts the timer',
      () async {
        await auth().requestEmail(SignInFixtures.advancedEmail);
        final early = await failure(auth().resend());
        expect(early.code, 'rate_limited');
        now = now.add(const Duration(seconds: 61));
        await auth().resend();
        expect(
          c.read(pendingSignInProvider)!.resendAt,
          now.add(const Duration(seconds: 60)),
        );
      },
    );

    test('device_limit says so', () async {
      await auth().requestEmail(SignInFixtures.deviceLimitEmail);
      final e = await failure(auth().completeWithCode(SignInFixtures.code));
      expect(e.code, 'device_limit');
      expect(e.message, contains('Sign out a device first'));
      expect(c.read(authProvider), isA<NotSignedIn>());
    });
  });

  group('App Link', () {
    test('completes with this phone\'s request', () async {
      await auth().requestEmail(SignInFixtures.advancedEmail);
      final id = c.read(pendingSignInProvider)!.requestId;
      await auth().completeWithLink(id, SignInFixtures.linkToken);
      expect(c.read(authProvider), isA<SignedIn>());
    });

    test(
      'a link for a request this phone did not make never completes',
      () async {
        final e = await failure(
          auth().completeWithLink(uid(0x9, 1), SignInFixtures.linkToken),
        );
        expect(e.message, SignInFailure.notThisPhone);
        final s = c.read(authProvider) as NotSignedIn;
        expect(
          s.notice,
          'This sign-in link has expired or was opened after the app closed. Ask for a new one.',
        );
      },
    );
  });

  group('QR', () {
    test('signs in once; the same QR again is used', () async {
      await auth().completeWithQr(SignInFixtures.qrToken);
      expect(c.read(authProvider), isA<SignedIn>());
      await auth().signOutLocally();
      final e = await failure(auth().completeWithQr(SignInFixtures.qrToken));
      expect(e.code, 'qr_used');
    });

    test('an unknown QR has expired', () async {
      final e = await failure(auth().completeWithQr('nope'));
      expect(e.code, 'qr_expired');
    });
  });

  group('Basic (APP3)', () {
    test(
      'AppBasic with the extension; Ask my admin sends the request',
      () async {
        await auth().requestEmail(SignInFixtures.basicEmail);
        await failure(auth().completeWithCode(SignInFixtures.code));
        final s = c.read(authProvider) as LicenceRefused;
        expect(s.refusal.extensionValue, '204');
        expect(s.refusal.extensionName, 'Warehouse');
        // The mock server answers as an older platform, with no
        // tenantHasAdmin: the app keeps Ask my admin (FU56).
        expect(s.refusal.tenantHasAdmin, isNull);
        await auth().askAdminToUpgrade();
        auth().useDifferentEmail();
        expect(c.read(authProvider), isA<NotSignedIn>());
        expect(c.read(pendingSignInProvider), isNull);
      },
    );

    test('a QR for a Basic extension too', () async {
      await failure(auth().completeWithQr(SignInFixtures.qrBasicToken));
      expect(c.read(authProvider), isA<LicenceRefused>());
    });
  });

  group('refresh', () {
    Future<void> signIn() async {
      await auth().requestEmail(SignInFixtures.advancedEmail);
      await auth().completeWithCode(SignInFixtures.code);
    }

    test(
      'signs deviceId.refreshToken.timestamp with the device key and rotates',
      () async {
        await signIn();
        final before = store.session!.refreshToken;
        final access = c.read(accessTokenProvider);
        expect(await auth().refresh(), isTrue);
        final signed = keys.signed.single.split('.');
        expect(signed[0], uid(0x6, 1));
        expect(signed[1], before);
        expect(DateTime.parse(signed.sublist(2).join('.')).isUtc, isTrue);
        expect(store.session!.refreshToken, isNot(before));
        expect(c.read(accessTokenProvider), isNot(access));
      },
    );

    test(
      'reusing an old refresh token signs this phone out and clears it',
      () async {
        await signIn();
        final old = store.session!;
        expect(await auth().refresh(), isTrue);
        await store.write(old);
        expect(await auth().refresh(), isFalse);
        // AppSignedOut, with no admin named: the server revoked it.
        final s = c.read(authProvider);
        expect(s, isA<SignedOutRemotely>());
        expect((s as SignedOutRemotely).info.revokedBy, isNull);
        expect(store.session, isNull);
        expect(c.read(accessTokenProvider), isNull);
        expect(keys.deletes, 1);
      },
    );

    test('device_revoked: storage cleared, AppSignedOut says who', () async {
      await store.write(
        StoredSession(
          deviceId: uid(0x6, 1),
          refreshToken: SignInFixtures.revokedRefreshToken,
        ),
      );
      expect(await auth().refresh(), isFalse);
      final s = c.read(authProvider);
      expect(s, isA<SignedOutRemotely>());
      final info = (s as SignedOutRemotely).info;
      expect(info.revokedBy, 'Priya Shah, your admin');
      expect(info.extensionValue, '202');
      expect(info.support?.name, 'Demo Telco');
      expect(store.session, isNull);
      auth().acknowledgeSignedOut();
      expect(c.read(authProvider), isA<NotSignedIn>());
    });

    test('moved to Basic at refresh: AppBasic', () async {
      await store.write(
        StoredSession(
          deviceId: uid(0x6, 1),
          refreshToken: SignInFixtures.basicRefreshToken,
        ),
      );
      expect(await auth().refresh(), isFalse);
      expect(c.read(authProvider), isA<LicenceRefused>());
    });

    test('a 403 that is not licence_basic signs no one out', () async {
      await signIn();
      await store.write(
        StoredSession(
          deviceId: uid(0x6, 1),
          refreshToken: SignInFixtures.otherForbiddenRefreshToken,
        ),
      );
      expect(await auth().refresh(), isFalse);
      expect(c.read(authProvider), isA<SignedIn>());
      expect(
        store.session?.refreshToken,
        SignInFixtures.otherForbiddenRefreshToken,
      );
      expect(keys.deletes, 0);
    });

    test('a refresh in flight at sign-out never writes the session '
        'back', () async {
      await signIn();
      // Started first: it reads the stored session, then waits on the server.
      final inFlight = auth().refresh();
      await auth().signOutLocally();
      expect(store.session, isNull);
      expect(await inFlight, isFalse);
      expect(store.session, isNull, reason: 'not written back');
      expect(c.read(accessTokenProvider), isNull);
      expect(c.read(authProvider), isA<NotSignedIn>());
    });

    test('the refresh after a sign-in again still works', () async {
      await signIn();
      await auth().signOutLocally();
      now = now.add(const Duration(seconds: 61)); // past the email resend wait
      await signIn();
      final before = store.session!.refreshToken;
      expect(await auth().refresh(), isTrue);
      expect(store.session!.refreshToken, isNot(before));
    });

    test('account closed at refresh: signed out with the platform\'s words, '
        'not AppBasic', () async {
      final api = FakeApi({
        'POST /auth/refresh': (_) => (
          403,
          {'error': 'account_disabled', 'message': 'Your account is closed.'},
        ),
      });
      c.read(dioProvider).httpClientAdapter = api;
      await store.write(
        const StoredSession(deviceId: 'd1', refreshToken: 'r1'),
      );
      expect(await auth().refresh(), isFalse);
      final s = c.read(authProvider) as NotSignedIn;
      expect(s.notice, 'Your account is closed.');
      expect(store.session, isNull);
    });

    test('a 401 on an API call refreshes once and retries', () async {
      await signIn();
      now = now.add(const Duration(minutes: 16));
      final me = await c.read(appApiProvider).me.getMe();
      expect(me.name, 'Ava Nguyen');
      expect(keys.signed, hasLength(1));
    });

    test('a stored session restores signed in at start', () async {
      await signIn();
      final saved = store.session!;
      final c2 = await make();
      await store.write(saved);
      c2.invalidate(authProvider);
      c2.read(authProvider);
      await pumpEventQueue();
      expect(c2.read(authProvider), isA<SignedIn>());
    });
  });
}
