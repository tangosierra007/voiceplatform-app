import Foundation

/// Removes secrets and personal data from a log line before it is written
/// anywhere (spec 22, Diagnostics; APP4, APP9). The same rules as Kotlin's
/// LogScrubber.kt and Dart's lib/src/log_scrubber.dart, which scrubs the
/// exported text again.
///
/// Removed: SIP Authorization and Proxy-Authorization values, digest
/// parameters, password-like key/value pairs (also as JSON keys), push tokens
/// (pn-prid) and other tokens, bearer tokens, SDES-SRTP keys, any secret
/// registered, email addresses (SIP URIs are kept), and runs of 6 or more
/// digits (phone numbers), which may be broken by up to three spaces, dashes,
/// dots, slashes, brackets, commas or underscores. Dotted IPv4 addresses are
/// kept.
///
/// Stricter than the other two: APNs and PushKit tokens, which are bare hex and often logged without a key in front;
/// quotes that are escaped or never closed; "prid [token]"; separators outside
/// ASCII or percent-encoded; and a registered secret that is percent-encoded,
/// JSON-escaped or in base64.
///
/// It takes one line or message at a time. A secret cut in two by whoever logs
/// it is not seen, so liblinphone's raw reads must never be logged: its level
/// stays at warning (`LinphoneEngine.initLogging`).
public final class LogScrubber: @unchecked Sendable {
  public static let redacted = "[scrubbed]"
  public static let number = "[n]"
  public static let email = "[email]"

  private static let minSecretLength = 4

  private let lock = NSLock()
  private var secrets: [Secret] = []

  private struct Secret {
    let value: String
    let regexes: [NSRegularExpression]
  }

  public init(secrets: [String] = []) {
    for secret in secrets { addSecret(secret) }
  }

  /// Registers a value (the SIP password, the push token) to remove, as it is
  /// and in the encodings a log may show it in.
  public func addSecret(_ value: String?) {
    guard let value, value.utf16.count >= Self.minSecretLength else { return }
    // By UTF-8: String's own == takes two spellings of one letter as equal.
    let known = lock.withLock { secrets.contains { $0.value.utf8.elementsEqual(value.utf8) } }
    if known { return }
    // Regexes rather than String's own replace, which compares whole
    // Characters: a secret next to a combining mark would be missed.
    let secret = Secret(value: value, regexes: Self.patterns(for: value).map(Self.regex))
    lock.withLock {
      secrets.append(secret)
      // Longest first, so one secret inside another can't split it.
      secrets.sort { $0.value.utf16.count > $1.value.utf16.count }
    }
  }

  public func clearSecrets() {
    lock.withLock { secrets.removeAll() }
  }

  public func scrub(_ text: String) -> String {
    // Exact secrets first, before any rule can split them.
    var out = text
    for regex in lock.withLock({ secrets.flatMap(\.regexes) }) {
      out = Self.replace(regex, in: out, with: Self.redacted)
    }
    for (regex, template) in Self.headers { out = Self.replace(regex, in: out, with: template) }
    out = LogScrubberValues.scrub(out)
    for (regex, template) in Self.rules { out = Self.replace(regex, in: out, with: template) }
    return LogScrubberDigits.scrub(out)
  }

  // MARK: - Rules

  // NSRegularExpression is ICU, whose \d, \s, \w and \b take in all of Unicode.
  // Dart's don't (\s aside), so the classes are spelled out to give the same
  // results.
  private static let space =
    #"\t\n\x0B\f\r \u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF"#
  private static let start = "(?<![A-Za-z0-9_])"

  // No open-ended counts ({64,}): past about a megabyte ICU runs out of room for
  // them and finds nothing, without an error. "+" on a set is safe. For the same
  // reason what may hold escapes or thousands of parts is read by hand, in
  // LogScrubberValues and LogScrubberDigits.
  private static let headers: [(NSRegularExpression, String)] = [
    // Whole value of an Authorization or Proxy-Authorization header.
    ("\(start)(?i:((?:Proxy-)?Authorization[\(space)]*:))[^\\r\\n]*", "$1 \(redacted)"),
    // Before the keys: in "token: Bearer abc" the token isn't "Bearer".
    ("\(start)(?i:Bearer)[\(space)]+[A-Za-z0-9._~+/=-]+", "Bearer \(redacted)"),
  ].map { (regex($0.0), $0.1) }

