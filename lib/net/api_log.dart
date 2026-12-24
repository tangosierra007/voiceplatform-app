import 'dart:collection';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:retrofit/retrofit.dart' show ParseErrorLogger;
import 'package:vp_linphone/vp_linphone.dart' show VpLinphoneEngine;

import 'api.dart' show apiConfigProvider;
import 'read_each.dart';

/// The paths of the generated client, the only ones written to the log.
/// `api_log_test.dart` fails when the client has one that isn't here.
const apiPaths = {
  '/auth/email-requests',
  '/auth/email-requests/{id}/complete',
  '/auth/email-requests/{id}/resend',
  '/auth/licence-requests',
  '/auth/qr/complete',
  '/auth/refresh',
  '/auth/sign-out',
  '/calls/via-desk-phone',
  '/config',
  '/devices/me/push-token',
  '/devices/me/sign-out',
  '/devices/me/sip-credentials',
  '/diagnostics/call-logs',
  '/directory/colleagues',
  '/directory/shared-contacts',
  '/directory/teams',
  '/events',
  '/history',
  '/history/seen',
  '/me',
  '/me/call-settings',
  '/me/caller-ids',
  '/me/devices',
  '/me/devices/{id}',
  '/me/devices/{id}/sign-out',
  '/me/office-hours',
  '/me/office-hours/{id}/override',
  '/me/status',
  '/media/{id}',
  '/messages/lines',
  '/messages/send',
  '/messages/threads',
  '/messages/threads/{id}/messages',
  '/messages/threads/{id}/read',
  '/presence',
  '/recordings',
  '/recordings/{id}/media-url',
  '/voicemail/boxes',
  '/voicemail/greetings',
  '/voicemail/greetings/{id}',
  '/voicemail/greetings/{id}/media-url',
  '/voicemail/messages',
  '/voicemail/messages/{id}/delete',
  '/voicemail/messages/{id}/media-url',
  '/voicemail/messages/{id}/read',
  '/voicemail/pin',
};

/// The answers of the client that are a list; every other one is a map. Dio
/// gives up on the wrong one before any reader sees it. Tested like [apiPaths].
const apiListAnswers = {
  'GET /directory/shared-contacts',
  'GET /directory/teams',
  'GET /me/caller-ids',
  'GET /me/devices',
  'GET /me/office-hours',
  'GET /messages/lines',
  'GET /presence',
  'GET /voicemail/boxes',
  'GET /voicemail/greetings',
};

/// The requests of someone who isn't signed in yet.
const _signingIn = {
  '/auth/email-requests',
  '/auth/email-requests/{id}/complete',
  '/auth/email-requests/{id}/resend',
  '/auth/licence-requests',
  '/auth/qr/complete',
};

/// Takes a line. After a sign-out the call log is shut until the next account
/// registers; a line with [signingIn] is kept until then.
typedef ApiLogWriter = void Function(String line, {required bool signingIn});

/// iPhone: what went wrong with the API, beside the engine's own lines in the
/// call log ("Send call logs to support"). Null elsewhere. Not for crash
/// reports: nothing here prints, and Sentry is not told.
final apiLogProvider = Provider<ApiLog?>(
  (ref) => ref.watch(apiConfigProvider).platform == 'ios'
      ? ApiLog(VpLinphoneEngine.addToCallLog)
      : null,
);

/// Writes a line for each request that fails, each answer that can't be read
/// and the entries left out of one ([readEach]). Only words this file knows, a
/// status, the platform's own error code and names and types of fields are
/// written: never a value, a message, an address, a header or the text of an
/// exception, which can hold any of them (APP4, APP9, APP12).
class ApiLog implements ParseErrorLogger {
  ApiLog(this._write);

  final ApiLogWriter _write;

  static const _started = 'vp.apiLog.started';

