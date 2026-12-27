// A mock of the app API (contracts/app-api.openapi.yaml) for the app's
// screens, widget tests and manual runs. dart:io only, and package:crypto.
//
//   dart run tool/mock_server/main.dart [--port 3000] [--presence-every 5]
//
// Serves every route in the contract under /app/v1 with the canvas sample
// data in fixtures.dart, keeps small in-memory state (status, office hours,
// read flags, sent texts), and streams /events with a presence.snapshot, a
// badges event and then a scripted presence change every few seconds.
//
// Like the real API it wants `X-VP-App` on every request, a bearer token on
// authenticated routes (any non-empty value), and answers 426 below the
// minimum version. Mock-only sign-in values are in SignInFixtures.
//
// The device key's signatures are really checked, as the contract words them
// (es256.dart): a wrong one is a 401 `refresh_invalid`, which signs the app out.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'es256.dart';
import 'fixtures.dart';
import 'paging.dart';

typedef _Handler = Future<void> Function(_Req r);

class MockServer {
  MockServer._(
    this._server,
    this.presenceEvery,
    this.heartbeatEvery,
    this.minimumVersion,
    this.recommendedVersion,
    this.now,
    this.resendAfter,
    this.accessLifetime,
    this.allow,
    this.sipAccount,
    this.onSignature,
  );

  final HttpServer _server;
  final Duration presenceEvery;
  final Duration heartbeatEvery;
  final String minimumVersion;
  final String recommendedVersion;

  /// The mock's clock, for code expiry, resend waits and token lifetimes.
  final DateTime Function() now;
  final Duration resendAfter;
  final Duration accessLifetime;

  /// The one other address that gets an answer; null answers everyone. This
  /// computer always gets one.
  final InternetAddress? allow;

  /// The account `POST /devices/me/sip-credentials` hands out, read afresh each
  /// time; null hands out one that registers nowhere.
  final Map<String, Object?> Function()? sipAccount;

  /// Told how each signed request went, in words with no token in them.
  final void Function(String line)? onSignature;

  static const basePath = '/app/v1';

  bool _secure = false;
  Uri get baseUri => Uri.parse(
    '${_secure ? 'https' : 'http'}://${_server.address.address}:${_server.port}$basePath',
  );
  int get port => _server.port;

  // ----- state
  String _status = 'available';
  String _officeMode = 'schedule';
  final Map<String, bool> _deviceRings = {};
  final Set<String> _heardChanged = {};
  final Set<String> _deletedVoicemail = {};
  Map<String, Object?> _callSettings = {...callSettings};
  final Set<String> _readThreads = {};
  final List<Map<String, Object?>> _sent = [];
  final Map<String, _SignInRequest> _requests = {};
  final Map<String, DateTime> _accessTokens = {};
  final Map<String, _RefreshState> _refreshTokens = {};
  final Map<String, DateTime> _refusalTokens = {};
  final Set<String> _usedQr = {};
  final Map<String, String> _presence = {
    for (final c in colleagues) '${c['n']}': c['presence'] as String,
  };
  final Map<String, DateTime> _presenceSince = {};
  final List<StreamController<String>> _streams = [];
  final _rand = Random.secure();
  int _scriptStep = 0;
  Timer? _scriptTimer;

  static Future<MockServer> start({
    int port = 3000,
    InternetAddress? address,
    Duration presenceEvery = const Duration(seconds: 5),
    Duration heartbeatEvery = const Duration(seconds: 25),
    String minimumVersion = '1.0.0',
    String? recommendedVersion,
    DateTime Function()? now,
    Duration resendAfter = const Duration(seconds: 60),
    Duration accessLifetime = const Duration(minutes: 15),
    SecurityContext? tls,
    InternetAddress? allow,
    Map<String, Object?> Function()? sipAccount,
    void Function(String line)? onSignature,
  }) async {
    final at = address ?? InternetAddress.loopbackIPv4;
    final server = tls == null
        ? await HttpServer.bind(at, port)
        : await HttpServer.bindSecure(at, port, tls);
    final mock = MockServer._(
      server,
      presenceEvery,
      heartbeatEvery,
      minimumVersion,
      recommendedVersion ?? minimumVersion,
      now ?? DateTime.now,
      resendAfter,
      accessLifetime,
      allow,
      sipAccount,
      onSignature,
    ).._secure = tls != null;
    final started = mock.now().toUtc();
    for (final c in colleagues) {
      if (c['ago'] != null) {
        mock._presenceSince['${c['n']}'] = started.subtract(
          Duration(seconds: c['ago'] as int),
        );
      }
    }
    server.listen(mock._handle);
    return mock;
  }

  Future<void> close() async {
    _scriptTimer?.cancel();
    for (final s in _streams.toList()) {
      await s.close();
    }
    await _server.close(force: true);
  }

  // ------------------------------------------------------------- routing

