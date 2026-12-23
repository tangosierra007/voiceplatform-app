// Small paths around the engine and sign-in: the notification screen requests
// with the liblinphone engine when its platform side has nothing to say, a
// failed email link's notice, the newest incoming call for the full-screen
// check, and a few value types. Fakes and channels in memory only.
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/auth/links.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/full_screen_access.dart';
import 'package:voiceplatform_app/features/messages/messages_data.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/shell/shell_status.dart';
import 'package:vp_linphone/vp_linphone.dart';

import '../support/fake_api.dart';
import '../support/fakes.dart';

/// The email link's completion answered with [failure].
class _LinkAuth extends ScriptedAuth {
  _LinkAuth(super.initial, this.failure);
  final SignInFailure? failure;
  final links = <String>[];

  @override
  Future<void> completeWithLink(String requestId, String linkToken) async {
    links.add('$requestId/$linkToken');
    final f = failure;
    if (f != null) throw f;
  }
}

ProviderContainer _container(WidgetTester t) =>
    ProviderScope.containerOf(t.element(find.byType(SignInLinkListener)));

Map<String, Object?> _entry(String id, String at, String direction) => {
  'id': id,
  'at': at,
  'direction': direction,
  'outcome': 'answered',
  'number': '202',
  'durationSeconds': 30,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('screen requests with the liblinphone engine', () {
    test(
      'a cold start with nothing to take, or a platform that fails: none',
      () async {
        final c = ProviderContainer(
          overrides: [callEngineProvider.overrideWithValue(VpLinphoneEngine())],
        );
        addTearDown(c.dispose);
        final ui = c.read(engineUiProvider);
        expect(ui.requests, isA<Stream<VpUiRequest>>());
        // No platform side answers in a test: the take fails, and is none.
        expect(await ui.take(), isNull);
      },
    );
  });

  group('sign-in notices', () {
    test('a failure names only its code', () {
      expect(
        '${const SignInFailure('That link has expired.', code: 'link_expired')}',
        'SignInFailure(link_expired)',
      );
    });

    test('a notice shows on AppSignIn, never over a signed-in app', () {
      final out = ScriptedAuth(const NotSignedIn());
      final c = ProviderContainer(
        overrides: [authProvider.overrideWith(() => out)],
      );
      addTearDown(c.dispose);
      c.read(authProvider.notifier).showNotice('Try the link again.');
      expect(
        (c.read(authProvider) as NotSignedIn).notice,
        'Try the link again.',
      );

      final inside = ScriptedAuth(const SignedIn('d1'));
      final d = ProviderContainer(
        overrides: [authProvider.overrideWith(() => inside)],
      );
      addTearDown(d.dispose);
      d.read(authProvider.notifier).showNotice('Try the link again.');
      expect(d.read(authProvider), isA<SignedIn>());
    });

    test('the links come from the phone by default (not listened to here)', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(incomingLinksProvider), isA<Stream<Uri>>());
    });

    Future<_LinkAuth> listen(
      WidgetTester t,
      SignInFailure? failure,
      List<Uri> links,
    ) async {
      final auth = _LinkAuth(const NotSignedIn(), failure);
      final stream = StreamController<Uri>();
      addTearDown(stream.close);
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith(() => auth),
            incomingLinksProvider.overrideWithValue(stream.stream),
          ],
          child: const SignInLinkListener(child: SizedBox()),
        ),
      );
      links.forEach(stream.add);
      await t.pump();
      await t.pump();
      return auth;
    }

    final email = Uri.parse('https://portal.example/app/signin/r1/tok1');

    testWidgets('a link that fails with words shows them', (t) async {
      final auth = await listen(
        t,
        const SignInFailure('That link has expired.', code: 'link_expired'),
        [email],
      );
      expect(auth.links, ['r1/tok1']);
      final state = _container(t).read(authProvider);
      expect(state, isA<NotSignedIn>());
      expect((state as NotSignedIn).notice, 'That link has expired.');
    });

    testWidgets("another phone's link says nothing here", (t) async {
      final auth = await listen(
        t,
        const SignInFailure(SignInFailure.notThisPhone, code: 'not_this_phone'),
        [email],
      );
      expect(auth.links, ['r1/tok1']);
      expect((_container(t).read(authProvider) as NotSignedIn).notice, isNull);
    });

    testWidgets('a link that is not a sign-in link is ignored', (t) async {
      final auth = await listen(t, null, [
        Uri.parse('https://portal.example/app/other'),
      ]);
      expect(auth.links, isEmpty);
    });
  });

  test('the newest incoming call: outgoing calls are skipped', () async {
    final api = FakeApi({
      'GET /history': (_) => {
        'items': [
          _entry('h1', '2026-12-23T09:00:00.000Z', 'outgoing'),
          _entry('h2', '2026-12-23T08:00:00.000Z', 'incoming'),
          _entry('h3', '2026-12-23T08:30:00.000Z', 'incoming'),
          _entry('h4', '2026-12-23T07:00:00.000Z', 'incoming'),
        ],
        'counts': {'missed': 0, 'voicemail': 0},
      },
    });
    final c = ProviderContainer(
      overrides: [
        dioProvider.overrideWithValue(
          Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
            ..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    final latest = await c.read(latestIncomingCallProvider)();
    expect(latest, DateTime.utc(2026, 12, 23, 8, 30));
    expect(api.requests.single.uri.queryParameters['limit'], '10');
  });

  test('two equal shell states hash alike', () {
    const a = ShellStatus(recentsBadge: 2, messagesBadge: 1, hasSmsLine: true);
    const b = ShellStatus(recentsBadge: 2, messagesBadge: 1, hasSmsLine: true);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a == const ShellStatus(recentsBadge: 3), isFalse);
  });

  test('characters left in the current text part', () {
    final one = smsCount('Running late, there in 10');
    expect(one.parts, 1);
    expect(one.left, one.perPart - one.units);
    final two = smsCount('x' * 161);
    expect(two.parts, 2);
    expect(two.left, 2 * 153 - 161);
  });
}
