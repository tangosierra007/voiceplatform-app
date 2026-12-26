import CryptoKit
import Foundation
import Security

/// The device key that binds this phone's refresh token (spec 22, Sign-in
/// item 6): a P-256 signing key made in the Secure Enclave, which it never
/// leaves. The keychain holds only the Enclave's encrypted handle, on this
/// device alone, readable after the first unlock because a call can wake the
/// app while the phone is locked. Same formats as Android's DeviceKeyStore.kt.
/// Nothing here logs.
final class DeviceKeyStore: DeviceKeysApi {
  #if targetEnvironment(simulator)
    // The simulator has no dependable Secure Enclave. A software key, and only
    // there: a phone's build has no such path.
    private typealias Signer = P256.Signing.PrivateKey
  #else
    private typealias Signer = SecureEnclave.P256.Signing.PrivateKey
  #endif

  static let alias = "voiceplatform.device.v1"

  private let service: String

  init(service: String = "au.com.voiceplatform.app.keys") {
    self.service = service
  }

  func ensureKey() throws -> DeviceKeyInfo {
    let key = try existingKey() ?? createKey()
    return DeviceKeyInfo(
      publicKeySpki: Self.base64Url(key.publicKey.derRepresentation),
      strongBox: Self.inSecureEnclave
    )
  }

  func sign(message: String) throws -> String {
    // A locked phone makes read() throw its own error. Once the handle can be
    // read the key can be used too, so one that won't load never will: the
    // phone was erased since.
    guard let key = try existingKey() else { throw Self.noKey }
    // CryptoKit hashes the message with SHA-256, as SHA256withECDSA does.
    let signature = try key.signature(for: Data(message.utf8))
    return Self.base64Url(signature.derRepresentation)
  }

  func deleteKey() throws {
    let status = SecItemDelete(item as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.keychain(status) }
  }

  // MARK: - Key

  /// Nil when there is none, or when the Enclave refuses the stored handle (it
  /// was made before the phone was erased). A keychain that can't be read is an
  /// error instead: replacing the key then would sign the phone out.
  private func existingKey() throws -> Signer? {
    guard let handle = try read() else { return nil }
    return try? Self.load(handle)
  }

  private func createKey() throws -> Signer {
    #if targetEnvironment(simulator)
      let key = Signer()
      let handle = key.rawRepresentation
    #else
      guard SecureEnclave.isAvailable,
        let access = SecAccessControlCreateWithFlags(
          nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil)
      else { throw PigeonError(code: "no_secure_enclave", message: "No Secure Enclave", details: nil) }
      let key = try Signer(accessControl: access)
      let handle = key.dataRepresentation
    #endif
    try store(handle)
    return key
  }

  private static func load(_ handle: Data) throws -> Signer {
    #if targetEnvironment(simulator)
      return try Signer(rawRepresentation: handle)
    #else
      return try Signer(dataRepresentation: handle)
    #endif
  }

  private static var inSecureEnclave: Bool {
    #if targetEnvironment(simulator)
      return false
    #else
      return true
    #endif
  }

  // MARK: - Keychain

  private var item: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: Self.alias,
      kSecAttrSynchronizable as String: false,
    ]
  }

  private func read() throws -> Data? {
    var query = item
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var found: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &found)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = found as? Data else { throw Self.keychain(status) }
    return data
  }

  private func store(_ handle: Data) throws {
    try deleteKey()
    var attributes = item
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    attributes[kSecValueData as String] = handle
    let status = SecItemAdd(attributes as CFDictionary, nil)
    guard status == errSecSuccess else { throw Self.keychain(status) }
  }

  // MARK: - Formats and errors

  /// base64url without padding, as Android's URL_SAFE, NO_WRAP and NO_PADDING.
  static func base64Url(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static let noKey = PigeonError(code: "no_key", message: "No device key", details: nil)

  private static func keychain(_ status: OSStatus) -> PigeonError {
    PigeonError(code: "keychain", message: "Keychain error \(status)", details: nil)
  }
}
