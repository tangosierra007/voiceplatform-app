import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:voiceplatform_app/diagnostics/diagnostics.dart';

/// Records the bytes of every envelope, exactly as they would go on the wire.
class RecordingTransport implements Transport {
  RecordingTransport(this.options);
  final SentryOptions options;
  final sent = <String>[];

  @override
  Future<SentryId?> send(SentryEnvelope envelope) async {
    final bytes = <int>[];
    await for (final chunk in envelope.envelopeStream(options)) {
      bytes.addAll(chunk);
    }
    sent.add(utf8.decode(bytes, allowMalformed: true));
    return SentryId.newId();
  }
}

/// The wire with the SDK's random and machine-dependent values masked: JSON
/// numbers, hex ids (event, trace and span ids) and ISO times. A random
/// event_id can hold a fake such as '0491' or 'ab12' (FU477), so the fakes
/// are looked for in this, not in the raw wire.
String withoutRandomValues(String wire) => wire
    .replaceAll(RegExp(r':-?\d+(\.\d+)?(?=[,}\]])'), ':0')
    .replaceAll(RegExp(r'"[0-9a-f]{16,32}"'), '"id"')
    .replaceAll(RegExp(r'\d{4}-\d\d-\d\dT[\d:.]+Z?'), 'time');

/// The images a stack trace needs, with their paths as each phone has them.
class _Images implements EventProcessor {
  _Images(this.container, this.imageId);
  final String container;
  final String imageId;

  @override
  SentryEvent apply(SentryEvent event, Hint hint) => event
    ..debugMeta = DebugMeta(
      images: [
        DebugImage(
          type: 'macho',
          debugId: imageId,
          codeFile:
              '/private/var/containers/Bundle/Application/$container/Runner.app/Frameworks/App.framework/App',
        ),
        DebugImage(
          type: 'elf',
          debugId: imageId,
          codeFile: '/data/app/~~AbCdEfGh==/au.com.voiceplatform.app-IjKlMnOp==/lib/arm64/libapp.so',
        ),
      ],
    );
}

