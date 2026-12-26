import Foundation

/// The line an incoming call came in on, from the platform's X-VP-Called:
///
///     X-VP-Called: +61355501201;label="Sales group"
///
/// Dart reads the same header for our own screens and is forgiving
/// (`IncomingHeaders`). This one is for the system's call screen, on a locked
/// phone, so it takes the header whole or not at all.
public struct EngineLineCalled: Equatable, Sendable {
  public static let header = "X-VP-Called"

  /// E.164.
  public let number: String?
  /// `Sales`; without the word group, as in the app.
  public let label: String?

  /// Tells one line from another.
  var key: String { number ?? label?.lowercased() ?? "" }

  /// Nil for a header that is missing or in any way odd.
  public init?(_ header: String?) {
    // Scalars: Swift would join a quote and a combining mark into one Character.
    guard let header, header.utf8.count <= 256, let parts = Self.split(Array(header.unicodeScalars)) else { return nil }
    let first = parts[0].trimmingCharacters(in: .whitespaces)
    guard first.isEmpty || Self.isE164(first) else { return nil }
    var label: String?
    for part in parts.dropFirst() {
      guard let equals = part.firstIndex(of: "=") else { return nil }
      guard part[..<equals].trimmingCharacters(in: .whitespaces).lowercased() == "label" else { continue }
      guard label == nil, let text = Self.unquoted(part[part.index(after: equals)...]), let name = Self.name(text)
      else { return nil }
      label = name
    }
    if first.isEmpty && label == nil { return nil }
    number = first.isEmpty ? nil : first
    self.label = label
  }

  /// At each `;` outside quotes. Nil when a quote is never closed.
  private static func split(_ s: [Unicode.Scalar]) -> [String]? {
    var parts = [String.UnicodeScalarView()]
    var quoted = false
    var escaped = false
    for c in s {
      if c == ";" && !quoted {
        parts.append(String.UnicodeScalarView())
        continue
      }
      parts[parts.count - 1].append(c)
      if escaped {
        escaped = false
      } else if quoted && c == "\\" {
        escaped = true
      } else if c == "\"" {
        quoted.toggle()
      }
    }
    return quoted ? nil : parts.map(String.init)
  }

  /// A quoted string (RFC 3261), or a word without any quote.
  private static func unquoted(_ value: Substring) -> String? {
    let s = Array(value.trimmingCharacters(in: .whitespaces).unicodeScalars)
    guard s.contains("\"") else { return String(String.UnicodeScalarView(s)) }
    guard s.count >= 2, s.first == "\"", s.last == "\"" else { return nil }
    var out = String.UnicodeScalarView()
    var escaped = false
    for c in s[1..<(s.count - 1)] {
      if !escaped && c == "\"" { return nil }
      if !escaped && c == "\\" {
        escaped = true
      } else {
        out.append(c)
        escaped = false
      }
    }
    return escaped ? nil : String(out)
  }

  /// A name as somebody would type it in the portal. Not one that is only a
  /// number, and nothing that could change how the text around it reads: no
  /// control, invisible or direction characters.
  private static func name(_ raw: String) -> String? {
    var name = raw.trimmingCharacters(in: .whitespaces)
    if name.lowercased().hasSuffix(" group") {
      name = String(name.dropLast(6)).trimmingCharacters(in: .whitespaces)
    }
    let s = name.unicodeScalars
    guard (1...64).contains(s.count), s.contains(where: \.properties.isAlphabetic),
      s.allSatisfy({ c in
        if " &'’.,/+-–_#()".unicodeScalars.contains(c) { return true }
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
          .nonspacingMark, .spacingMark:
          return true
        default: return false
        }
      })
    else { return nil }
    return name
  }

  /// Dart's rule: a plus, then 2 to 15 ASCII digits, the first not 0.
  private static func isE164(_ text: String) -> Bool {
    let digits = text.utf8.dropFirst()
    return text.utf8.first == UInt8(ascii: "+") && (2...15).contains(digits.count)
      && digits.first != UInt8(ascii: "0")
      && digits.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
  }
}

