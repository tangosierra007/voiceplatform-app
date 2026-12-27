import Foundation

/// The caller ID a call asks for, as `X-VP-Caller-Id` carries it: `withheld` or
/// an E.164 number, and nothing else. The host's `invite` takes this type and no
/// plain text, so no other value can reach a SIP header.
public struct EngineCallerId: Equatable, Sendable {
  public static let header = "X-VP-Caller-Id"

  public let value: String

  /// Nil for anything else, a value with a space or a line break around it
  /// included: it is refused, never tidied up.
  ///
  /// The rule is Dart's for the answer (`parseCallerApplied`): a plus, then 6 to
  /// 15 ASCII digits, the first not 0. It looks at bytes: Swift takes CR LF, or
  /// a digit and a combining mark, for one Character.
  public init?(_ text: String) {
    let bytes = Array(text.utf8)
    guard bytes == Array("withheld".utf8) || Self.isE164(bytes) else { return nil }
    value = text
  }

  /// Nil stays nil: the extension's own caller ID. The error doesn't quote the
  /// value.
  public static func checked(_ text: String?) throws -> EngineCallerId? {
    guard let text else { return nil }
    guard let id = EngineCallerId(text) else { throw VpEngineError.invalidState("Not a caller ID") }
    return id
  }

  private static func isE164(_ bytes: [UInt8]) -> Bool {
    let digits = bytes.dropFirst()
    return bytes.first == UInt8(ascii: "+") && (6...15).contains(digits.count)
      && digits.first != UInt8(ascii: "0")
      && digits.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
  }
}
