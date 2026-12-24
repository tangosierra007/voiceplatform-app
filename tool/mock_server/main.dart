// Runs the mock app API on http://localhost:3000/app/v1 (the contract's mock
// server URL). From the Android emulator it is http://10.0.2.2:3000/app/v1:
//
//   dart run tool/mock_server/main.dart
//   flutter run
//
// then sign in as ava@democo.example with code 123456 (SignInFixtures).
//
// Options: --port <n>, --host <address> (default 127.0.0.1; 0.0.0.0 for a
// phone on the LAN), --presence-every <seconds>, --minimum-version <x.y.z>,
// --recommended-version <x.y.z>, --access-seconds <n> (how long an access token
// lasts, 900 by default: the first request after that makes the app refresh).
// Sign-in values: SignInFixtures in fixtures.dart.
//
// Each refresh and late sign-out prints a line that says whether the device
// key's signature was right.
//
// For a real phone and real calls, with the SIP bench:
// --tls <PEM file with the certificate and its key>, --allow <the phone's
// address, the only one answered>, --sip-users <the bench's users.json> and
// --sip-user <name in it, app1 by default>. Nothing in that file is printed.
import 'dart:convert';
import 'dart:io';

import 'server.dart';

Future<void> main(List<String> args) async {
  String? opt(String name) {
    final i = args.indexOf('--$name');
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  Never refuse(String why) {
    stderr.writeln('mock server: $why');
    exit(64);
  }

  final host = opt('host'), tls = opt('tls'), allow = opt('allow');
  final users = opt('sip-users');
  final accessSeconds = int.tryParse(opt('access-seconds') ?? '900') ?? 0;
  if (accessSeconds < 1) refuse('--access-seconds takes a whole number');
  final onlyFor = allow == null ? null : InternetAddress.tryParse(allow);
  if (allow != null && onlyFor == null) refuse('--allow takes one address');
  if (users != null &&
      host != null &&
      InternetAddress.tryParse(host)?.isLoopback != true &&
      (tls == null || allow == null)) {
    refuse('--sip-users on the network needs --tls and --allow');
  }

  Map<String, Object?> benchAccount() {
    final file =
        jsonDecode(File(users!).readAsStringSync()) as Map<String, Object?>;
    final name = opt('sip-user') ?? 'app1';
    final user = (file['users']! as List)
        .cast<Map<String, Object?>>()
        .firstWhere((u) => u['name'] == name);
    return {
      for (final k in const ['domain', 'outboundProxy']) k: file[k],
      for (final k in const [
        'authUsername',
        'password',
        'displayName',
        'expiresSeconds',
      ])
        k: user[k],
    };
  }

  if (users != null) {
    // Found out now, not when the phone asks. Never the file's own words.
    try {
      benchAccount();
    } catch (_) {
      refuse("--sip-users: no such user, or the bench isn't running");
    }
  }

  final server = await MockServer.start(
    port: int.tryParse(opt('port') ?? '') ?? 3000,
    address:
        InternetAddress.tryParse(host ?? '') ?? InternetAddress.loopbackIPv4,
    tls: tls == null
        ? null
        : (SecurityContext()
            ..useCertificateChain(tls)
            ..usePrivateKey(tls)),
    allow: onlyFor,
    sipAccount: users == null ? null : benchAccount,
    presenceEvery: Duration(
      seconds: int.tryParse(opt('presence-every') ?? '') ?? 5,
    ),
    minimumVersion: opt('minimum-version') ?? '1.0.0',
    recommendedVersion: opt('recommended-version'),
    accessLifetime: Duration(seconds: accessSeconds),
    onSignature: (line) =>
        stdout.writeln('${DateTime.now().toIso8601String()} $line'),
  );
  stdout.writeln('Mock app API on ${server.baseUri}');
  ProcessSignal.sigint.watch().listen((_) async {
    await server.close();
    exit(0);
  });
}