/// `Jordan Price (Sales)`: CallKit's screen has a place for a name and none for
/// a line.
public enum EngineCallerLine {
  /// The end of a long text is what iOS cuts off, and that is where the line is.
  static let longestCaller = 24
  static let longestLine = 18

  /// `name` comes from the network. Without one: `contact`, then the number as
  /// people read it, then "Private".
  public static func text(name: String?, number: String, line: String, contact: (String) -> String?) -> String {
    let isNumber = !Rules.dialString(number).isEmpty
    let caller = known(name) ?? (isNumber ? known(contact(number)) : nil) ?? readable(number)
    return "\(shortened(caller, longestCaller)) (\(shortened(line, longestLine)))"
  }

  /// The app's own rule (networkName in call_widgets.dart), and without the
  /// invisible characters that could turn the text after it around.
  private static func known(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let kept = raw.unicodeScalars.filter {
      switch $0.properties.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return false
      default: return true
      }
    }
    let name = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
    return name.contains(where: \.isLetter) && !hidden.contains(name.lowercased()) ? name : nil
  }

  /// formatAuNumber in numbers.dart, for a caller.
  private static func readable(_ number: String) -> String {
    let dial = Rules.dialString(number)
    if dial.isEmpty { return "Private" }
    guard !dial.contains("*"), !dial.contains("#") else { return dial }
    var d = dial
    if d.hasPrefix("+61") { d = "0" + d.dropFirst(3) } else if d.hasPrefix("61"), d.count == 11 { d = "0" + d.dropFirst(2) }
    let sizes: [Int]
    if d.count == 10, ["04", "1300", "1800"].contains(where: d.hasPrefix) {
      sizes = [4, 3, 3]
    } else if d.count == 10, d.hasPrefix("0") {
      sizes = [2, 4, 4]
    } else if d.count == 6, d.hasPrefix("13") {
      sizes = [2, 4]
    } else {
      return d
    }
    var rest = Substring(d)
    return sizes.map { size in
      defer { rest = rest.dropFirst(size) }
      return String(rest.prefix(size))
    }.joined(separator: " ")
  }

  /// Cut between words where that loses little.
  private static func shortened(_ text: String, _ longest: Int) -> String {
    guard text.count > longest else { return text }
    var cut = text.prefix(longest - 1)
    if text.dropFirst(longest - 1).first != " ", let space = cut.lastIndex(of: " "),
      cut.distance(from: cut.startIndex, to: space) >= longest / 2
    {
      cut = cut[..<space]
    }
    return cut.trimmingCharacters(in: .whitespaces) + "…"
  }

  private static let hidden: Set<String> = [
    "anonymous", "unknown", "unavailable", "private", "withheld", "restricted",
  ]
}

/// What `EngineLines` keeps when iOS ends the app: a push starts it with no
/// Flutter to ask.
@MainActor public protocol EngineLinesMemory: AnyObject {
  /// The first line a call came in on.
  var firstLine: String? { get set }
  /// Calls have come in on two.
  var hasSeveral: Bool { get set }
  /// The app said so.
  var toldSeveral: Bool { get set }
}

/// Whether this user has more than one line. Someone with one sees only who is
/// calling. Two sources, and either is enough: the app, which can ask the
/// platform, and the calls themselves, once they have come in on two lines.
@MainActor public final class EngineLines {
  private let memory: any EngineLinesMemory
  public init(memory: any EngineLinesMemory) { self.memory = memory }

  /// The app has the user's numbers. One doesn't mean one line: a group's calls
  /// ring here too, so what the calls themselves have shown stays.
  public func told(count: Int) { memory.toldSeveral = count > 1 }

  /// A call came in on `line`. True when it is worth saying which.
  public func called(_ line: EngineLineCalled) -> Bool {
    if let first = memory.firstLine {
      if first != line.key { memory.hasSeveral = true }
    } else {
      memory.firstLine = line.key
    }
    return memory.hasSeveral || memory.toldSeveral
  }

  /// Sign-out: the next user's lines are their own.
  public func clear() {
    memory.firstLine = nil
    memory.hasSeveral = false
    memory.toldSeveral = false
  }
}
