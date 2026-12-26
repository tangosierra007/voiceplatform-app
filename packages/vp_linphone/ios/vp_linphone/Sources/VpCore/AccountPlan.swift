import Foundation

/// The SIP account's addresses (decision 70), the same as Kotlin's AccountSetup:
/// the identity is the tenant's domain, and every request, REGISTER included,
/// goes to the edge's outbound proxy over TLS.
///
/// liblinphone sends REGISTER to the account's server address, and its routes
/// apply only to other requests. So the server address is the outbound proxy,
/// and "outbound proxy enabled" makes it the single route for the rest. The
/// RFC 8599 push parameters ride on the REGISTER's Contact.
public struct AccountPlan: Equatable, Sendable {
  /// `sip:<authUsername>@<domain>`: From, To and the Request-URI's domain.
  public let identity: String
  /// Control characters are replaced by spaces; liblinphone does the quoting.
  public let displayName: String
  /// `sip:<host>[:<port>];transport=tls`: where REGISTER and every request go.
  public let server: String
  /// The host the TLS certificate is checked against.
  public let tlsHost: String
  /// `pn-provider`, `pn-prid` and `pn-param`, in that order; empty without push.
  public let contactUriParameters: [ContactUriParameter]

  /// The server address is also the route of every other request.
  public var route: String { server }

  public struct ContactUriParameter: Equatable, Sendable {
    public let key: String
    public let value: String
    public init(key: String, value: String) {
      self.key = key
      self.value = value
    }
  }

  /// Throws `invalidState` for a value that is unusable or could add SIP syntax
  /// of its own: the engine refuses rather than send REGISTER anywhere else.
  /// The message names the field, never its value.
  ///
  /// `sips:` and any other transport become `sip:` with `transport=tls`, as
  /// decision 70 says; the port is kept.
  public init(
    authUsername: String,
    sipDomain: String,
    outboundProxy: String,
    displayName: String,
    pushProvider: String?,
    pushPrid: String?,
    pushParam: String?
  ) throws {
    guard Self.isMade(of: Self.userScalars, authUsername) else {
      throw VpEngineError.invalidState("Bad SIP account: username")
    }
    guard Self.isMade(of: Self.hostScalars, sipDomain) else {
      throw VpEngineError.invalidState("Bad SIP account: domain")
    }
    guard let proxy = Self.parseProxy(outboundProxy) else {
      throw VpEngineError.invalidState("Bad SIP account: outbound proxy")
    }
    identity = "sip:\(authUsername)@\(sipDomain)"
    self.displayName = Self.cleanDisplayName(displayName)
    server = "sip:\(proxy.host)\(proxy.port.map { ":\($0)" } ?? "");transport=tls"
    tlsHost = proxy.host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    contactUriParameters = try Self.pushParameters(provider: pushProvider, prid: pushPrid, param: pushParam)
  }

  /// The RFC 8599 contact URI parameters; none unless all three values are
  /// there and an APNs token has the contract's shape. Also for a new push token on the live account.
  public static func pushParameters(
    provider: String?, prid: String?, param: String?
  ) throws -> [ContactUriParameter] {
    guard let provider, let prid, let param, !provider.isEmpty, !prid.isEmpty, !param.isEmpty else { return [] }
    let all = [("pn-provider", provider), ("pn-prid", prid), ("pn-param", param)]
    let parameters = try all.map { key, value in
      guard isMade(of: pushScalars, value) else {
        throw VpEngineError.invalidState("Bad push parameter: \(key)")
      }
      return ContactUriParameter(key: key, value: value)
    }
    // Without push the user can still make calls. A REGISTER that is refused for
    // its token would leave none.
    return provider == "apns" && !isApnsToken(prid) ? [] : parameters
  }

  /// The contract's shape for either of an iPhone's two tokens. The platform
  /// refuses any other.
  public static func isApnsToken(_ token: String) -> Bool {
    (64...200).contains(token.utf8.count) && token.utf8.allSatisfy { isHex($0) }
  }

  private static func isHex(_ c: UInt8) -> Bool {
    (0x30...0x39).contains(c) || (0x41...0x46).contains(c) || (0x61...0x66).contains(c)
  }

  // MARK: Applying