  private static let rules: [(NSRegularExpression, String)] = [
    // SDES-SRTP master key and salt (RFC 4568 a=crypto key-params, with any
    // |lifetime|MKI): "inline:<key>" in the SDP (APP13).
    ("\(start)(?i:inline):[^\(space);\"]+", "inline:\(redacted)"),
    // Email addresses; a SIP or tel URI's user@host is left alone.
    (
      "(?<![A-Za-z0-9_.%+-])(?<!sips:)(?<!sip:)(?<!tel:)"
        + "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z][A-Za-z]+",
      email
    ),
    // An APNs or PushKit token: 64 or more hex characters, as one word or in
    // the groups of 8 that printing a Data gives. No word boundary: "0x" or
    // a stray letter in front must not save it.
    ("[0-9A-Fa-f]{64}[0-9A-Fa-f]*", redacted),
    ("[0-9A-Fa-f]{8}(?: [0-9A-Fa-f]{8}){7,63}", redacted),
  ].map { (regex($0.0), $0.1) }

  /// Only fixed patterns and escaped secrets come here, so it can't fail.
  private static func regex(_ pattern: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: pattern)
  }

  private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
    let all = NSRange(location: 0, length: text.utf16.count)
    return regex.stringByReplacingMatches(in: text, range: all, withTemplate: template)
  }

  // MARK: - Secrets

  /// The secret itself, percent-encoded or JSON-escaped, wholly or in part;
  /// then its base64, which differs by where in the encoded text it starts
  /// ("user:password" in one).
  private static func patterns(for secret: String) -> [String] {
    // Backslashes in a row are one pattern: a count of its own for each would
    // be tried in every combination.
    var plain = ""
    var backslashes = 0
    for scalar in secret.unicodeScalars {
      if scalar == "\\" {
        backslashes += 1
        continue
      }
      plain += backslashPattern(backslashes) + pattern(for: scalar)
      backslashes = 0
    }
    plain += backslashPattern(backslashes)
    return [plain] + (0..<3).compactMap { base64Pattern(secret, offset: $0) }
  }

  /// The backslashes in front of "u", "n" and the like, and in front of a quote:
  /// JSON inside a JSON string doubles them, and once more. The exact counts,
  /// as a range would make a line of backslashes slow.
  private static let escape = #"(?:\\{4}|\\{1,2})"#
  private static let quoteEscape = #"(?:\\{7}|\\{1,3})"#

  private static func backslashPattern(_ count: Int) -> String {
    if count == 0 { return "" }
    let doubled = [8, 4, 2, 1].map { #"\\{\#(count * $0)}"# }.joined(separator: "|")
    return #"(?:\#(doubled)|(?:%5[Cc]){\#(count)}|(?:\#(escape)u005[Cc]){\#(count)})"#
  }

  private static func pattern(for scalar: Unicode.Scalar) -> String {
    let literal = NSRegularExpression.escapedPattern(for: String(scalar))
    var ways = [literal, percent(scalar)]
    let units = String(scalar).utf16.map { #"\#(escape)u(?i:\#(hex($0, 4)))"# }
    ways.append(units.joined())
    switch scalar {
    case "\"", "/", "'": ways.append(quoteEscape + literal)
    case " ": ways.append(#"\+"#)
    case "\n": ways.append(escape + "n")
    case "\r": ways.append(escape + "r")
    case "\t": ways.append(escape + "t")
    default: break
    }
    return "(?:\(ways.joined(separator: "|")))"
  }

  private static func percent(_ scalar: Unicode.Scalar) -> String {
    String(scalar).utf8.map { "%(?i:\(hex(UInt16($0), 2)))" }.joined()
  }

  private static func hex(_ value: UInt16, _ width: Int) -> String {
    let digits = String(value, radix: 16)
    return String(repeating: "0", count: width - digits.count) + digits
  }

  /// The base64 of `secret` with `offset` unknown bytes before it, standard or
  /// URL-safe. The characters it shares with its neighbours are not known, so
  /// they are any.
  private static func base64Pattern(_ secret: String, offset: Int) -> String? {
    let bytes = [UInt8](repeating: 0, count: offset) + Array(secret.utf8)
    let all = Data(bytes).base64EncodedString().filter { $0 != "=" }
    // Six bits a character: the first shared one, then the whole ones.
    let whole = (offset * 8 + 5) / 6..<bytes.count * 8 / 6
    guard whole.count >= 4 else { return nil }
    let any = "[A-Za-z0-9+/_-]"
    let characters = all.unicodeScalars.dropFirst(whole.lowerBound).prefix(whole.count).map { c -> String in
      switch c {
      case "+": return #"(?:[+-]|%2[Bb])"#
      case "/": return #"(?:\\*/|_|%2[Ff])"#
      default: return String(c)
      }
    }
    return (offset == 0 ? "" : "\(any)?") + characters.joined() + "\(any)?(?:=|%3[Dd]){0,2}"
  }
}
