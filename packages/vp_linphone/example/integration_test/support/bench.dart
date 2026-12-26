import 'dart:convert';
import 'dart:io';

import 'package:call_engine/call_engine.dart';

/// The local SIP server in tool/sip_bench, as the tests use it. Its README has
/// the numbers, the scripts and the control API; everything the tests know about
/// them is in this file.
///
/// `tool/ios/call_tests.sh` starts the bench and passes its ready file in as the
/// VP_BENCH define, base64 of JSON. That names the file with the passwords; no
/// password is ever in a define, which would put it in the app.
final class Bench {
  Bench._(this._control, this._user, this.domain, this._proxy);

  static const _define = String.fromEnvironment('VP_BENCH');

  final Uri _control;
  final Map<String, Object?> _user;
  final String domain;
  final String _proxy;
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 5);

  static Future<Bench> connect() async {
    if (_define.isEmpty) throw StateError('No bench. Run these tests with tool/ios/call_tests.sh.');
    final ready = jsonDecode(utf8.decode(base64.decode(_define))) as Map<String, Object?>;
    // An app in the simulator can read the Mac's own files.
    final users = jsonDecode(File(ready['usersFile']! as String).readAsStringSync()) as Map<String, Object?>;
    final bench = Bench._(
      Uri.parse(ready['controlUrl']! as String),
      (users['users']! as List<Object?>).first! as Map<String, Object?>,
      users['domain']! as String,
      users['outboundProxy']! as String,
    );
    await bench.health();
    return bench;
  }

  // ---- the account

  String get user => _user['authUsername']! as String;
  String get password => _user['password']! as String;

  /// What push parameters look like on an iPhone. No push is sent to them.
  static const push = PushParams(
    provider: 'apns',
    prid: '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff',
    param: 'TEAMIDTEST.au.com.voiceplatform.vp-linphone-example.voip',
  );

  SipAccount account({String? password}) => SipAccount(
    authUsername: user,
    password: password ?? this.password,
    domain: domain,
    outboundProxy: _proxy,
    displayName: _user['displayName']! as String,
    expiresSeconds: _user['expiresSeconds']! as int,
    instanceId: _user['instanceId']! as String,
    push: push,
  );

  // ---- control

  Future<Map<String, Object?>> _send(String method, String path, [Object? body]) async {
    final request = await _http.openUrl(method, _control.resolve(path));
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      // Or it goes in chunks, which the bench doesn't read.
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    if (response.statusCode ~/ 100 != 2) throw StateError('sip_bench $method $path: ${response.statusCode} $text');
    return text.trim().isEmpty ? const {} : jsonDecode(text) as Map<String, Object?>;
  }

  Future<Map<String, Object?>> health() => _send('GET', '/health');

  /// The app's registration as the bench has it: its device id and which push
  /// parameters came with it. Null when there is none.
  Future<({String instance, Set<String> pushParams})?> registered() async {
    for (final r in ((await health())['registrations']! as List<Object?>).cast<Map<String, Object?>>()) {
      if (r['user'] == _user['name']) {
        return (instance: '${r['instance']}', pushParams: {...(r['pushParams']! as List<Object?>).cast<String>()});
      }
    }
    return null;
  }

  /// Emergency numbers that have reached the bench since it started. Never cleared.
  Future<int> emergencyNumbersSeen() async => (await health())['emergencyViolations']! as int;

  /// Ends its calls, and empties the trace and the facts. The registration stays.
  Future<void> reset() => _send('POST', '/reset');

  /// Drops every connection and starts the SIP server again. Back when it is up.
  Future<void> restart() => _send('POST', '/restart', {'downSeconds': 5});

  Future<void> ring(Incoming script) => _send('POST', '/ring', {'user': _user['name'], ...script.request});

  /// The far end of a call acts now, for example 'refer'.
  Future<void> act(BenchCall call, String action) => _send('POST', '/calls/${call.id}/do', {'action': action});

  Future<List<SipMessage>> trace() async => [
    for (final m in (await _send('GET', '/trace'))['messages']! as List<Object?>)
      SipMessage(m! as Map<String, Object?>),
  ];

  /// Every call and SIP message since the last reset, a line each, for a test that
  /// failed. Never throws.
  Future<String> summary() async {
    try {
      final calls = (await _send('GET', '/calls'))['calls']! as List<Object?>;
      final messages = (await _send('GET', '/trace'))['messages']! as List<Object?>;
      return [
        for (final c in calls.cast<Map<String, Object?>>())
          '${c['id']} ${c['number']} ${c['state']}, ended by ${c['endedBy']}, tones "${c['dtmf']}" '
              'of ${c['tonesFromApp']} the app sent',
        for (final m in messages.cast<Map<String, Object?>>())
          if (SipMessage(m) case final sip)
            '${'${m['at']}'.substring(11, 23)} ${m['from']} ${m['call'] ?? ''} ${sip.firstLine.split(' ').take(2).join(' ')}'
                '${sip.status == null ? '' : ' to ${sip.about}'}',
      ].join('\n');
    } catch (e) {
      return 'nothing: $e';
    }
  }

  /// The app's calls since the last reset, oldest first.
  Future<List<BenchCall>> calls() async => [
    for (final m in (await _send('GET', '/calls'))['calls']! as List<Object?>) BenchCall(m! as Map<String, Object?>),
  ];
}

