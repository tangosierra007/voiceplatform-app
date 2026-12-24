import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'device_keys.pigeon.dart';

/// The error code of [DeviceKeys.sign] when there is no key, or none that will
/// ever load again. A key that only can't be read now (an iPhone before its
/// first unlock, a busy keystore) fails with another.
const noDeviceKey = 'no_key';

/// The phone's device key (spec 22, Sign-in item 6): a P-256 key that never
/// leaves the phone's secure hardware (Android Keystore; the Secure Enclave
/// on iPhone). Its public half goes to the API when sign-in
/// completes; every refresh is signed with it.
abstract interface class DeviceKeys {
  /// Creates the key if needed; SPKI DER, base64url without padding.
  Future<String> publicKey();

  /// ECDSA P-256 SHA-256 over UTF-8 [message]; DER, base64url.
  Future<String> sign(String message);

  /// Forgets the key (signed out or revoked).
  Future<void> delete();
}

/// The Pigeon channel to it (Android: `keys/DeviceKeyStore.kt`). The iPhone
/// side answers the same three calls.
class KeystoreDeviceKeys implements DeviceKeys {
  KeystoreDeviceKeys([DeviceKeysApi? api]) : _api = api ?? DeviceKeysApi();
  final DeviceKeysApi _api;

  @override
  Future<String> publicKey() async => (await _api.ensureKey()).publicKeySpki;

  @override
  Future<String> sign(String message) => _api.sign(message);

  @override
  Future<void> delete() => _api.deleteKey();
}

final deviceKeysProvider = Provider<DeviceKeys>((ref) => KeystoreDeviceKeys());
