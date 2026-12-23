// My status set from the keypad chip: a timed Do not disturb asks for Me
// again once it has ended, and a refused change puts the old status back.
// Against an API in memory (FakeApi), with a fixed clock and fake time.
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voiceplatform_app/auth/auth.dart';
import 'package:voiceplatform_app/calls/me_state.dart';
import 'package:voiceplatform_app/net/api.dart';
import 'package:voiceplatform_app/theme/theme_preference.dart';

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/fake_api.dart';
import '../support/fakes.dart';

class _Token extends AccessTokenNotifier {
  @override
  String? build() => 't1';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 12, 23, 10);

  ProviderContainer open(FakeApi api, SharedPreferences prefs) {
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        authProvider.overrideWith(
          () => ScriptedAuth(
            const SignedIn('60000000-0000-4000-8000-000000000001'),
          ),
        ),
        accessTokenProvider.overrideWith(_Token.new),
        clockProvider.overrideWithValue(() => now),
        dioProvider.overrideWithValue(
          Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
            ..httpClientAdapter = api,
        ),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('Do not disturb for 10 minutes: Me is asked again after it ends', () {
    fakeAsync((async) {
      var meAsks = 0;
      final until = now.add(const Duration(minutes: 10));
      final api = FakeApi({
        'GET /me': (_) {
          meAsks++;
          return fx.me(status: 'available');
        },
        'PUT /me/status': (_) => {
          'status': 'dnd',
          'dndUntil': until.toIso8601String(),
        },
      });
      SharedPreferences.setMockInitialValues({});
      late SharedPreferences prefs;
      SharedPreferences.getInstance().then((p) => prefs = p);
      async.elapse(Duration.zero);
      final c = open(api, prefs);
      c.listen(meProvider, (_, _) {});
      c.listen(myStatusProvider, (_, _) {});
      async.elapse(Duration.zero);
      expect(meAsks, 1);
      expect(c.read(myStatusProvider), StatusStatus.available);

      c
          .read(myStatusProvider.notifier)
          .set(StatusInputStatus.dnd, dndUntil: until);
      async.elapse(Duration.zero);
      expect(c.read(myStatusProvider), StatusStatus.dnd);
      expect(meAsks, 1, reason: 'set here, Me is not fetched again yet');

      async.elapse(const Duration(minutes: 10));
      expect(meAsks, 1);
      async.elapse(dndEndSettle);
      async.elapse(Duration.zero);
      expect(meAsks, 2);
    });
  });

  test('a refused change puts the old status back and says so', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = FakeApi({
      'GET /me': (_) => fx.me(status: 'available'),
      'PUT /me/status': (_) => (500, {'error': 'internal', 'message': 'No'}),
    });
    final c = open(api, prefs);
    c.listen(myStatusProvider, (_, _) {});
    await c.read(meProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(myStatusProvider), StatusStatus.available);
    await expectLater(
      c.read(myStatusProvider.notifier).set(StatusInputStatus.dnd),
      throwsA(isA<DioException>()),
    );
    expect(c.read(myStatusProvider), StatusStatus.available);
  });
}