/// Numbers the app can dial.
abstract final class Dial {
  static const echo = '701';
  static const neverAnswers = '704';
  static const busy = '705';
  static const declines = '706';
  static const noAnswer = '711';
  static const g722Only = '712';
  static const pcmaOnly = '713';
  static const keypad = '716';
  static const callerIdBack = '717';
  static const holdsUs = '718';
  static const tone = '719';

  // Media that isn't SRTP.
  static const plainAnswer = '731';
  static const plainEarlyMedia = '732';
  static const dropsCryptoLater = '733';
  static const holdsWithoutCrypto = '734';
  static const refusesSrtp = '735';

  /// Answers 302, to [tone].
  static const redirects = '736';
}

/// Calls the bench can make to the app.
enum Incoming {
  plainCall({'script': 'answer'}),
  withHeaders({
    'script': 'answer',
    'from': SentHeaders.number,
    'name': SentHeaders.name,
    'called': SentHeaders.called,
    'calledLabel': SentHeaders.calledLabel,
    'alsoRinging': SentHeaders.alsoRinging,
    'repeat': SentHeaders.repeat,
    'lastAnswered': SentHeaders.lastAnsweredBy,
    'lastAnsweredAt': SentHeaders.lastAnsweredAt,
  }),
  anonymous({'script': 'answer', 'anonymous': true}),

  // With a Contact of the call's own. The others all have the same one.
  plainOwnContact({'script': 'answer', 'ownContact': true}),
  otherOwnContact({'script': 'answer', 'from': '0355501235', 'ownContact': true}),
  anonymousOwnContact({'script': 'answer', 'anonymous': true, 'ownContact': true}),
  fromTheEcho({'script': 'answer', 'from': Dial.echo}),
  fromTheEchoOwnContact({'script': 'answer', 'from': Dial.echo, 'ownContact': true}),
  hangsUpAfterAnswer({'script': 'hangup', 'after': 3}),
  cancels({'script': 'cancel', 'after': 3}),
  answeredElsewhere({'script': 'elsewhere', 'after': 3}),
  lateOffer({'script': 'late-offer'}),

  // Media that isn't SRTP.
  plainOffer({'script': 'plain-offer'}),
  lateOfferPlain({'script': 'late-offer-plain'});

  const Incoming(this.request);
  final Map<String, Object?> request;
}