  /// Server address before outbound proxy: liblinphone makes the server address the route.
  public func apply(to params: AccountPlanParams) throws {
    try params.setIdentity(uri: identity, displayName: displayName)
    try params.setServer(uri: server)
    params.setOutboundProxyEnabled(true)
    params.setContactUriParameters(contactUriParameters)
  }

  public static let minExpires = 60
  /// 30 days: what the platform serves an iPhone with a `pushParam`.
  public static let maxExpires = 2_592_000
  /// Without push the contact is worth nothing once the app is closed, so the
  /// edge shouldn't keep it for days. An open app renews it in time.
  public static let maxExpiresWithoutPush = 600

  /// The REGISTER expiry from the API's `expiresSeconds` (the only source,
  /// decision 170), which is meant for a contact with push parameters.
  public static func expires(_ expiresSeconds: Int64, withPush: Bool) -> Int {
    let most = withPush ? maxExpires : maxExpiresWithoutPush
    return Int(min(max(expiresSeconds, Int64(minExpires)), Int64(most)))
  }

  /// When liblinphone refreshes, in per cent of the expiry. Its own 90 is too
  /// much for 30 days: belle-sip counts the wait in milliseconds in a C int
  /// (`schedule_timer` in refresher.c), which overflows after 24.8 days, and
  /// then it never refreshes at all.
  public static let refreshPercent = 80

  /// Keep the account (for push wakes), then register. A keep that fails is
  /// reported and the register still runs; a register that fails leaves the
  /// account kept, so the rotated password from the API is never lost to a
  /// failed register.
  public static func keepThenRegister<T>(
    keep: () throws -> Void, onKeepFailed: (Error) -> Void, register: () throws -> T
  ) rethrows -> T {
    do {
      try keep()
    } catch {
      onKeepFailed(error)
    }
    return try register()
  }

  // MARK: Checks

  private static let alphanumerics = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
  private static let hostScalars = Set((alphanumerics + ".-").unicodeScalars)
  private static let userScalars = Set((alphanumerics + "._~!$&'()*+,=-").unicodeScalars)
  /// What tokens, team ids and bundle ids use, inside RFC 3261's `paramchar`.
  /// No `;`, `>`, `=`, `%`, quote, space or line break.
  private static let pushScalars = Set((alphanumerics + "-_.~:+/&").unicodeScalars)

  private static func isMade(of allowed: Set<Unicode.Scalar>, _ s: String) -> Bool {
    !s.isEmpty && s.unicodeScalars.allSatisfy(allowed.contains)
  }

  private static func parseProxy(_ uri: String) -> (host: String, port: Int?)? {
    let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
    // Printable ASCII only, so the pattern below can't meet a line break or a
    // character that merely looks equal to an ASCII one.
    guard trimmed.unicodeScalars.allSatisfy({ (" "..."~") ~= $0 }) else { return nil }
    let pattern =
      #/<?sips?:(?:[^@;>]*@)?(?<host>\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.\-]+)(?::(?<port>[0-9]{1,5}))?(?:;[^>]*)?>?/#
    guard let m = trimmed.wholeMatch(of: pattern) else { return nil }
    guard let digits = m.port else { return (String(m.host), nil) }
    guard let port = Int(digits), (1...65535).contains(port) else { return nil }
    return (String(m.host), port)
  }

  /// A stray line break in a name must not lock someone out of their phone, so
  /// it is replaced rather than refused.
  private static func cleanDisplayName(_ name: String) -> String {
    var out = String.UnicodeScalarView()
    for c in name.unicodeScalars {
      // Not the format characters: joiners are part of names in some scripts.
      switch c.properties.generalCategory {
      case .control, .lineSeparator, .paragraphSeparator: out.append(" ")
      default: out.append(c)
      }
    }
    return String(out).trimmingCharacters(in: .whitespaces)
  }
}

/// The account params liblinphone needs from an AccountPlan.
public protocol AccountPlanParams: AnyObject {
  func setIdentity(uri: String, displayName: String) throws
  func setServer(uri: String) throws
  func setOutboundProxyEnabled(_ enabled: Bool)
  /// Replaces every contact URI parameter; an empty list clears them.
  func setContactUriParameters(_ parameters: [AccountPlan.ContactUriParameter])
}
