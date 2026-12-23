// Which failed requests the app sends again by itself, and when.
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/net/retry.dart';

DioException _error(int? status, {String? after, bool refreshed = false}) {
  final o = RequestOptions(path: '/x');
  if (refreshed) o.extra['vp.retried'] = true;
  return DioException(
    requestOptions: o,
    response: status == null
        ? null
        : Response(
            requestOptions: o,
            statusCode: status,
            headers: Headers.fromMap({
              if (after != null) 'retry-after': [after],
            }),
          ),
  );
}

void main() {
  Duration? first(DioException e) => retryRequest(0, e);

  test('a refusal is final', () {
    for (final status in [400, 403, 404, 409, 410, 422, 426]) {
      expect(first(_error(status)), isNull, reason: '$status');
      expect(first(_error(status, after: '1')), isNull, reason: '$status');
    }
  });

  test('401: only while the refresh has not got through', () {
    expect(first(_error(401)), isNotNull);
    expect(first(_error(401, refreshed: true)), isNull);
  });

  test('no answer and a 5xx keep the usual ten tries', () {
    for (final status in [null, 500, 502, 503]) {
      expect(retryRequest(0, _error(status)), isNotNull);
      expect(retryRequest(9, _error(status)), isNotNull);
      expect(retryRequest(10, _error(status)), isNull);
    }
  });

  test('408 and 429 wait longer each time, five times', () {
    for (final status in [408, 429]) {
      expect(
        [
          for (var i = 0; i < 6; i++)
            retryRequest(i, _error(status))?.inSeconds,
        ],
        [2, 4, 8, 16, 32, null],
      );
    }
  });

  test('never sooner than Retry-After', () {
    Duration s(int n) => Duration(seconds: n);
    expect(first(_error(429, after: '30')), s(30));
    expect(first(_error(503, after: '30')), s(30));
    expect(first(_error(429, after: '1')), s(2));
    expect(first(_error(429, after: '3600')), isNull);
    expect(first(_error(429, after: 'soon')), s(2));
    final now = DateTime.utc(2026, 12, 23, 2);
    final at = HttpDate.format(now.add(s(45)));
    expect(retryRequest(0, _error(429, after: at), now: now), s(45));
  });

  // Found by the independent review. Riverpod's `.future`, which the spinner of
  // a pull down waits for, has no answer until the last try.
  test('a pull down ends within a minute or so, whatever Retry-After says', () {
    for (final status in [429, 503]) {
      for (final after in ['5', '30', '60', '300', '600']) {
        fakeAsync((async) {
          final list = FutureProvider<int>(
            (ref) async => throw _error(status, after: after),
          );
          final c = ProviderContainer(retry: retryRequest);
          var ended = false;
          c.listen(list, (_, _) {});
          c
              .read(list.future)
              .then(
                (_) {},
                onError: (Object _) {
                  ended = true;
                },
              );
          async.elapse(const Duration(seconds: 90));
          expect(ended, isTrue, reason: '$status, Retry-After: $after');
          c.dispose();
        });
      }
    }
  });

  test('the app uses it', () {
    expect(
      File('lib/main.dart').readAsStringSync(),
      contains('retry: retryRequest,'),
    );
  });
}
