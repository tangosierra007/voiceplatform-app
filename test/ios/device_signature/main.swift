// Runs the app's own DeviceKeyStore.swift on a Mac, whose Secure Enclave is the
// iPhone's, for device_signature_test.dart. Signs each argument with one new key
// and prints what the app would send. The functions below stand in for the
// keychain, so nothing is kept: the key is gone when this ends.
import Foundation
import Security

private var kept: Data?

func SecItemAdd(_ item: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
  kept = (item as NSDictionary)[kSecValueData] as? Data
  return errSecSuccess
}

func SecItemCopyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
  guard let kept else { return errSecItemNotFound }
  result?.pointee = kept as CFData
  return errSecSuccess
}

func SecItemDelete(_ query: CFDictionary) -> OSStatus {
  kept = nil
  return errSecSuccess
}

// From DeviceKeysApi.g.swift, which needs Flutter.
protocol DeviceKeysApi {}
struct DeviceKeyInfo {
  var publicKeySpki: String
  var strongBox: Bool
}
struct PigeonError: Error {
  let code: String
  let message: String?
  let details: Any?
}

let store = DeviceKeyStore(service: "test")
let key = try store.ensureKey()
let signed = try CommandLine.arguments.dropFirst().map {
  ["publicKey": key.publicKeySpki, "message": $0, "signature": try store.sign(message: $0)]
}
print(String(decoding: try JSONSerialization.data(withJSONObject: signed, options: .sortedKeys), as: UTF8.self))