/// What [Incoming.withHeaders] sends.
abstract final class SentHeaders {
  static const number = '+61491570737';
  static const name = 'Ava Nguyen';
  static const called = '+61355501201';
  static const calledLabel = 'Sales group';
  static const alsoRinging = ["Mia's desk phone", 'Front desk DECT'];
  static const repeat = 3;
  static const lastAnsweredBy = 'Mia Chen';
  static const lastAnsweredAt = '2026-10-27T03:15:00Z';
}

/// One SIP message. The bench has already removed keys and passwords.
final class SipMessage {
  factory SipMessage(Map<String, Object?> m) {
    final text = (m['text']! as String).replaceAll('\r\n', '\n');
    final split = text.indexOf('\n\n');
    final head = (split < 0 ? text : text.substring(0, split)).split('\n');
    return SipMessage._(
      fromApp: '${m['from']}'.startsWith('app'),
      firstLine: head.first,
      headers: {
        for (final line in head.skip(1))
          if (line.contains(':'))
            line.substring(0, line.indexOf(':')).trim().toLowerCase(): line.substring(line.indexOf(':') + 1).trim(),
      },
      body: split < 0 ? '' : text.substring(split + 2),
    );
  }

  SipMessage._({required this.fromApp, required this.firstLine, required this.headers, required this.body});

  final bool fromApp;
  final String firstLine;
  final Map<String, String> headers;
  final String body;

  int? get status => firstLine.startsWith('SIP/2.0 ') ? int.tryParse(firstLine.split(' ')[1]) : null;
  String? get method => status == null ? firstLine.split(' ').first : null;

  /// The method it belongs to, also for an answer.
  String get about => this['cseq'].split(' ').last;
  String operator [](String header) => headers[header.toLowerCase()] ?? '';

  /// Audio in the SDP that isn't SRTP.
  bool get offersPlainAudio => body.contains('m=audio') && (!body.contains('a=crypto:') || body.contains('RTP/AVP '));
}

/// What the bench saw of one call.
final class BenchCall {
  BenchCall(this._m);
  final Map<String, Object?> _m;

  Map<String, Object?> _part(String name) => (_m[name] as Map<String, Object?>?) ?? const {};

  String get id => '${_m['id']}';
  String get number => '${_m['number']}';

  /// Both sides agreed keys, and what the app sent could be decrypted.
  bool get srtpGood => _part('srtp')['good'] == true;

  /// RTP packets.
  int get fromApp => _part('rtp')['packetsFromApp']! as int;
  int get toApp => _part('rtp')['packetsToApp']! as int;

  /// Counted on a fault call; on any other, plain audio would make [srtpGood] false.
  int get plainFromApp => _part('rtp')['plainPacketsFromApp']! as int;

  /// The app's side: sendrecv, sendonly, recvonly or inactive.
  String get direction => '${_m['mediaDirection']}';

  /// The keypad digits FreeSWITCH heard.
  String get dtmf => _m['dtmf'] as String? ?? '';

  /// How many tones left the app and passed the bench's relay.
  int get tonesSent => _m['tonesFromApp'] as int? ?? 0;

  /// The app's X-VP-Caller-Id.
  String? get callerId => _m['callerId'] as String?;

  /// The last final answer to the INVITE; null while it rings.
  int? get finalStatus => _m['finalStatus'] as int?;

  List<Map<String, Object?>> get refers => [...?(_m['refers'] as List<Object?>?)?.cast<Map<String, Object?>>()];

  /// On a fault call: what the app did about it, as the bench judges it.
  Fault? get fault => _m['fault'] == null ? null : Fault(_part('fault'));
}

final class Fault {
  Fault(Map<String, Object?> m)
    : verdict = '${m['verdict']}',
      appDid = '${m['appDid']}',
      status = m['status'] as int?,
      secondsToEnd = (m['secondsToEnd'] as num?)?.toDouble(),
      plainFromApp = m['plainPacketsFromApp'] as int? ?? 0;

  /// pass, fail or pending.
  final String verdict;
  final String appDid;
  final int? status;

  /// From the plain media to the end of the call; null when the app refused it and the call went on.
  final double? secondsToEnd;
  final int plainFromApp;
}
