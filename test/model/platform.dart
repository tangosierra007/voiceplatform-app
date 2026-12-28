// The platform for the model tests, in memory: two people, each with their own
// lists (the mock server's fixtures, marked with whose they are), sessions that
// rotate and expire, and SIP passwords that rotate with each request.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart' show DioException, RequestOptions;

import '../../tool/mock_server/fixtures.dart' as fx;
import '../support/fake_api.dart';

/// Whose data a text on the screen is.
String markOf(String who) => '~$who~';

/// What can become of a request on the way.
enum Odd { slow, tooMany, fault, notOurs, lost, unreadable }

class Mail {
  Mail(this.id, this.email, this.secret, this.code, this.link, this.at);
  final String id;
  final String email;
  final String secret;
  final String link;
  String code;
  DateTime at;
  int wrong = 0;
  bool used = false;

  Uri get uri => Uri.parse('https://portal.example/app/signin/$id/$link');
}

class MemoryPlatform {
  MemoryPlatform(this.random) {
    api = FakeApi({
      for (final MapEntry(:key, :value) in _open.entries)
        key: (r) => answer(r, value, signedIn: false),
      for (final MapEntry(:key, :value) in _personal.entries)
        key: (r) => answer(r, value, signedIn: true),
    });
  }

  final Random random;
  late final FakeApi api;

  /// The time, for codes that expire.
  DateTime Function() now = DateTime.now;

  /// Told of each request as it leaves the phone, with the device whose it is.
  void Function(SeenRequest r, String? device)? onRequest;

  /// What the next sign-in request gets in place of its answer.
  Odd? odd;
  bool network = true;

  /// An iPhone's names Apple's service and the app.
  String pushParam = 'voiceplatform-app';

  /// Requests that fail with a server's fault.
  bool ill = false;

  /// SIP sign-ins are refused, whatever the password.
  bool refusesSip = false;

  /// Answers still on their way.
  int pending = 0;

  final _tokens = <String, String>{}; // access token to device
  final _refresh = <String, String>{}; // device to refresh token
  final who = <String, String>{}; // device to person
  final passwords = <String, String>{}; // SIP user to password
  final revoked = <String>{};
  int _n = 0;

  bool accepts(String user, String password) =>
      !refusesSip && passwords[user] == password;

  /// Whose SIP user it is, or null when the device is signed out.
  String? personOf(String user) => revoked.contains(user) ? null : who[user];

  /// What no log may have in it.
  Iterable<String> get secrets => [
    ...passwords.values,
    ..._tokens.keys,
    ..._refresh.values,
    ...qrs.keys,
  ].where((s) => s.length > 3);

  void expireTokens() => _tokens.clear();

  /// The admin signs the device out.
  void revoke(String device) {
    revoked.add(device);
    passwords.remove(device);
    _tokens.removeWhere((_, d) => d == device);
  }

  /// How the last request to sign in ended: null when it was granted, else what
  /// the platform said, or nothing it could say.
  String? refusal;

  /// Requests to sign in still without an answer.
  final signingIn = <String>[];

  Future<Object?> answer(
    SeenRequest r,
    Object? Function(SeenRequest r, String device) f, {
    required bool signedIn,
  }) async {
    final counts =
        !signedIn && !r.path.endsWith('/refresh') && !r.path.endsWith('-out');
    if (counts) signingIn.add(r.path);
    try {
      final a = await _answerOnce(r, f, signedIn: signedIn);
      if (counts) {
        refusal = switch (a) {
          (final int status, {'message': final String said})
              when status >= 400 =>
            said,
          (final int status, _) when status >= 400 => '',
          {'hello': _} => '',
          _ => null,
        };
      }
      return a;
    } catch (_) {
      if (counts) refusal = '';
      rethrow;
    } finally {
      if (counts) signingIn.remove(r.path);
    }
  }