  /// First in the list, so that a 401 is written before the refresh it leads to.
  late final Interceptor interceptor = InterceptorsWrapper(
    onRequest: (options, handler) {
      options.extra[_started] = Stopwatch()..start();
      handler.next(options);
    },
    onResponse: (response, handler) {
      final data = response.data;
      final options = response.requestOptions;
      if (options.responseType == ResponseType.json) {
        if (data is String && data.isNotEmpty) {
          _say(options, 'not readable, not JSON');
        } else {
          final list = apiListAnswers.contains(
            '${options.method} ${_path(options.path)}',
          );
          if (data is List && !list) {
            _say(options, 'not readable, got a list, wanted a map');
          } else if (data is Map && list) {
            _say(options, 'not readable, got a map, wanted a list');
          }
          response.data = follow(data, options);
        }
      }
      handler.next(response);
    },
    onError: (e, handler) {
      final what = _failure(e);
      if (what != null) _say(e.requestOptions, what);
      handler.next(e);
    },
  );

  /// The same answer to [options], which also remembers the field last read:
  /// the one at fault when reading it fails.
  Object? follow(Object? answer, RequestOptions options) =>
      _follow(answer, _Read((what) => _say(options, what)), '');

  /// The generated client calls this for an answer it can't read.
  @override
  void logError(
    Object error,
    StackTrace stackTrace,
    RequestOptions options, {
    Response<Object?>? response,
  }) {
    final read = switch (response?.data) {
      final _FollowedMap m => m._read,
      final _FollowedList l => l._read,
      _ => null,
    };
    final at = read?.field;
    _say(
      response?.requestOptions ?? options,
      at == null
          ? 'not readable, no answer in it'
          : 'not readable, ${read!.fault(error)}',
    );
  }

  void _say(RequestOptions options, String what) {
    // Never a request that fails because of its log.
    try {
      final started = options.extra[_started];
      final took = started is Stopwatch
          ? ', ${started.elapsedMilliseconds} ms'
          : '';
      final path = _path(options.path);
      _write(
        'api: ${options.method} $path $what$took',
        signingIn: _signingIn.contains(path),
      );
    } catch (_) {}
  }

  /// The path with `{id}` for what differs. One the client doesn't have is not
  /// written at all.
  static String _path(String path) {
    final parts = path.split('?').first.split('/');
    for (final known in apiPaths) {
      final its = known.split('/');
      if (its.length != parts.length) continue;
      var same = true;
      for (var i = 0; same && i < its.length; i++) {
        same = its[i] == '{id}' || its[i] == parts[i];
      }
      if (same) return known;
    }
    return 'another address';
  }

  static final _code = RegExp(r'^[a-z_]{1,40}$');

  /// Null for a request the app gave up itself.
  static String? _failure(DioException e) {
    final res = e.response;
    if (e.error is FormatException) return 'not readable, not JSON';
    if (res != null && e.type == DioExceptionType.badResponse) {
      final body = res.data;
      final code = body is Map ? body['error'] : null;
      final known = code is String && _code.hasMatch(code) ? ' $code' : '';
      return 'failed, status ${res.statusCode}$known';
    }
    final kind = switch (e.type) {
      DioExceptionType.cancel => null,
      DioExceptionType.connectionTimeout => 'no connection in time',
      DioExceptionType.sendTimeout => 'not sent in time',
      DioExceptionType.receiveTimeout => 'no answer in time',
      DioExceptionType.badCertificate => 'no secure connection',
      _ => switch (e.error) {
        TlsException() => 'no secure connection',
        SocketException() => 'no connection',
        HttpException() => 'connection broke',
        _ =>
          e.type == DioExceptionType.connectionError
              ? 'no connection'
              : 'unknown failure',
      },
    };
    return kind == null ? null : 'failed, $kind';
  }

  static final _type = RegExp(r"is not a subtype of type '([\w<>, ?]{1,60})'");

