import Foundation
import Security
import VpCore

/// Keeps the account across restarts of the app, so a push can wake the engine
/// and register while nothing else is running (spec 22: credentials in memory
/// and the platform keystore only). One keychain item, this device only: never
/// in a backup, never in iCloud. Readable from the first unlock after a restart
/// on, so a push on a locked phone can register. Nothing here is readable back
/// through the Flutter API (APP4). Cleared by unregister().
struct CredentialStore {
  struct Failure: Error {
    let status: OSStatus
  }

  private static let markKey = "vp_linphone.account_kept"

  private var item: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "au.com.voiceplatform.vp_linphone",
      kSecAttrAccount as String: "sip-account",
      kSecAttrSynchronizable as String: false,
    ]
  }

  func save(_ record: EngineAccountRecord) throws {
    let values: [String: Any] = [
      kSecValueData as String: try record.encoded(),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(item.merging(values) { $1 } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Failure(status: status) }
    UserDefaults.standard.set(true, forKey: Self.markKey)
  }

  /// Nil when nobody is signed in; throws when there may be an account but it
  /// can't be read (before the first unlock after a restart).
  func load() throws -> EngineAccountRecord? {
    let query = item.merging([
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]) { $1 }
    var found: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &found)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = found as? Data else { throw Failure(status: status) }
    return EngineAccountRecord.decode(data)
  }

  @discardableResult
  func clear() -> Bool {
    let status = SecItemDelete(item as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }

  /// The keychain outlives a deleted app: an account from an earlier install
  /// goes at the first start of this one.
  func clearLeftover(unlocked: Bool) {
    let marked = UserDefaults.standard.bool(forKey: Self.markKey)
    if EngineBuild.isLeftover(marked: marked, unlocked: unlocked) { clear() }
  }
}
