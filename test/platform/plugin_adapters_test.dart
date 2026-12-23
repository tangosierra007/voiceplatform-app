// The thin adapters over plugins, each against a platform side kept in
// memory: a fake Pigeon API, a fake LocalAuthentication, or a channel
// handler that answers as the plugin's native half would. Nothing reaches a
// keystore, a permission dialog, the address book or liblinphone.
import 'package:call_engine/call_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:voiceplatform_app/auth/app_lock.dart';
import 'package:voiceplatform_app/calls/call_actions.dart';
import 'package:voiceplatform_app/calls/directory.dart';
import 'package:voiceplatform_app/engine/engine_provider.dart';
import 'package:voiceplatform_app/engine/fake_call_engine.dart';
import 'package:voiceplatform_app/engine/kept_account.dart';
import 'package:voiceplatform_app/platform/device_keys.dart';
import 'package:voiceplatform_app/platform/device_keys.pigeon.dart';
import 'package:vp_linphone/vp_linphone.dart';

/// The Pigeon API in memory: no Android Keystore.
class _KeysApi extends DeviceKeysApi {
  final calls = <String>[];

  @override
  Future<DeviceKeyInfo> ensureKey() async {
    calls.add('ensureKey');
    return DeviceKeyInfo(publicKeySpki: 'spki-test', strongBox: true);
  }

  @override
  Future<String> sign(String message) async {
    calls.add('sign $message');
    return 'sig-$message';
  }

  @override
  Future<void> deleteKey() async => calls.add('deleteKey');
}

/// LocalAuthentication without the device: [answer] or [error].
class _LocalAuth implements LocalAuthentication {
  _LocalAuth({this.supported = true, this.answer = true, this.error});
  bool supported;
  bool answer;
  Object? error;
  final reasons = <String>[];

  @override
  Future<bool> isDeviceSupported() async => supported;

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #authenticate) {
      reasons.add(i.namedArguments[#localizedReason]! as String);
      final e = error;
      if (e != null) return Future<bool>.error(e);
      return Future<bool>.value(answer);
    }
    return super.noSuchMethod(i);
  }
}

const _permissionsChannel = MethodChannel(
  'flutter.baseflow.com/permissions/methods',
);
const _contactsChannel = MethodChannel('flutter_contacts');

/// permission_handler's native half: what is granted, what a request grants,
/// and which method throws (a prompt already open).
class _Permissions {
  final granted = <int>{};
  bool grantOnRequest = true;
  String? throwOn;
  final log = <String>[];

  Future<Object?> handle(MethodCall call) async {
    log.add(call.method);
    if (call.method == throwOn) {
      throw PlatformException(code: 'busy', message: 'A request is open');
    }
    switch (call.method) {
      case 'checkPermissionStatus':
        return granted.contains(call.arguments) ? 1 : 0;
      case 'requestPermissions':
        final asked = (call.arguments as List).cast<int>();
        if (grantOnRequest) granted.addAll(asked);
        return {for (final p in asked) p: grantOnRequest ? 1 : 0};
      case 'openAppSettings':
        return true;
    }
    return null;
  }
}

