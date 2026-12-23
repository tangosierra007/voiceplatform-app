import 'dart:io' show HttpDate, HttpException;
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_cache.dart';
import '../auth/auth.dart' show SessionInterceptor;

/// When a provider that failed is asked for again by itself, for the app's
/// [ProviderScope]. Riverpod's own rule (ten times in 40 seconds) suits a lost
/// connection. An answer that refuses the request (a 4xx) will be the same the
/// next time, so it isn't asked for again, except:
/// - 401 when the refresh didn't get through: Riverpod's rule. After a refresh
///   that did, a 401 is a refusal like any other.
/// - 408 and 429: later, and never sooner than Retry-After says.
Duration? retryRequest(int count, Object error, {DateTime? now}) {
  if (error is! DioException) return _usual(count, error);
  final res = error.response;
  final status = res?.statusCode;
  if (status == null) return _usual(count, error);

  final Duration? wait;
  if (status == 408 || status == 429) {
    wait = count < 5 ? Duration(seconds: 2 << count) : null;
  } else if (status == 401 && !SessionInterceptor.wasRefreshed(error)) {
    wait = _usual(count, error);
  } else {
    wait = status >= 400 && status < 500 ? null : _usual(count, error);
  }
  final asked = retryAfter(res!.headers.value('retry-after'), now: now);
  if (wait == null || asked == null || asked < wait) return wait;
  // The spinner of a pull down turns until the last try. No longer than a minute
  // in all, then: the next pull down or opening asks.
  return asked * (count + 1) > const Duration(minutes: 1) ? null : asked;
}

extension KeepOnceAnswered on Ref {
  /// [AccountCacheRef.keepForAccount], but only once there is an answer. For a
  /// page with nothing to pull down: a request that was refused isn't sent again
  /// by itself, so opening the page again has to.
  Future<T> keepOnceAnswered<T>(Future<T> answer) async {
    final value = await answer;
    if (mounted) keepForAccount();
    return value;
  }
}

Duration? _usual(int count, Object error) =>
    ProviderContainer.defaultRetry(count, error);

/// The header's seconds or date, or null when there is none to read.
Duration? retryAfter(String? header, {DateTime? now}) {
  if (header == null) return null;
  final seconds = int.tryParse(header.trim());
  if (seconds != null) return Duration(seconds: min(max(seconds, 0), 86400));
  try {
    final wait = HttpDate.parse(header).difference(now ?? DateTime.now());
    return wait.isNegative ? Duration.zero : wait;
  } on HttpException {
    return null;
  }
}