// APP9 and APP12, end to end: a crash carrying a fake password, token, code,
// email, phone number and contact goes through the real SDK pipeline with the
// app's settings, and what reaches the transport is scrubbed.
void main() {
  const password = 'fakeSipPassw0rd-xyz';
  // Built at run time so the secret scan doesn't take the fake for a real one.
  final token = [
    'vp',
    'rt',
    List.generate(32, (i) => '9b8c7d6e5f4a'[i % 12]).join(),
  ].join('_');
  const code = '482913';
  const email = 'ava.nguyen@example.com';
  const phone = '0491 570 737';
  const contactName = 'Mia Thompson';

  late RecordingTransport recorder;
  final scrubber = DiagnosticsScrubber()..addSecret(password);

  setUp(() async {
    scrubber.rememberAddressBookValues([contactName]);
    late SentryOptions opts;
    await Sentry.init((o) {
      opts = o;
      o.dsn = 'https://public@glitchtip.example.invalid/1';
      o.release = Diagnostics.release('1.0.0', '42');
      o.environment = 'dev';
      recorder = RecordingTransport(o);
      o.transport = recorder;
      Diagnostics.applyPrivacy(o, scrubber);
    });
    Diagnostics.installScrubbingTransport(opts, scrubber);
  });

  tearDown(() async {
    await Sentry.close();
    scrubber.forgetAddressBookValues();
  });

  test('a crash reaches the transport scrubbed', () async {
    Sentry.addBreadcrumb(
      Breadcrumb(
        category: 'auth',
        message: 'refresh with refresh_token=$token for $email',
      ),
    );
    Sentry.addBreadcrumb(
      Breadcrumb(category: 'contacts', message: 'loaded $contactName $phone'),
    );
    await Sentry.configureScope((scope) async {
      await scope.setContexts('call', {
        'remote': phone,
        'contacts': [contactName],
      });
      await scope.setTag('code', code);
      scope.addAttachment(
        SentryAttachment.fromIntList(
          utf8.encode(
            'Authorization: Digest response="ab12"\npassword=$password\ncode $code',
          ),
          'engine.log',
          contentType: 'text/plain',
        ),
      );
      scope.addAttachment(
        SentryAttachment.fromIntList(
          [0, 1, 2],
          'screen.png',
          contentType: 'image/png',
        ),
      );
    });

    try {
      throw StateError(
        'sign-in failed: password=$password token=$token code $code for $email at $phone ($contactName)',
      );
    } catch (e, st) {
      await Sentry.captureException(e, stackTrace: st);
    }

    expect(recorder.sent, hasLength(1));
    final wire = recorder.sent.single;
    expect(wire, contains('"type":"event"'));
    expect(wire, contains('StateError'));
    expect(wire, contains('voiceplatform-app@1.0.0+42'));
    final masked = withoutRandomValues(wire);
    for (final secret in [
      password,
      token,
      code,
      email,
      contactName,
      'ab12',
      '0491',
      '570 737',
    ]) {
      expect(masked, isNot(contains(secret)), reason: secret);
    }
    // No 6-digit run in any text: SDK numbers (memory sizes), hex ids,
    // timestamps and the SDK's device and OS contexts (kernel versions such
    // as 6.8.0-1017) aside.
    const sdkContexts = {
      'os',
      'device',
      'app',
      'runtime',
      'runtimes',
      'culture',
      'trace',
      'flutter_context',
      'dart_context',
    };
    final withoutSdkContexts = wire
        .split('\n')
        .map((line) {
          try {
            final json = jsonDecode(line);
            if (json is Map && json['contexts'] is Map) {
              (json['contexts'] as Map).removeWhere(
                (k, _) => sdkContexts.contains(k),
              );
              return jsonEncode(json);
            }
          } catch (_) {}
          return line;
        })
        .join('\n');
    final text = withoutRandomValues(withoutSdkContexts);
    expect(RegExp(r'\d(?:[ ()\-./]{0,3}\d){5,}').firstMatch(text)?[0], isNull);
    expect(wire, contains('engine.log'));
    expect(wire, isNot(contains('screen.png')));
    expect(wire, isNot(contains('"user"')));
    expect(wire, isNot(contains('"category":"contacts"')));
  });

  test('random SDK values cannot fail the fake check (FU477)', () {
    // An event_id, a sent_at and a timestamp that happen to hold the fakes,
    // as event_id 4a030133718049... did on app main on 23 Dec.
    const wire =
        '{"event_id":"4a030133718049100491ab12482913ff",'
        '"sent_at":"2026-12-23T07:04:59.049123Z"}\n'
        '{"timestamp":1766473491.0491,"memory_size":4829130491}';
    final masked = withoutRandomValues(wire);
    for (final fake in ['0491', 'ab12', '482913']) {
      expect(wire, contains(fake), reason: 'the raw wire holds $fake');
      expect(masked, isNot(contains(fake)), reason: fake);
    }
    // A fake in a value the app sets is still seen.
    for (final leak in [
      '{"message":"at $phone"}',
      '{"tags":{"code":"$code"}}',
      'Authorization: Digest response="ab12"',
    ]) {
      expect(withoutRandomValues(leak), leak);
    }
  });

  // What sentry-cocoa 9.37.1 hands over with every report from an iPhone, as its
  // source has it: SentryScopeContextEnricher, SentryExtraContextProvider,
  // installationID (loadContexts in SentryFlutterPlugin.swift), and the images'
  // paths. The device fields after them are Android's.
  test(
    'nothing that stands for one installation reaches the transport',
    () async {
      const hash = '0f1e2d3c4b5a69788796a5b4c3d2e1f001234567';
      const installation = '6B29FC40-CA47-1067-B31D-00DD010662DA';
      const container = '3F2504E0-4F89-11D3-9A0C-0305E82C3301';
      const imageId = '550e8400-e29b-41d4-a716-446655440000';
      await Sentry.configureScope((scope) async {
        await scope.setUser(SentryUser(id: installation));
        await scope.setContexts(
          SentryApp.type,
          SentryApp.fromJson({
            'app_start_time': '2026-12-23T01:02:03Z',
            'device_app_hash': hash,
            'build_type': 'test',
            'app_identifier': 'au.com.voiceplatform.app',
            'app_version': '1.0.9',
            'app_id': imageId,
            'app_memory': 12345678,
          }),
        );
        await scope.setContexts(
          SentryDevice.type,
          SentryDevice.fromJson({
            'model': 'iPhone18,1',
            'model_id': 'D93AP',
            'arch': 'arm64',
            'memory_size': 8000000000,
            'id': installation,
            'name': "Mia's iPhone",
            'boot_time': '2026-12-20T11:12:13.000Z',
            'storage_size': 255987654321,
            'free_storage': 98765432109,
          }),
        );
        scope.addEventProcessor(_Images(container, imageId));
      });
      await Sentry.captureException(
        StateError('x'),
        stackTrace: StackTrace.current,
      );

      final wire = recorder.sent.single;
      for (final its in [
        hash,
        installation,
        container,
        '01:02:03',
        '11:12:13',
        '255987654321',
        '98765432109',
        'Mia',
        'AbCdEfGh',
        'IjKlMnOp',
      ]) {
        expect(wire, isNot(contains(its)), reason: its);
      }
      // What a fault is found with stays.
      for (final kept in [
        'iPhone18,1',
        '8000000000',
        '"build_type":"test"',
        '1.0.9',
        imageId,
        'Runner.app/Frameworks/App.framework/App',
        'lib/arm64/libapp.so',
      ]) {
        expect(wire, contains(kept), reason: kept);
      }
    },
  );

  test('no PII defaults', () {
    final o = SentryFlutterOptions();
    Diagnostics.applyPrivacy(o, scrubber);
    Diagnostics.applyFlutterPrivacy(o);
    expect(o.sendDefaultPii, isFalse);
    expect(o.attachScreenshot, isFalse);
    expect(o.attachViewHierarchy, isFalse);
    expect(o.enableUserInteractionBreadcrumbs, isFalse);
    expect(o.enableNativeCrashHandling, isFalse);
    expect(o.anrEnabled, isFalse);
    expect(o.enableAutoNativeBreadcrumbs, isFalse);
    // The iPhone's native SDK: its own events never pass the Dart scrubber.
    expect(o.enableAppHangTracking, isFalse);
    expect(o.enableWatchdogTerminationTracking, isFalse);
    expect(o.captureNativeFailedRequests, isFalse);
    expect(o.recordHttpBreadcrumbs, isFalse);
    // A session carries the installation's id (SentrySession.swift, "did").
    expect(o.enableAutoSessionTracking, isFalse);
    expect(o.replay.sessionSampleRate ?? 0, 0);
    expect(o.replay.onErrorSampleRate ?? 0, 0);
  });

  test('off without a DSN (debug and test builds)', () {
    expect(Diagnostics.dsn, isEmpty);
    expect(Diagnostics.enabled, isFalse);
    expect(Diagnostics.environment, 'dev');
  });
}
