import Foundation

/// The account register() was given, as needed to register again after a push
/// wake. Kept in the keychain only (`CredentialStore`), never logged: printing
/// one shows who it is for and nothing else.
public struct EngineAccountRecord: Equatable, Sendable, Codable {
  public var authUsername: String
  public var password: String
  public var domain: String
  public var outboundProxy: String
  public var displayName: String
  public var expiresSeconds: Int
  public var instanceId: String
  public var pushProvider: String?
  public var pushPrid: String?
  public var pushParam: String?
  /// The platform refused this account then (`EngineLink`). New credentials come
  /// as a new record, with none.
  public var refusedAt: Date?

  public init(
    authUsername: String, password: String, domain: String, outboundProxy: String, displayName: String,
    expiresSeconds: Int, instanceId: String, pushProvider: String?, pushPrid: String?, pushParam: String?
  ) {
    self.authUsername = authUsername
    self.password = password
    self.domain = domain
    self.outboundProxy = outboundProxy
    self.displayName = displayName
    self.expiresSeconds = expiresSeconds
    self.instanceId = instanceId
    self.pushProvider = pushProvider
    self.pushPrid = pushPrid
    self.pushParam = pushParam
  }

  public func encoded() throws -> Data { try JSONEncoder().encode(self) }

  /// Nil for anything that isn't a whole record. The decoding error is dropped:
  /// it can quote the data.
  public static func decode(_ data: Data) -> EngineAccountRecord? {
    try? JSONDecoder().decode(EngineAccountRecord.self, from: data)
  }

  /// The record with PushKit's new token, or nil when it changes nothing: the
  /// same token, or an account registered without push.
  public func withPushToken(_ token: String) -> EngineAccountRecord? {
    guard pushProvider != nil, pushParam != nil, let old = pushPrid, old != token else { return nil }
    var new = self
    new.pushPrid = token
    return new
  }

  /// For a lab session (`EngineDialOnly`), which never uses push.
  public func withoutPush() -> EngineAccountRecord {
    var new = self
    (new.pushProvider, new.pushPrid, new.pushParam) = (nil, nil, nil)
    return new
  }
}

extension EngineAccountRecord {
  /// A time that can't be read counts as none: it must not cost the account.
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      authUsername: try c.decode(String.self, forKey: .authUsername),
      password: try c.decode(String.self, forKey: .password),
      domain: try c.decode(String.self, forKey: .domain),
      outboundProxy: try c.decode(String.self, forKey: .outboundProxy),
      displayName: try c.decode(String.self, forKey: .displayName),
      expiresSeconds: try c.decode(Int.self, forKey: .expiresSeconds),
      instanceId: try c.decode(String.self, forKey: .instanceId),
      pushProvider: try c.decodeIfPresent(String.self, forKey: .pushProvider),
      pushPrid: try c.decodeIfPresent(String.self, forKey: .pushPrid),
      pushParam: try c.decodeIfPresent(String.self, forKey: .pushParam))
    refusedAt = try? c.decodeIfPresent(Date.self, forKey: .refusedAt)
  }
}

extension EngineAccountRecord: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "EngineAccountRecord(\(authUsername)@\(domain))" }
  public var debugDescription: String { description }
  /// Otherwise anything that prints by reflection would list the fields.
  public var customMirror: Mirror { Mirror(self, children: [:]) }
}
