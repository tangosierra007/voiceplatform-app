// Review of the lists that load older items: what a search for one costs, and that
// it ends.
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/features/recents/recents_data.dart';
import 'package:voiceplatform_app/net/api.dart';

import '../../tool/mock_server/paging.dart';
import '../support/fake_api.dart';

class _Token extends AccessTokenNotifier {
  @override
  String? build() => 't';
}

Row message(int n) => {
  'id': 'v$n',
  'boxId': 'b',
  'boxName': 'Mine',
  'at': DateTime.utc(2026).add(Duration(minutes: n)).toIso8601String(),
  'number': '+61491570006',
  'durationSeconds': 9,
  'heard': false,
};

void main() {
  late List<Row> messages;
  late List<String?> asked;
  late ProviderContainer c;
  Completer<void>? hold;
  final box = loadedVoicemailProvider(null);
  final first = voicemailMessagesProvider(null);

  setUp(() async {
    messages = [for (var n = 480; n > 0; n--) message(n)];
    asked = [];
    hold = null;
    c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        accessTokenProvider.overrideWith(_Token.new),
        dioProvider.overrideWithValue(
          Dio(BaseOptions(baseUrl: 'http://127.0.0.1:9/app/v1'))
            ..httpClientAdapter = FakeApi({
              'GET /voicemail/messages': (r) async {
                final before = r.uri.queryParameters['before'];
                asked.add(before);
                if (before != null) await hold?.future;
                final page = pageOf(messages, before: before, by: By.position)!;
                return {'items': page.items, 'nextBefore': ?page.next};
              },
            }),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(box, (_, _) {});
    await c.read(first.future);
  });

  final long = DateTime.utc(2000);

  test(
    'a voicemail looked for as the person signs out: the search ends',
    () async {
      hold = Completer();
      final found = c
          .read(box.notifier)
          .find((m) => m.id == 'nowhere', since: long);
      await pumpEventQueue();
      c.read(accessTokenProvider.notifier).set(null);
      hold!.complete();
      expect(await found.timeout(const Duration(seconds: 5)), isNull);
    },
  );

  test("a call's voicemail that was deleted is looked for no further back than "
      'the call, and not again after each refresh', () async {
    messages.removeWhere((m) => m['id'] == 'v400');
    final gone = callVoicemailProvider((
      id: 'v400',
      call: DateTime.utc(2026).add(const Duration(minutes: 399)),
    ));
    asked.clear();
    final sub = c.listen(gone, (_, _) {});
    expect(await c.read(gone.future), isNull);
    expect(asked, hasLength(1));
    sub.close();
    for (var i = 0; i < 3; i++) {
      asked.clear();
      c.invalidate(first);
      await c.read(first.future);
      final sub = c.listen(gone, (_, _) {});
      expect(await c.read(gone.future), isNull);
      sub.close();
      expect(asked, [null]);
    }
  });

  test('and one that is there is found on its page', () async {
    final there = callVoicemailProvider((
      id: 'v300',
      call: DateTime.utc(2026).add(const Duration(minutes: 299)),
    ));
    asked.clear();
    c.listen(there, (_, _) {});
    expect((await c.read(there.future))?.id, 'v300');
    expect(asked, hasLength(3));
  });
}