  late final List<(String, RegExp, bool, _Handler)> _routes = [
    // (method, path, authenticated, handler)
    ('GET', _p('/config'), false, _config),
    ('POST', _p('/auth/email-requests'), false, _emailRequest),
    ('POST', _p('/auth/email-requests/{id}/resend'), false, _resend),
    ('POST', _p('/auth/email-requests/{id}/complete'), false, _complete),
    ('POST', _p('/auth/qr/complete'), false, _qrComplete),
    ('POST', _p('/auth/refresh'), false, _refresh),
    ('POST', _p('/auth/sign-out'), false, _lateSignOut),
    ('POST', _p('/auth/licence-requests'), false, _licenceRequest),
    ('GET', _p('/me'), true, (r) => r.json(200, me(status: _status))),
    ('PUT', _p('/me/status'), true, _putStatus),
    ('GET', _p('/me/call-settings'), true, (r) => r.json(200, _callSettings)),
    ('PATCH', _p('/me/call-settings'), true, _patchCallSettings),
    ('GET', _p('/me/caller-ids'), true, (r) => r.json(200, callerIds)),
    (
      'GET',
      _p('/me/office-hours'),
      true,
      (r) => r.json(200, [officeHours(_officeMode)]),
    ),
    ('POST', _p('/me/office-hours/{id}/override'), true, _override),
    ('GET', _p('/me/devices'), true, _devices),
    ('PATCH', _p('/me/devices/{id}'), true, _patchDevice),
    ('POST', _p('/me/devices/{id}/sign-out'), true, _signOutDevice),
    ('POST', _p('/devices/me/sip-credentials'), true, _sipCredentials),
    ('PUT', _p('/devices/me/push-token'), true, _putPushToken),
    ('POST', _p('/devices/me/sign-out'), true, (r) => r.empty(204)),
    (
      'POST',
      _p('/calls/via-desk-phone'),
      true,
      (r) => r.json(202, {'deskPhone': 'Desk phone 202'}),
    ),
    ('GET', _p('/directory/colleagues'), true, _colleagues),
    ('GET', _p('/directory/teams'), true, (r) => r.json(200, teams)),
    ('GET', _p('/directory/shared-contacts'), true, _sharedContacts),
    ('GET', _p('/events'), true, _events),
    ('GET', _p('/presence'), true, _presenceRoute),
    ('GET', _p('/history'), true, _history),
    ('POST', _p('/history/seen'), true, (r) => r.empty(204)),
    ('GET', _p('/voicemail/boxes'), true, _voicemailBoxes),
    ('GET', _p('/voicemail/messages'), true, _voicemails),
    ('POST', _p('/voicemail/messages/{id}/media-url'), true, _voicemailMedia),
    ('POST', _p('/voicemail/messages/{id}/read'), true, _voicemailRead),
    ('POST', _p('/voicemail/messages/{id}/delete'), true, _voicemailDelete),
    ('GET', _p('/voicemail/greetings'), true, (r) => r.json(200, greetings)),
    ('PUT', _p('/voicemail/greetings/{kind}'), true, _putGreeting),
    ('DELETE', _p('/voicemail/greetings/{kind}'), true, (r) => r.empty(204)),
    (
      'POST',
      _p('/voicemail/greetings/{kind}/media-url'),
      true,
      (r) => r.json(200, _mediaUrl('greeting-${r.params[0]}')),
    ),
    ('POST', _p('/voicemail/pin'), true, _pin),
    (
      'GET',
      _p('/recordings'),
      true,
      (r) => _page(r, recordings, by: By.position),
    ),
    ('POST', _p('/recordings/{id}/media-url'), true, _recordingMedia),
    ('GET', _p('/media/{token}'), true, _media),
    ('GET', _p('/messages/lines'), true, (r) => r.json(200, smsLines)),
    ('GET', _p('/messages/threads'), true, _threads),
    ('GET', _p('/messages/threads/{id}/messages'), true, _threadMessages),
    ('POST', _p('/messages/threads/{id}/read'), true, _readThread),
    ('POST', _p('/messages/send'), true, _send),
    (
      'POST',
      _p('/diagnostics/call-logs'),
      true,
      (r) => r.json(201, {'reference': 'LOG-7F3K9Q'}),
    ),
  ];

  static RegExp _p(String path) => RegExp(
    '^$basePath${path.replaceAll(RegExp(r'\{[a-zA-Z]+\}'), '([^/]+)')}\$',
  );

  bool _mayAsk(HttpRequest req) {
    final from = req.connectionInfo?.remoteAddress;
    return allow == null ||
        from != null &&
            (from.isLoopback || from == allow || from == _server.address);
  }