  static String _wanted(Object error) {
    // A type error names two types. The other errors quote the value.
    if (error is TypeError) {
      final type = _type.firstMatch('$error')?[1];
      return type == null ? 'wanted something' : 'wanted $type';
    }
    return error is FormatException ? 'wrong form' : 'not usable';
  }
}

/// For the few answers read without the generated client: [read], with a line
/// in the log when it fails, as the client does.
T readAnswer<T>(
  ApiLog? log,
  Response<Map<String, Object?>> answer,
  T Function(Map<String, Object?> json) read,
) {
  try {
    return read(answer.data!);
  } catch (e, s) {
    log?.logError(e, s, answer.requestOptions, response: answer);
    rethrow;
  }
}

/// Where the reading of one answer is up to.
class _Read {
  _Read(this._say);

  final void Function(String what) _say;
  String? field;
  String got = '';

  String fault(Object error) =>
      'field $field, got $got, ${ApiLog._wanted(error)}';

  /// How many entries were left out for the same fault: one line for them all.
  final _leftOut = <String, int>{};

  void leftOut(Map<String, int> faults) => faults.forEach(
    (fault, n) => _leftOut.update(fault, (m) => m + n, ifAbsent: () => n),
  );

  void sayLeftOut() {
    _leftOut.forEach((fault, n) => _say('left out $n, $fault'));
    _leftOut.clear();
  }

  Object? at(String field, Object? value) {
    this.field = field;
    // The kind only: the value itself is not kept.
    got = switch (value) {
      null => 'nothing',
      String() => 'text',
      num() => 'a number',
      bool() => 'true or false',
      List() => 'a list',
      Map() => 'a map',
      _ => 'something else',
    };
    return _follow(value, this, field);
  }
}

Object? _follow(Object? value, _Read read, String field) => switch (value) {
  final Map<String, dynamic> m => _FollowedMap(m, read, field),
  final List<dynamic> l => _FollowedList(l, read, field),
  _ => value,
};

class _FollowedMap extends MapBase<String, dynamic> {
  _FollowedMap(this._map, this._read, this._field);

  final Map<String, dynamic> _map;
  final _Read _read;
  final String _field;

  /// Its keys were asked for, so they are data (someone's id or name), not
  /// the names of fields.
  var _keysAreData = false;

  static final _name = RegExp(r'^[A-Za-z]{1,40}$');

  @override
  dynamic operator [](Object? key) {
    final name = !_keysAreData && key is String && _name.hasMatch(key)
        ? key
        : '{}';
    return _read.at(_field.isEmpty ? name : '$_field.$name', _map[key]);
  }

  @override
  void operator []=(String key, dynamic value) => _map[key] = value;

  @override
  Iterable<String> get keys {
    _keysAreData = true;
    return _map.keys;
  }

  // Not through [keys].
  @override
  bool containsKey(Object? key) => _map.containsKey(key);

  @override
  int get length => _map.length;

  @override
  void clear() => _map.clear();

  @override
  dynamic remove(Object? key) => _map.remove(key);
}

class _FollowedList extends ListBase<dynamic> implements NotesLeftOut {
  _FollowedList(this._list, this._read, this._field);

  final List<dynamic> _list;
  final _Read _read;
  final String _field;
  final _faults = <String, int>{};

  @override
  void leftOut(Object error) =>
      _faults.update(_read.fault(error), (n) => n + 1, ifAbsent: () => 1);

  @override
  void done({required bool kept}) {
    // A list that failed is told of by whoever it fails.
    if (kept) _read.leftOut(_faults);
    _faults.clear();
    // Not for each of the lists inside a list.
    if (!_field.contains('[]')) _read.sayLeftOut();
  }

  @override
  int get length => _list.length;

  @override
  set length(int value) => _list.length = value;

  @override
  dynamic operator [](int index) => _read.at('$_field[]', _list[index]);

  @override
  void operator []=(int index, dynamic value) => _list[index] = value;
}
