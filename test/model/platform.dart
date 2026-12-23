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
  bool network = true;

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

  void expireTokens() => _tokens.clear();

  /// The admin signs the device out.
  void revoke(String device) {
    revoked.add(device);
    passwords.remove(device);
    _tokens.removeWhere((_, d) => d == device);
  }

  Future<Object?> answer(
    SeenRequest r,
    Object? Function(SeenRequest r, String device) f, {
    required bool signedIn,
  }) async {
    pending++;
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
      var device = '';
      if (signedIn) {
        final bearer = '${r.headers['Authorization']}'.replaceFirst(
          'Bearer ',
          '',
        );
        final d = _tokens[bearer];
        if (d == null) {
          return (401, {'error': 'unauthorised', 'message': 'Sign in'});
        }
        device = d;
      }
      // Done at the platform; the answer takes its own time.
      final answer = f(r, device);
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(far)));
      if (!network) throw const SocketException('no network');
      return answer;
    } finally {
      pending--;
    }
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
    'POST /auth/qr/complete': (r, _) {
      final person = field(r, 'qrToken')!;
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
      'pushParam': 'voiceplatform-app',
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