/// The engine's Pigeon host channel for [method] (no suffix).
BasicMessageChannel<Object?> _host(String method) =>
    BasicMessageChannel<Object?>(
      'dev.flutter.pigeon.vp_linphone.VpLinphoneHostApi.$method',
      const StandardMessageCodec(),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('KeystoreDeviceKeys', () {
    test('passes each call to the Pigeon API and returns its answer', () async {
      final api = _KeysApi();
      final keys = KeystoreDeviceKeys(api);
      expect(await keys.publicKey(), 'spki-test');
      expect(await keys.sign('refresh-1'), 'sig-refresh-1');
      await keys.delete();
      expect(api.calls, ['ensureKey', 'sign refresh-1', 'deleteKey']);
    });

    test('made without an API, it builds its own (and sends nothing yet)', () {
      expect(KeystoreDeviceKeys(), isA<DeviceKeys>());
    });
  });

  group('LocalAuthBiometrics', () {
    test('available is what the device says', () async {
      final auth = _LocalAuth(supported: false);
      expect(await LocalAuthBiometrics(auth).isAvailable(), isFalse);
      auth.supported = true;
      expect(await LocalAuthBiometrics(auth).isAvailable(), isTrue);
    });

    test('authenticate asks with the reason and returns the answer', () async {
      final auth = _LocalAuth(answer: true);
      final b = LocalAuthBiometrics(auth);
      expect(await b.authenticate('Unlock VoicePlatform'), isTrue);
      auth.answer = false;
      expect(await b.authenticate('Unlock again'), isFalse);
      expect(auth.reasons, ['Unlock VoicePlatform', 'Unlock again']);
    });

    test(
      'a check that throws (no lock set, locked out) counts as no',
      () async {
        final auth = _LocalAuth(error: PlatformException(code: 'NotAvailable'));
        expect(await LocalAuthBiometrics(auth).authenticate('Unlock'), isFalse);
      },
    );

    test('made without one, it builds its own LocalAuthentication', () {
      expect(LocalAuthBiometrics(), isA<Biometrics>());
    });
  });

  group('DeviceMicPermission (permission_handler channel in memory)', () {
    late _Permissions p;
    setUp(() {
      p = _Permissions();
      messenger.setMockMethodCallHandler(_permissionsChannel, p.handle);
    });
    tearDown(
      () => messenger.setMockMethodCallHandler(_permissionsChannel, null),
    );

    const mic = DeviceMicPermission();

    test('granted is the microphone status', () async {
      expect(await mic.isGranted(), isFalse);
      p.granted.add(Permission.microphone.value);
      expect(await mic.isGranted(), isTrue);
    });

    test('request: true when the person allows it, false when not', () async {
      p.grantOnRequest = false;
      expect(await mic.request(), isFalse);
      p.grantOnRequest = true;
      expect(await mic.request(), isTrue);
      expect(p.log.where((m) => m == 'requestPermissions'), hasLength(2));
    });

    test('a prompt already open: the answer is what is granted now', () async {
      p.throwOn = 'requestPermissions';
      expect(await mic.request(), isFalse);
      p.granted.add(Permission.microphone.value);
      expect(await mic.request(), isTrue);
      expect(p.log.last, 'checkPermissionStatus');
    });

    test('Settings opens the app page', () async {
      await mic.openSettings();
      expect(p.log, ['openAppSettings']);
    });

    test('notifications: asked only when not granted yet', () async {
      await mic.requestNotifications();
      expect(p.log, ['checkPermissionStatus', 'requestPermissions']);
      p.log.clear();
      await mic.requestNotifications();
      expect(p.log, ['checkPermissionStatus']);
    });

    test('Bluetooth: asked only when not granted yet', () async {
      await mic.requestBluetooth();
      expect(p.log, ['checkPermissionStatus', 'requestPermissions']);
      p.log.clear();
      await mic.requestBluetooth();
      expect(p.log, ['checkPermissionStatus']);
    });

    test('notification and Bluetooth asks that throw are left alone', () async {
      p.throwOn = 'checkPermissionStatus';
      await mic.requestNotifications();
      await mic.requestBluetooth();
      expect(p.log, ['checkPermissionStatus', 'checkPermissionStatus']);
    });
  });

  group('DevicePhoneContacts (permission and address book in memory)', () {
    late _Permissions p;
    late List<Object?> contacts;
    late List<MethodCall> reads;
    setUp(() {
      p = _Permissions();
      reads = [];
      contacts = [];
      messenger.setMockMethodCallHandler(_permissionsChannel, p.handle);
      messenger.setMockMethodCallHandler(_contactsChannel, (call) async {
        reads.add(call);
        return contacts;
      });
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(_permissionsChannel, null);
      messenger.setMockMethodCallHandler(_contactsChannel, null);
    });

    const source = DevicePhoneContacts();

    test('request: the system answer; a request that throws is a no', () async {
      p.grantOnRequest = false;
      expect(await source.request(), isFalse);
      p.grantOnRequest = true;
      expect(await source.request(), isTrue);
      p.throwOn = 'requestPermissions';
      expect(await source.request(), isFalse);
    });

    test('not granted: nothing is read from the address book', () async {
      expect(await source.readIfAllowed(), isEmpty);
      expect(reads, isEmpty);
    });

    test('granted: names and phone numbers only, with each label', () async {
      p.granted.add(Permission.contacts.value);
      contacts = [
        const Contact(
          id: 'c1',
          displayName: 'Alex Test',
          phones: [
            Phone(number: '0491 570 006', label: Label(PhoneLabel.mobile)),
            Phone(
              number: '(03) 5550 1234',
              label: Label(PhoneLabel.custom, r'_$!<Studio>!$_'),
            ),
          ],
        ).toJson(),
        // No name, or no number: left out.
        const Contact(
          id: 'c2',
          phones: [Phone(number: '0491 570 110')],
        ).toJson(),
        const Contact(id: 'c3', displayName: 'No Number').toJson(),
      ];
      final read = await source.readIfAllowed();
      expect(reads.single.method, 'crud.getAll');
      expect(read, hasLength(1));
      final c = read.single;
      expect(c.name, 'Alex Test');
      expect(c.id, 'c1');
      expect(c.key, 'c1');
      expect(c.numbers, ['0491 570 006', '(03) 5550 1234']);
      expect(c.labels, ['mobile', 'Studio']);
      expect(c.labelAt(1), 'Studio');
      expect(c.labelAt(2), 'phone');
    });

    test('an address book that fails to read gives no contacts', () async {
      p.granted.add(Permission.contacts.value);
      messenger.setMockMethodCallHandler(_contactsChannel, (call) async {
        throw PlatformException(code: 'read_failed');
      });
      expect(await source.readIfAllowed(), isEmpty);
    });
  });

  group('the kept SIP account with the liblinphone engine', () {
    final sent = <String, Object?>{};
    late ProviderContainer c;

    void answer(String method, Object? value) {
      messenger.setMockDecodedMessageHandler<Object?>(_host(method), (m) async {
        sent[method] = m;
        return <Object?>[value];
      });
    }

    setUp(() {
      sent.clear();
      c = ProviderContainer(
        overrides: [callEngineProvider.overrideWithValue(VpLinphoneEngine())],
      );
    });
    tearDown(() {
      c.dispose();
      for (final m in [
        'keptAccountIssuedAt',
        'registerKept',
        'forgetKeptAccount',
      ]) {
        messenger.setMockDecodedMessageHandler<Object?>(_host(m), null);
      }
    });

    test('its issue time comes from the engine, in UTC', () async {
      final kept = c.read(keptSipAccountProvider)!;
      answer('keptAccountIssuedAt', 1766448000000);
      expect(
        await kept.issuedAt(),
        DateTime.fromMillisecondsSinceEpoch(1766448000000, isUtc: true),
      );
      answer('keptAccountIssuedAt', null);
      expect(await kept.issuedAt(), isNull);
    });

    test(
      'register passes the push params, or none, and returns the answer',
      () async {
        final kept = c.read(keptSipAccountProvider)!;
        answer('registerKept', true);
        expect(
          await kept.register(
            push: const PushParams(
              provider: 'fcm',
              prid: 'prid-1',
              param: 'p-1',
            ),
          ),
          isTrue,
        );
        expect(sent['registerKept'], ['fcm', 'prid-1', 'p-1']);
        answer('registerKept', false);
        expect(await kept.register(), isFalse);
        expect(sent['registerKept'], [null, null, null]);
      },
    );

    test('wipe asks the engine to forget it', () async {
      final kept = c.read(keptSipAccountProvider)!;
      answer('forgetKeptAccount', null);
      await kept.wipe();
      expect(sent.containsKey('forgetKeptAccount'), isTrue);
    });

    test('with the fake engine there is no kept account', () {
      final f = ProviderContainer(
        overrides: [callEngineProvider.overrideWithValue(FakeCallEngine())],
      );
      addTearDown(f.dispose);
      expect(f.read(keptSipAccountProvider), isNull);
    });
  });
}