  Future<void> _handle(HttpRequest req) async {
    if (!_mayAsk(req)) {
      (await req.response.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    final r = _Req(req);
    try {
      final path = req.uri.path;
      final matches = [
        for (final route in _routes)
          if (route.$2.hasMatch(path)) route,
      ];
      if (matches.isEmpty) {
        return await r.error(404, 'not_found', 'No route $path');
      }
      final route = matches.where((m) => m.$1 == req.method).firstOrNull;
      if (route == null) {
        return await r.error(405, 'method_not_allowed', '${req.method} $path');
      }
      r.params = route.$2
          .firstMatch(path)!
          .groups(
            List.generate(route.$2.firstMatch(path)!.groupCount, (i) => i + 1),
          )
          .cast<String>();

      final app = req.headers.value('x-vp-app');
      final version = _appVersion(app);
      if (version == null) {
        return await r.error(
          400,
          'validation',
          'X-VP-App: <platform>/<version> is required',
        );
      }
      final authed = route.$3 || path.endsWith('/auth/refresh');
      if (authed && _older(version, minimumVersion)) {
        return await r.json(426, _appConfig(app!.split('/').first));
      }
      if (route.$3) {
        final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
        if (!auth.startsWith('Bearer ') || auth.length <= 7) {
          return await r.error(401, 'unauthorized', 'Bearer token required');
        }
        // Tokens this mock issued expire; any other non-empty bearer is
        // accepted, for hand testing with curl.
        final expires = _accessTokens[auth.substring(7)];
        if (expires != null && !now().isBefore(expires)) {
          return await r.error(401, 'token_expired', 'Access token expired');
        }
      }
      // Like the API's zod schemas: an optional field may be left out but
      // never sent as null (only CallSettingsPatch's clearable fields are
      // nullable in the contract).
      final json = req.headers.contentType?.mimeType == 'application/json';
      if (json && !path.endsWith('/me/call-settings')) {
        final raw = utf8.decode(await r.bytes());
        if (raw.isNotEmpty) {
          final where = _nullAt(jsonDecode(raw), '');
          if (where != null) {
            return await r.error(
              400,
              'validation',
              '$where: Expected string, received null',
            );
          }
        }
      }
      await route.$4(r);
    } catch (e) {
      if (!r.done) await r.error(500, 'mock_error', '$e');
    }
  }

  /// The path of the first null in [v], or null when there is none.
  static String? _nullAt(Object? v, String at) {
    if (v == null) return at.isEmpty ? '(body)' : at;
    if (v is Map) {
      for (final e in v.entries) {
        final hit = _nullAt(e.value, at.isEmpty ? '${e.key}' : '$at.${e.key}');
        if (hit != null) return hit;
      }
    } else if (v is List) {
      for (var i = 0; i < v.length; i++) {
        final hit = _nullAt(v[i], '$at[$i]');
        if (hit != null) return hit;
      }
    }
    return null;
  }

  static String? _appVersion(String? header) {
    if (header == null) return null;
    final m = RegExp(r'^(android|ios|windows|macos)/(\d+\.\d+\.\d+)')
        .firstMatch(header);
    return m?.group(2);
  }

  static bool _older(String a, String b) {
    final x = a.split('.').map(int.parse).toList();
    final y = b.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (x[i] != y[i]) return x[i] < y[i];
    }
    return false;
  }

  Map<String, Object?> _appConfig(String platform) => {
    'platform': platform,
    'minimumVersion': minimumVersion,
    'recommendedVersion': recommendedVersion,
    'storeUrl': 'https://play.google.com/store/apps/details?id=au.com.voiceplatform.app',
  };

  // ------------------------------------------------------------ sign-in

  Future<void> _config(_Req r) {
    final platform = r.query['platform'];
    if (!const ['android', 'ios', 'windows', 'macos'].contains(platform)) {
      return r.error(400, 'validation', 'platform is required');
    }
    return r.json(200, _appConfig(platform!));
  }

  String _token() => base64Url
      .encode(List.generate(32, (_) => _rand.nextInt(256)))
      .replaceAll('=', '');

  String _uuid() {
    final b = List.generate(16, (_) => _rand.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  Map<String, Object?> _accepted(String id) => {
    'requestId': id,
    'expiresInSeconds': 600,
    'resendAfterSeconds': resendAfter.inSeconds,
  };

  /// The same 202 for any well-formed email: known, unknown, Basic (APP2).
  Future<void> _emailRequest(_Req r) async {
    final body = await r.body();
    final email = body['email'];
    if (email is! String ||
        !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email) ||
        body['requestSecret'] is! String ||
        body['device'] is! Map) {
      return r.error(
        400,
        'validation',
        'email, requestSecret and device are required',
      );
    }
    final id = _uuid();
    _requests[id] = _SignInRequest(
      email.toLowerCase(),
      body['requestSecret'] as String,
      now(),
    );
    return r.json(202, _accepted(id));
  }

  Future<void> _resend(_Req r) async {
    final body = await r.body();
    final req = _requests[r.params[0]];
    if (req != null && req.secret == body['requestSecret']) {
      final wait = req.sentAt.add(resendAfter).difference(now());
      if (wait > Duration.zero) {
        r.req.response.headers.set('Retry-After', '${wait.inSeconds + 1}');
        return r.error(
          429,
          'rate_limited',
          'Wait a moment before sending again.',
        );
      }
      // A new code replaces the old one; the link stays the same request.
      req
        ..attempts = 0
        ..sentAt = now()
        ..createdAt = now();
    }
    return r.json(202, _accepted(r.params[0]));
  }

  Map<String, Object?> _session(String email, Es256PublicKey key) {
    final at = now().toUtc();
    final access = _token();
    final refresh = _token();
    _accessTokens[access] = at.add(accessLifetime);
    _refreshTokens[refresh] = _RefreshState(email, key);
    return {
      'accessToken': access,
      'accessExpiresAt': at.add(accessLifetime).toIso8601String(),
      'refreshToken': refresh,
      'refreshExpiresAt': at.add(const Duration(days: 30)).toIso8601String(),
      'deviceId': uid(0x6, 1),
      'me': me(status: _status),
    };
  }

  Map<String, Object?> _basicRefusal() {
    final token = _token();
    _refusalTokens[token] = now().add(const Duration(hours: 1));
    return {
      'error': 'licence_basic',
      'message': 'This app needs an Advanced licence',
      'extension': '204',
      'extensionName': 'Warehouse',
      'refusalToken': token,
    };
  }

  Future<void> _deviceLimit(_Req r) => r.error(
    409,
    'device_limit',
    "You're signed in on 5 phones and computers already. Sign out a device first.",
  );

  /// What the account behind [email] gets once the code or link is right.
  Future<void> _finish(_Req r, String email, Es256PublicKey key) {
    if (email == SignInFixtures.basicEmail) return r.json(403, _basicRefusal());
    if (email == SignInFixtures.deviceLimitEmail) return _deviceLimit(r);
    return r.json(200, _session(email, key));
  }

  Es256PublicKey? _key(Map<String, Object?> body) =>
      Es256PublicKey.parse('${body['devicePublicKey']}');

  static const _keyWanted =
      'devicePublicKey: P-256, SPKI DER, base64url without padding';

  Future<void> _complete(_Req r) async {
    final body = await r.body();
    final hasCode = body['code'] is String;
    final hasLink = body['linkToken'] is String;
    if (hasCode == hasLink ||
        body['requestSecret'] is! String ||
        body['devicePublicKey'] is! String ||
        body['device'] is! Map) {
      return r.error(
        400,
        'validation',
        'Exactly one of code or linkToken, with the secret, key and device',
      );
    }
    final key = _key(body);
    if (key == null) return r.error(400, 'validation', _keyWanted);
    final req = _requests[r.params[0]];
    // Without the secret of the phone that asked, nothing completes (APP1).
    if (req == null || req.secret != body['requestSecret']) {
      return r.error(
        410,
        'code_expired',
        'This sign-in has expired. Start again.',
      );
    }
    if (req.used) {
      return r.error(410, 'code_used', 'This code has been used. Start again.');
    }
    if (req.attempts >= 5) {
      return r.error(
        410,
        'request_locked',
        'Too many wrong codes. Start again.',
      );
    }
    if (now().isAfter(req.createdAt.add(const Duration(minutes: 10)))) {
      return r.error(
        410,
        'code_expired',
        'This code has expired. Send a new one.',
      );
    }
    // An unknown email never got a code, so no code is right for it.
    final known = SignInFixtures.knownEmails.contains(req.email);
    final ok =
        known &&
        (body['code'] == SignInFixtures.code ||
            body['linkToken'] == SignInFixtures.linkToken);
    if (!ok) {
      req.attempts++;
      final left = 5 - req.attempts;
      if (left == 0) {
        return r.error(
          410,
          'request_locked',
          'Too many wrong codes. Start again.',
        );
      }
      return r.error(
        400,
        'invalid_code',
        "That code isn't right. $left ${left == 1 ? 'try' : 'tries'} left.",
      );
    }
    req.used = true;
    return _finish(r, req.email, key);
  }

  Future<void> _qrComplete(_Req r) async {
    final body = await r.body();
    final token = body['qrToken'];
    if (token is! String || body['devicePublicKey'] is! String) {
      return r.error(
        400,
        'validation',
        'qrToken and devicePublicKey are required',
      );
    }
    final key = _key(body);
    if (key == null) return r.error(400, 'validation', _keyWanted);
    if (_usedQr.contains(token)) {
      return r.error(
        410,
        'qr_used',
        'This QR code has been used. Make a new one in the portal.',
      );
    }
    final email = switch (token) {
      SignInFixtures.qrToken => SignInFixtures.advancedEmail,
      SignInFixtures.qrBasicToken => SignInFixtures.basicEmail,
      _ => null,
    };
    if (email == null) {
      return r.error(
        410,
        'qr_expired',
        'This QR code has expired. Make a new one in the portal.',
      );
    }
    _usedQr.add(token);
    return _finish(r, email, key);
  }

  /// Contract: `date-time`, and all times are RFC 3339 UTC.
  static final _utc = RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$');

  static bool _signedBody(Map<String, Object?> body) =>
      body['deviceId'] is String &&
      body['refreshToken'] is String &&
      body['signature'] is String &&
      _utc.hasMatch('${body['timestamp']}') &&
      DateTime.tryParse('${body['timestamp']}') != null;

  /// What is wrong with a signed request about a session this mock gave out,
  /// or null. The signature is over the timestamp exactly as it was sent.
  String? _wrong(
    _RefreshState state,
    Map<String, Object?> body, {
    String prefix = '',
  }) {
    if (body['deviceId'] != uid(0x6, 1)) return 'another device id';
    final message =
        '$prefix${body['deviceId']}.${body['refreshToken']}.${body['timestamp']}';
    return state.key.verify(message, body['signature']! as String)
        ? null
        : 'the signature is wrong';
  }

  Future<void> _refreshInvalid(_Req r, String why, [String? message]) {
    onSignature?.call('${r.req.uri.path}: refused, $why');
    return r.json(401, {
      'error': 'refresh_invalid',
      'message': message ?? 'Sign in again.',
    });
  }

  Future<void> _refresh(_Req r) async {
    final body = await r.body();
    final token = body['refreshToken'];
    if (!_signedBody(body)) {
      return r.error(
        400,
        'validation',
        'deviceId, refreshToken, timestamp and signature are required',
      );
    }
    // The two fixtures below were never given to a device, so no key is known.
    if (token == SignInFixtures.revokedRefreshToken) {
      return r.json(401, {
        'error': 'device_revoked',
        'message': "You've been signed out",
        'revokedBy': 'Priya Shah, your admin',
        'revokedAt': melb(27, 15, 12),
        'extension': '202',
        'support': support,
      });
    }
    if (token == SignInFixtures.basicRefreshToken) {
      return r.json(403, _basicRefusal());
    }
    if (token == SignInFixtures.otherForbiddenRefreshToken) {
      return r.json(403, {'error': 'forbidden', 'message': 'Blocked'});
    }
    final state = _refreshTokens[token];
    if (state == null) return _refreshInvalid(r, 'no such refresh token');
    // Before anything is done to the session: a stranger's words change nothing.
    final wrong = _wrong(state, body);
    if (wrong != null) return _refreshInvalid(r, wrong);
    final ts = DateTime.parse(body['timestamp']! as String);
    if (ts.difference(now()).abs() > const Duration(minutes: 2)) {
      return _refreshInvalid(
        r,
        'the clock is more than 2 minutes out',
        "Check this phone's date and time",
      );
    }
    if (state.rotated) {
      // Reuse of an old refresh token revokes the device (theft signal). The platform
      // makes one exception, for a lost answer, up to 24 hours. This server doesn't:
      // the app may never count on it.
      _refreshTokens.removeWhere((_, s) => s.email == state.email);
      return r.json(401, {
        'error': 'device_revoked',
        'message': "You've been signed out",
        'extension': '202',
        'support': support,
      });
    }
    state.rotated = true;
    onSignature?.call('${r.req.uri.path}: 200, the signature is right');
    final s = _session(state.email, state.key)
      ..remove('me')
      ..remove('deviceId');
    return r.json(200, s);
  }

  Future<void> _licenceRequest(_Req r) async {
    final body = await r.body();
    final expires = _refusalTokens[body['refusalToken']];
    if (expires == null || now().isAfter(expires)) {
      return r.error(410, 'refusal_expired', 'Start again to ask your admin.');
    }
    return r.empty(202);
  }

  /// Every sign-out made offline that reached the mock (for tests).
  final lateSignOuts = <Map<String, Object?>>[];

  /// Answers every sign-out made offline with a 503 (for tests).
  bool lateSignOutDown = false;

  /// Signed over `sign-out.` and the rest, within 30 days. A token already
  /// replaced is still taken, when the signature is right.
  Future<void> _lateSignOut(_Req r) async {
    final body = await r.body();
    if (!_signedBody(body)) {
      return r.error(
        400,
        'validation',
        'deviceId, refreshToken, timestamp and signature are required',
      );
    }
    lateSignOuts.add(body);
    if (lateSignOutDown) {
      return r.error(503, 'unavailable', 'Try again later');
    }
    final state = _refreshTokens[body['refreshToken']];
    if (state == null) return _refreshInvalid(r, 'no such refresh token');
    final wrong = _wrong(state, body, prefix: 'sign-out.');
    if (wrong != null) return _refreshInvalid(r, wrong);
    final ts = DateTime.parse(body['timestamp']! as String);
    if (now().difference(ts) > const Duration(days: 30)) {
      return _refreshInvalid(r, 'older than 30 days');
    }
    onSignature?.call('${r.req.uri.path}: 204, the signature is right');
    return r.empty(204);
  }

  /// The last FCM token the app stored (for tests).
  String? lastPushToken;

  /// Each one that was stored, as it was sent.
  final pushTokens = <Map<String, dynamic>>[];

  Future<void> _putPushToken(_Req r) async {
    final body = await r.body();
    if (body['provider'] != 'fcm' && body['provider'] != 'apns' ||
        body['token'] is! String) {
      return r.error(400, 'validation', 'provider and token are required');
    }
    final apns = body['provider'] == 'apns';
    if (!apns && (body.containsKey('environment') || body.containsKey('kind'))) {
      return r.error(400, 'validation', 'environment and kind are APNs only');
    }
    if (apns &&
        !RegExp(
          r'^[0-9a-fA-F]{64,200}$',
        ).hasMatch(body['token'] as String)) {
      return r.error(400, 'validation', 'not an APNs token');
    }
    pushTokens.add(body);
    lastPushToken = body['token'] as String;
    return r.empty(204);
  }

  // ----------------------------------------------------------------- me

  Future<void> _putStatus(_Req r) async {
    final body = await r.body();
    final s = body['status'];
    if (!const ['available', 'dnd', 'away'].contains(s)) {
      return r.error(400, 'validation', 'status');
    }
    _status = s as String;
    _setPresence('202', switch (_status) {
      'dnd' => 'dnd',
      'away' => 'away',
      _ => 'available',
    });
    return r.json(200, {
      'status': _status,
      if (body['dndUntil'] != null) 'dndUntil': body['dndUntil'],
      'changedAt': DateTime.now().toUtc().toIso8601String(),
    });
  }

  /// The contract's CallSettingsPatch: an absent field is unchanged, `null`
  /// clears a number, and an empty string is refused (send null instead).
  Future<void> _patchCallSettings(_Req r) async {
    final body = await r.body();
    for (final k in const ['followMeTo', 'forwardAlwaysTo']) {
      if (body[k] == '') {
        return r.error(400, 'validation', '$k: send null to clear');
      }
    }
    // Decision 187: never forward to one of the tenant's own numbers.
    String national(Object? n) {
      final d = '$n'.replaceAll(RegExp(r'[^0-9]'), '');
      return d.startsWith('61') ? '0${d.substring(2)}' : d;
    }

    final own = {
      for (final c in callerIds)
        if (c['value'] != 'withheld') national(c['value']),
    };
    for (final k in const ['followMeTo', 'forwardAlwaysTo']) {
      if (body[k] != null && own.contains(national(body[k]))) {
        return r.error(
          422,
          'forward_to_own_number',
          "That's one of your own numbers. Forward to the extension or ring "
              'group instead.',
        );
      }
    }
    _callSettings = {..._callSettings, ...body}
      ..removeWhere((k, v) => v == null);
    return r.json(200, _callSettings);
  }

  Future<void> _override(_Req r) async {
    if (r.params[0] != officeHoursId) {
      return r.error(404, 'not_found', 'Not found');
    }
    final body = await r.body();
    final mode = body['mode'];
    if (!const ['schedule', 'open', 'closed'].contains(mode)) {
      return r.error(400, 'validation', 'mode');
    }
    _officeMode = mode as String;
    return r.json(200, officeHours(_officeMode));
  }

  Future<void> _devices(_Req r) => r.json(200, [
    for (final d in devices)
      {...d, 'rings': _deviceRings[d['id']] ?? d['rings']},
  ]);

  Future<void> _patchDevice(_Req r) async {
    final d = devices.where((d) => d['id'] == r.params[0]).firstOrNull;
    if (d == null) return r.error(404, 'not_found', 'Not found');
    final body = await r.body();
    _deviceRings[d['id'] as String] = body['rings'] == true;
    return r.json(200, {...d, 'rings': body['rings'] == true});
  }

  Future<void> _signOutDevice(_Req r) {
    final d = devices.where((d) => d['id'] == r.params[0]).firstOrNull;
    if (d == null || d['canSignOut'] != true) {
      return r.error(404, 'not_found', 'Not found');
    }
    return r.empty(204);
  }

  /// How many times the app asked for SIP credentials (each one rotates the
  /// password on the real API; Q356-1 tests count them).
  int sipCredentialPosts = 0;

  Future<void> _sipCredentials(_Req r) {
    sipCredentialPosts++;
    r.req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    if (sipAccount case final account?) {
      return r.json(200, {
        'pushParam': 'voiceplatform-app',
        'instanceId': 'urn:uuid:${uid(0x6, 1)}',
        ...account(),
      });
    }
    return r.json(200, {
      'authUsername': 'mock-202-pixel8',
      // Random per call, as the real route rotates it. Mock only.
      'password': _token(),
      'domain': 'sip.demo-co.example',
      'outboundProxy': 'sip:sip.voiceplatform.example:5061;transport=tls',
      'displayName': 'Ava Nguyen',
      'expiresSeconds': 600,
      'pushParam': 'voiceplatform-app',
      // This device's own id, as the edge expects for +sip.instance.
      'instanceId': 'urn:uuid:${uid(0x6, 1)}',
    });
  }

  // ---------------------------------------------------------- directory

  Map<String, Object?> _presenceEntry(String ext) => {
    'extension': ext,
    'presence': _presence[ext],
    if (_presenceSince[ext] != null)
      'since': _presenceSince[ext]!.toIso8601String(),
  };

  Map<String, Object?> _colleague(Map<String, Object?> c) => {
    'userId': uid(0xa, c['n'] as int),
    'name': c['name'],
    'initials': c['initials'],
    'extension': '${c['n']}',
    if (c['team'] != null) 'team': c['team'],
    if (c['role'] != null) 'role': c['role'],
    if (c['mobile'] != null) 'mobile': c['mobile'],
    'presence': _presenceEntry('${c['n']}'),
  };

  Future<void> _colleagues(_Req r) => r.json(200, {
    'total': colleaguesTotal,
    'freeNow': _presence.values
        .where((p) => p == 'available' || p == 'mobile_only')
        .length,
    'items': [for (final c in colleagues) _colleague(c)],
  });

  Future<void> _sharedContacts(_Req r) {
    final q = r.query['q']?.toLowerCase();
    return r.json(200, [
      for (final c in sharedContacts)
        if (q == null ||
            (c['name'] as String).toLowerCase().contains(q) ||
            ((c['company'] as String?) ?? '').toLowerCase().contains(q))
          c,
    ]);
  }

  String get _presenceEtag =>
      '"${_presence.entries.map((e) => '${e.key}${e.value}').join().hashCode}"';

  Future<void> _presenceRoute(_Req r) {
    final etag = _presenceEtag;
    if (r.req.headers.value(HttpHeaders.ifNoneMatchHeader) == etag) {
      return r.empty(304);
    }
    r.req.response.headers.set(HttpHeaders.etagHeader, etag);
    return r.json(200, [for (final ext in _presence.keys) _presenceEntry(ext)]);
  }

  void _setPresence(String ext, String presence) {
    if (_presence[ext] == presence) return;
    _presence[ext] = presence;
    if (presence == 'on_call') {
      _presenceSince[ext] = DateTime.now().toUtc();
    } else {
      _presenceSince.remove(ext);
    }
    _broadcast('presence', _presenceEntry(ext));
  }

  void _broadcast(String event, Object data) {
    final frame = 'event: $event\ndata: ${jsonEncode(data)}\n\n';
    for (final s in _streams) {
      s.add(frame);
    }
  }

  Future<void> _events(_Req r) async {
    r.done = true;
    final res = r.req.response
      ..statusCode = 200
      ..bufferOutput = false
      ..headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      )
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    // One stream per device: a second one closes the first (contract).
    for (final s in _streams.toList()) {
      await s.close();
    }
    final out = StreamController<String>();
    _streams.add(out);
    final heartbeat = Timer.periodic(
      heartbeatEvery,
      (_) => out.add(': keep-alive\n\n'),
    );
    out.add(
      'event: presence.snapshot\ndata: ${jsonEncode({
        'items': [for (final ext in _presence.keys) _presenceEntry(ext)],
      })}\n\n',
    );
    out.add(
      'event: badges\ndata: ${jsonEncode({'recents': 2, 'messages': 1 - _readThreads.length.clamp(0, 1)})}\n\n',
    );
    _scriptTimer ??= Timer.periodic(presenceEvery, (_) {
      if (_streams.isEmpty) return;
      final step = presenceScript[_scriptStep++ % presenceScript.length];
      // A status set in the app stands until the app clears it.
      if (step['extension'] == '202' && _status != 'available') return;
      _setPresence(step['extension']!, step['presence']!);
    });
    try {
      await res.addStream(out.stream.map(utf8.encode));
    } catch (_) {
      // Client went away.
    } finally {
      heartbeat.cancel();
      _streams.remove(out);
      if (_streams.isEmpty) {
        _scriptTimer?.cancel();
        _scriptTimer = null;
      }
      await res.close().catchError((_) {});
    }
  }

  // ------------------------------------------------------------ history

  Future<void> _page(
    _Req r,
    List<Map<String, Object?>> items, {
    Map<String, Object?> extra = const {},
    String at = 'at',
    By by = By.row,

    /// A conversation's pages have their oldest text first.
    bool oldestFirst = false,
  }) {
    final page = pageOf(
      items,
      before: r.query['before'],
      limit: int.tryParse(r.query['limit'] ?? '') ?? 50,
      at: at,
      by: by,
    );
    if (page == null) return r.error(400, 'validation', 'limit');
    return r.json(200, {
      'items': oldestFirst ? page.items.reversed.toList() : page.items,
      'nextBefore': ?page.next,
      ...extra,
    });
  }

  Future<void> _history(_Req r) {
    final filter = r.query['filter'] ?? 'all';
    final mine = r.query['mine'] == 'true';
    final items = [
      for (final h in history)
        if ((filter == 'all' ||
                (filter == 'missed' &&
                    (h['outcome'] == 'missed' ||
                        h['outcome'] == 'voicemail')) ||
                (filter == 'voicemail' && h['outcome'] == 'voicemail')) &&
            (!mine || h['mine'] == true))
          h,
    ];
    return _page(
      r,
      items,
      extra: {
        // Voicemail: the new messages left, as the API's newVoicemailCount.
        'counts': {'missed': 2, 'voicemail': _newVoicemail().length},
      },
    );
  }

  // ---------------------------------------------------------- voicemail

  /// The messages still new: not heard, not deleted.
  List<Map<String, Object?>> _newVoicemail() => [
    for (final v in voicemails.map(_vm))
      if (!_deletedVoicemail.contains(v['id']) && v['heard'] != true) v,
  ];

  Future<void> _voicemailBoxes(_Req r) => r.json(200, [
    for (final b in voicemailBoxes)
      {
        ...b,
        'newCount': _newVoicemail().where((v) => v['boxId'] == b['id']).length,
      },
  ]);

  Map<String, Object?> _vm(Map<String, Object?> v) =>
      _heardChanged.contains(v['id'])
      ? {...v, 'heard': !(v['heard'] as bool)}
      : v;

  Future<void> _voicemails(_Req r) {
    final box = r.query['boxId'];
    final status = r.query['status'] ?? 'all';
    final items = [
      for (final v in voicemails.map(_vm))
        if (!_deletedVoicemail.contains(v['id']) &&
            (box == null || v['boxId'] == box) &&
            (status == 'all' || (status == 'new') == !(v['heard'] as bool)))
          v,
    ];
    return _page(r, items, by: By.position);
  }

  Map<String, Object?> _mediaUrl(String what) => {
    'url': '$basePath/media/${_token()}',
    'expiresAt': DateTime.now()
        .toUtc()
        .add(const Duration(minutes: 5))
        .toIso8601String(),
  };

  Future<void> _voicemailMedia(_Req r) {
    if (!voicemails.any((v) => v['id'] == r.params[0]) ||
        _deletedVoicemail.contains(r.params[0])) {
      return r.error(404, 'not_found', 'Not found');
    }
    return r.json(200, _mediaUrl(r.params[0]));
  }

  Future<void> _voicemailRead(_Req r) async {
    final v = voicemails.where((v) => v['id'] == r.params[0]).firstOrNull;
    if (v == null) return r.error(404, 'not_found', 'Not found');
    final body = await r.body();
    final heard = body['heard'] == true;
    if (heard == v['heard']) {
      _heardChanged.remove(v['id']);
    } else {
      _heardChanged.add(v['id'] as String);
    }
    return r.empty(204);
  }

  Future<void> _voicemailDelete(_Req r) {
    if (!voicemails.any((v) => v['id'] == r.params[0])) {
      return r.error(404, 'not_found', 'Not found');
    }
    _deletedVoicemail.add(r.params[0]);
    return r.empty(204);
  }

  Future<void> _putGreeting(_Req r) async {
    final kind = r.params[0];
    if (!const ['unavailable', 'busy', 'name'].contains(kind)) {
      return r.error(404, 'not_found', 'Not found');
    }
    final bytes = await r.bytes();
    if (bytes.length > 5 * 1024 * 1024) {
      return r.error(413, 'greeting_too_large', 'Up to 5 MB');
    }
    return r.json(200, {
      'kind': kind,
      'isCustom': true,
      'durationSeconds': 5,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> _pin(_Req r) async {
    final body = await r.body();
    final pin = body['pin'];
    if (pin is! String || !RegExp(r'^[0-9]{4,8}$').hasMatch(pin)) {
      return r.error(400, 'validation', 'pin');
    }
    final same = pin.split('').toSet().length == 1;
    final seq = '0123456789'.contains(pin) || '9876543210'.contains(pin);
    if (same || seq) {
      return r.error(422, 'pin_weak', 'Avoid repeated or sequential digits');
    }
    return r.empty(204);
  }

  Future<void> _recordingMedia(_Req r) {
    if (!recordings.any((x) => x['id'] == r.params[0])) {
      return r.error(404, 'not_found', 'Not found');
    }
    return r.json(200, _mediaUrl(r.params[0]));
  }

  Future<void> _media(_Req r) async {
    r.done = true;
    final res = r.req.response
      ..statusCode = 200
      ..headers.contentType = ContentType('audio', 'wav')
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..add(_toneWav());
    await res.close();
  }

  /// One second of a quiet 440 Hz tone, 8 kHz mono 16-bit.
  static Uint8List _toneWav() {
    const rate = 8000;
    final data = ByteData(rate * 2);
    for (var i = 0; i < rate; i++) {
      data.setInt16(
        i * 2,
        (sin(2 * pi * 440 * i / rate) * 3000).round(),
        Endian.little,
      );
    }
    final h = ByteData(44);
    void s(int o, String t) {
      for (var i = 0; i < 4; i++) {
        h.setUint8(o + i, t.codeUnitAt(i));
      }
    }

    s(0, 'RIFF');
    h.setUint32(4, 36 + rate * 2, Endian.little);
    s(8, 'WAVE');
    s(12, 'fmt ');
    h.setUint32(16, 16, Endian.little);
    h.setUint16(20, 1, Endian.little);
    h.setUint16(22, 1, Endian.little);
    h.setUint32(24, rate, Endian.little);
    h.setUint32(28, rate * 2, Endian.little);
    h.setUint16(32, 2, Endian.little);
    h.setUint16(34, 16, Endian.little);
    s(36, 'data');
    h.setUint32(40, rate * 2, Endian.little);
    return Uint8List.fromList([
      ...h.buffer.asUint8List(),
      ...data.buffer.asUint8List(),
    ]);
  }

  // ----------------------------------------------------------- messages

  Map<String, Object?> _thread(Map<String, Object?> t) =>
      _readThreads.contains(t['id']) ? {...t, 'unread': 0} : t;

  Future<void> _threads(_Req r) {
    final line = r.query['lineId'];
    final items = [
      for (final t in threads.map(_thread))
        if (line == null || t['lineId'] == line) t,
    ];
    final unread = items.fold<int>(0, (n, t) => n + (t['unread'] as int));
    return _page(
      r,
      items.take(mostThreads).toList(),
      extra: {'unreadTotal': unread},
      at: 'lastAt',
    );
  }

  Future<void> _threadMessages(_Req r) {
    final list = threadMessages[r.params[0]];
    if (list == null) return r.error(404, 'not_found', 'Not found');
    return _page(r, oldestFirst: true, by: By.time, [
      ...[
        ...list,
        ..._sent.where((m) => m['threadId'] == r.params[0]),
      ].reversed,
    ]);
  }

  Future<void> _readThread(_Req r) {
    if (!threads.any((t) => t['id'] == r.params[0])) {
      return r.error(404, 'not_found', 'Not found');
    }
    _readThreads.add(r.params[0]);
    _broadcast('badges', {'recents': 2, 'messages': 0});
    return r.empty(204);
  }

  Future<void> _send(_Req r) async {
    final body = await r.body();
    final text = body['text'];
    final line = smsLines.where((l) => l['id'] == body['lineId']).firstOrNull;
    if (line == null) {
      return r.error(403, 'no_permission', 'You cannot text from this line');
    }
    if (text is! String || text.isEmpty) {
      return r.error(400, 'validation', 'text');
    }
    if (text.length > 1530) {
      return r.error(422, 'too_long', 'More than 10 parts');
    }
    final thread = threads
        .where((t) => t['lineId'] == line['id'] && t['number'] == body['to'])
        .firstOrNull;
    final m = {
      'id': _uuid(),
      'threadId': thread?['id'] ?? _uuid(),
      'direction': 'out',
      'at': DateTime.now().toUtc().toIso8601String(),
      'kind': 'text',
      'text': text,
      'senderName': 'Ava',
      'status': 'queued',
    };
    _sent.add(m);
    return r.json(202, m);
  }
}

class _SignInRequest {
  _SignInRequest(this.email, this.secret, DateTime at)
    : createdAt = at,
      sentAt = at;
  final String email;
  final String secret;
  DateTime createdAt;
  DateTime sentAt;
  int attempts = 0;
  bool used = false;
}

class _RefreshState {
  _RefreshState(this.email, this.key);
  final String email;
  final Es256PublicKey key;
  bool rotated = false;
}

class _Req {
  _Req(this.req);
  final HttpRequest req;
  List<String> params = const [];
  bool done = false;

  Map<String, String> get query => req.uri.queryParameters;

  Uint8List? _bytes;

  Future<Uint8List> bytes() async {
    if (_bytes != null) return _bytes!;
    final b = BytesBuilder(copy: false);
    await for (final chunk in req) {
      b.add(chunk);
    }
    return _bytes = b.takeBytes();
  }

  Future<Map<String, Object?>> body() async {
    final raw = utf8.decode(await bytes());
    if (raw.isEmpty) return {};
    final v = jsonDecode(raw);
    return v is Map<String, Object?> ? v : {};
  }

  Future<void> json(int status, Object? body) async {
    done = true;
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await req.response.close();
  }

  Future<void> empty(int status) async {
    done = true;
    req.response.statusCode = status;
    await req.response.close();
  }

  Future<void> error(int status, String code, String message) =>
      json(status, {'error': code, 'message': message});
}