  Future<Object?> _answerOnce(
    SeenRequest r,
    Object? Function(SeenRequest r, String device) f, {
    required bool signedIn,
  }) async {
    pending++;
    final start = starts;
    onRequest?.call(r, _tokens[_bearer(r)]);
    try {
      final far = random.nextInt(6) == 0 ? 900 : 60;
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(far)));
      if (!network) {
        throw DioException.connectionError(
          requestOptions: RequestOptions(),
          reason: 'no network',
          error: const SocketException('no network'),
        );
      }
      if (ill) return (503, {'error': 'unavailable', 'message': 'Later'});
      final odd = !signedIn && !r.path.contains('sign-out') ? this.odd : null;
      if (odd != null) this.odd = null;
      switch (odd) {
        case Odd.slow:
          await Future<void>.delayed(const Duration(seconds: 9));
        case Odd.tooMany:
          return (429, {'error': 'rate_limited', 'message': _wait});
        case Odd.fault:
          return (500, {'error': 'internal', 'message': _fault});
        case Odd.notOurs:
          return (404, '<html>Not found</html>');
        case Odd.lost || Odd.unreadable || null:
          break;
      }
      var device = '';
      if (signedIn) {
        final d = _tokens[_bearer(r)];
        if (d == null) {
          return (401, {'error': 'unauthorised', 'message': 'Sign in'});
        }
        device = d;
      }
      // Done at the platform; the answer takes its own time.
      final answer = f(r, device);
      if (forgets && answer is Map && answer['deviceId'] != null) {
        unheard.add(answer['deviceId']! as String);
      }
      final heard = odd == null || odd == Odd.slow;
      if ((!heard || forgets) && r.path.endsWith('/refresh')) {
        rotated.add(field(r, 'deviceId')!);
      }
      if (odd == Odd.lost || odd == Odd.unreadable) {
        if (answer case {'deviceId': final String d}) unheard.add(d);
        if (odd == Odd.unreadable) return {'hello': 'there'};
        throw const SocketException('lost');
      }
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(far)));
      if (start != starts) {
        // The app that asked has ended.
        if (answer case {'deviceId': final String d}) unheard.add(d);
      }
      if (!network) {
        if (r.path.endsWith('/refresh')) rotated.add(field(r, 'deviceId')!);
        if (answer case {'deviceId': final String d}) unheard.add(d);
        throw const SocketException('no network');
      }
      return answer;
    } finally {
      pending--;
    }
  }

  static const _wait = 'Wait a moment before trying again.';
  static const _fault = 'Something went wrong here. Try again soon.';
  static String _bearer(SeenRequest r) =>
      '${r.headers['Authorization']}'.replaceFirst('Bearer ', '');

  // ------------------------------------------------------- signing in

  /// Emails sent, oldest first.
  final mails = <Mail>[];

  /// Codes on the portal's page, each good for one phone.
  final qrs = <String, String>{};

  /// Whose new refresh token never reached the phone. The contract has a grace of
  /// 24 hours for the old one, sent again. This platform has none, as the app may
  /// not count on it: it takes it for a stolen one and ends the session.
  final rotated = <String>{};

  /// Sent an old refresh token when it had the new one.
  String? stale;

  /// Counts the app's starts.
  int starts = 0;

  /// The phone's storage is out: what it is told now it can't keep.
  bool forgets = false;

  /// Signed in here, and the phone never got the answer.
  final unheard = <String>{};

  /// The devices that count for somebody.
  Iterable<String> get devices => who.keys.where((d) => !revoked.contains(d));

  /// By device, and by kind (`voip`, `alert`, or `fcm`).
  final pushTokens = <String, Map<String, String>>{};

  String newQr(String who) {
    final token = 'qr-${++_n}';
    qrs[token] = who;
    return token;
  }

  static const people = {
    'ava@democo.example': 'ava',
    'ben@democo.example': 'ben',
    'warehouse@democo.example': 'basic',
    'limit@democo.example': 'limit',
  };

  /// Only 4s and 7s: what a test types never spells anything else.
  String _code() =>
      [for (var i = 0; i < 6; i++) random.nextBool() ? 4 : 7].join();

  Object? _requested(SeenRequest r) {
    final id = 'req-${++_n}';
    final email = field(r, 'email')!;
    final mail = Mail(
      id,
      email,
      field(r, 'requestSecret')!,
      _code(),
      'link-${++_n}',
      now(),
    );
    if (people.containsKey(email)) mails.add(mail);
    api.routes['POST /auth/email-requests/$id/complete'] = (r) =>
        answer(r, (r, _) => _completed(r, mail), signedIn: false);
    api.routes['POST /auth/email-requests/$id/resend'] = (r) =>
        answer(r, (r, _) => _resent(r, mail), signedIn: false);
    return (202, _accepted(id));
  }

  static Map<String, Object?> _accepted(String id) => {
    'requestId': id,
    'expiresInSeconds': 600,
    'resendAfterSeconds': 30,
  };

  Object? _resent(SeenRequest r, Mail m) {
    if (now().difference(m.at) < const Duration(seconds: 30)) {
      return (429, {'error': 'rate_limited', 'message': _wait});
    }
    m
      ..code = _code()
      ..at = now()
      ..wrong = 0;
    return (202, _accepted(m.id));
  }

  Object? _completed(SeenRequest r, Mail m) {
    (int, Object?) no(int status, String error, String message) =>
        (status, {'error': error, 'message': message});
    if (field(r, 'requestSecret') != m.secret) {
      return no(410, 'code_expired', 'This sign-in has expired. Start again.');
    }
    if (m.used) {
      return no(410, 'code_used', 'This code has been used. Start again.');
    }
    if (m.wrong >= 5) {
      return no(410, 'request_locked', 'Too many wrong codes. Start again.');
    }
    if (now().difference(m.at) > const Duration(minutes: 10)) {
      return no(410, 'code_expired', 'This code has expired. Send a new one.');
    }
    final right =
        people.containsKey(m.email) &&
        (field(r, 'code') == m.code || field(r, 'linkToken') == m.link);
    if (!right) {
      m.wrong++;
      return no(400, 'invalid_code', "That code isn't right.");
    }
    m.used = true;
    return _session(people[m.email]!);
  }

  Object? _session(String person) {
    if (person == 'basic') {
      return (
        403,
        {
          'error': 'licence_basic',
          'message': 'This app needs an Advanced licence',
          'extension': '204',
          'extensionName': 'Warehouse',
          'refusalToken': 'refusal-${++_n}',
        },
      );
    }
    if (person == 'limit') {
      return (
        409,
        {
          'error': 'device_limit',
          'message': "You're signed in on 5 phones and computers already.",
        },
      );
    }
    final device = 'd${++_n}$person';
    who[device] = person;
    return {
      'accessToken': _token(device),
      'accessExpiresAt': '2027-01-23T01:00:00Z',
      'refreshToken': _refresh[device] = 'r${++_n}',
      'refreshExpiresAt': '2027-01-23T01:00:00Z',
      'deviceId': device,
      'me': marked(fx.me(status: 'available'), person),
    };
  }

  static final _json = RegExp('"([a-zA-Z]+)":"([^"]*)"');
  static String? field(SeenRequest r, String name) =>
      _json.allMatches(r.body).where((m) => m[1] == name).firstOrNull?.group(2);

  String _token(String device) {
    final t = 't${++_n}';
    _tokens[t] = device;
    return t;
  }

  late final _open = <String, Object? Function(SeenRequest, String)>{
    'POST /auth/email-requests': (r, _) => _requested(r),
    'POST /auth/licence-requests': (_, _) => null,
    'POST /auth/qr/complete': (r, _) {
      final token = field(r, 'qrToken')!;
      if (!token.startsWith('qr-')) return _session(token);
      final person = qrs.remove(token);
      if (person != null) return _session(person);
      return (
        410,
        {'error': 'code_used', 'message': 'This QR code has been used.'},
      );
    },
    'POST /auth/refresh': (r, _) {
      final device = field(r, 'deviceId')!;
      if (revoked.contains(device)) {
        return (
          401,
          {'error': 'device_revoked', 'message': 'This phone was signed out'},
        );
      }
      if (_refresh[device] != field(r, 'refreshToken')) {
        if (!rotated.contains(device)) stale = device;
        revoke(device);
        return (401, {'error': 'refresh_invalid', 'message': 'Sign in again'});
      }
      return {
        'accessToken': _token(device),
        'accessExpiresAt': '2027-01-23T01:00:00Z',
        'refreshToken': _refresh[device] = 'r${++_n}',
        'refreshExpiresAt': '2027-01-23T01:00:00Z',
      };
    },
    'POST /auth/sign-out': (r, _) {
      revoke(field(r, 'deviceId')!);
      return null;
    },
  };

  late final _personal = <String, Object? Function(SeenRequest, String)>{
    'POST /devices/me/sign-out': (_, d) {
      revoke(d);
      return null;
    },
    'POST /devices/me/sip-credentials': (_, d) => {
      'authUsername': d,
      'password': passwords[d] = 'p${++_n}',
      'domain': 'sip.demo-co.example',
      'outboundProxy': 'sips:edge.example.test:5061',
      'displayName': 'Demo',
      'instanceId': 'urn:uuid:60000000-0000-4000-8000-000000000001',
      'expiresSeconds': 600,
      'pushProvider': 'fcm',
      'pushParam': pushParam,
    },
    'PUT /devices/me/push-token': (r, d) {
      (pushTokens[d] ??= {})[field(r, 'kind') ?? 'fcm'] = field(r, 'token')!;
      return null;
    },
    'GET /me': (_, d) => marked(fx.me(status: 'available'), who[d]!),
    'GET /me/caller-ids': (_, d) => marked(fx.callerIds, who[d]!),
    'GET /history': (_, d) => marked({
      'items': fx.history,
      'counts': {'missed': 1, 'voicemail': 1},
    }, who[d]!),
    'POST /history/seen': (_, _) => null,
    'GET /voicemail/boxes': (_, d) => marked(fx.voicemailBoxes, who[d]!),
    'GET /voicemail/messages': (_, d) =>
        marked({'items': fx.voicemails}, who[d]!),
    'GET /messages/lines': (_, d) => marked(fx.smsLines, who[d]!),
    'GET /messages/threads': (_, d) =>
        marked({'items': fx.threads, 'unreadTotal': 1}, who[d]!),
    'GET /directory/colleagues': (_, d) => marked({
      'total': fx.colleaguesTotal,
      'freeNow': 4,
      'items': _colleagues,
    }, who[d]!),
    'GET /directory/teams': (_, d) => marked(fx.teams, who[d]!),
    'GET /directory/shared-contacts': (_, d) =>
        marked(fx.sharedContacts, who[d]!),
  };

  static final _colleagues = [
    for (final c in fx.colleagues)
      {
        'userId': fx.uid(0xa, c['n']! as int),
        'name': c['name'],
        'initials': c['initials'],
        'extension': '${c['n']}',
        'team': ?c['team'],
        'mobile': ?c['mobile'],
        'presence': {'extension': '${c['n']}', 'presence': c['presence']},
      },
  ];

  static const _said = {
    'name',
    'extensionName',
    'tenantName',
    'label',
    'lineLabel',
    'line',
    'boxName',
    'team',
    'company',
    'lastText',
    'answeredBy',
  };

  /// [json] with every text a person would see marked as [who]'s.
  static Object? marked(Object? json, String who) => switch (json) {
    final Map<Object?, Object?> m => <String, Object?>{
      for (final MapEntry(:key, :value) in m.entries)
        key! as String: _said.contains(key) && value is String
            ? '$value ${markOf(who)}'
            : marked(value, who),
    },
    final List<Object?> l => [for (final v in l) marked(v, who)],
    _ => json,
  };
}
