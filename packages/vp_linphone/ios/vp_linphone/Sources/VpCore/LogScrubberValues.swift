/// Removes the value after a digest parameter's name, a password-like name or a
/// token's: `nonce="..."`, `password=...`, `"token": "..."`, `prid [...]`.
///
/// Read by hand rather than by a regex: a quote may be escaped, JSON may be
/// inside JSON, and a line may be cut before the closing quote. The time grows
/// with the length of the text only, whatever is in it.
enum LogScrubberValues {
  private typealias B = LogScrubberBytes

  private struct Found {
    var range: Range<Int>
    var replacement = LogScrubber.redacted
    /// Where to go on looking for keys.
    var next: Int
  }

  static func scrub(_ text: String) -> String {
    let bytes = Array(text.utf8)
    var found: [Found] = []
    var i = 0
    while i < bytes.count {
      guard B.isWord(bytes[i]) else {
        i += 1
        continue
      }
      let start = i
      while i < bytes.count, B.isWord(bytes[i]) { i += 1 }
      guard i - start <= longestKey,
        let key = keys[String(decoding: bytes[start..<i], as: UTF8.self).lowercased()],
        let value = value(after: i, of: isPushContact(start, i, bytes) ? .pushContact : key, in: bytes)
      else { continue }
      found.append(value)
      i = value.next
    }
    if found.isEmpty { return text }

    var out: [UInt8] = []
    out.reserveCapacity(bytes.count)
    var from = 0
    for value in found {
      // A quoted value may hold more keys, whose values may go on past its end.
      if value.range.lowerBound >= from {
        out.append(contentsOf: bytes[from..<value.range.lowerBound])
        out.append(contentsOf: value.replacement.utf8)
      }
      from = max(from, value.range.upperBound)
    }
    out.append(contentsOf: bytes[from...])
    return String(decoding: out, as: UTF8.self)
  }

  private enum Key {
    case digest
    case secret
    /// "pass [3 of 5]" is a word, so no brackets after this one.
    case word
    /// RFC 8599's token. It may be two joined by "&", so that doesn't end it.
    case pushContact
  }

  /// "pn-prid", in the contact. "prid" alone is any other key.
  private static func isPushContact(_ start: Int, _ end: Int, _ bytes: [UInt8]) -> Bool {
    start >= 3 && String(decoding: bytes[(start - 3)..<end], as: UTF8.self).lowercased() == "pn-prid"
  }

  /// "pn-prid" is found as "prid".
  private static let keys: [String: Key] = {
    var keys: [String: Key] = ["pass": .word]
    for name in ["response", "rspauth", "nextnonce", "cnonce", "nonce", "opaque", "nc"] { keys[name] = .digest }
    for name in ["password", "passwd", "pwd", "ha1", "secret", "prid", "token", "access_token", "refresh_token"] {
      keys[name] = .secret
    }
    return keys
  }()
  private static let longestKey = 13

  private static func value(after keyEnd: Int, of key: Key, in bytes: [UInt8]) -> Found? {
    var i = keyEnd
    if key != .digest {
      // The key's own closing quote, escaped or not.
      let quote = B.skipBackslashes(i, bytes)
      if quote < bytes.count, bytes[quote] == B.quote { i = quote + 1 }
    }
    i = B.skipSpace(i, bytes)
    guard i < bytes.count else { return nil }
    if bytes[i] == UInt8(ascii: "["), key == .secret || key == .pushContact {
      // liblinphone's "prid [...]".
      let end = bytes[i...].firstIndex { $0 == UInt8(ascii: "]") || B.isLineEnd($0) } ?? bytes.count
      let next = end < bytes.count && !B.isLineEnd(bytes[end]) ? end + 1 : end
      return Found(range: i..<next, next: next)
    }
    guard bytes[i] == UInt8(ascii: "=") || (bytes[i] == UInt8(ascii: ":") && key != .digest) else { return nil }
    let start = B.skipSpace(i + 1, bytes)

    var found: Found
    let quote = B.skipBackslashes(start, bytes)
    if quote < bytes.count, bytes[quote] == B.quote {
      found = quoted(from: start, quote: quote, bytes)
    } else {
      var end = start
      while end < bytes.count, !stops(bytes[end], key), B.spaceLength(end, bytes) == 0 { end += 1 }
      if end == start { return nil }
      found = Found(range: start..<end, next: end)
    }
    if key == .digest {
      // As Dart and Kotlin write it: no spaces around the "=".
      found.range = keyEnd..<found.range.upperBound
      found.replacement = "=" + found.replacement
    }
    return found
  }

  private static func stops(_ byte: UInt8, _ key: Key) -> Bool {
    switch byte {
    case UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: ">"): return true
    case UInt8(ascii: "&"): return key != .digest && key != .pushContact
    case UInt8(ascii: "\""), UInt8(ascii: "}"): return key != .digest
    default: return false
    }
  }

  /// A value whose opening quote has `quote - start` backslashes in front: none,
  /// or 1, 3, 7 in JSON that is a string in other JSON, once or more. A quote
  /// with fewer closes the string around it. Without a closing quote the value
  /// goes to the end of the line.
  private static func quoted(from start: Int, quote: Int, _ bytes: [UInt8]) -> Found {
    let depth = quote - start
    // Every other count would need a look at the rest of the text of its own.
    guard [0, 1, 3, 7].contains(depth) else {
      let end = B.lineEnd(quote, bytes)
      return Found(range: start..<end, next: end)
    }
    var backslashes = 0
    var i = quote + 1
    while i < bytes.count {
      if bytes[i] == B.backslash {
        backslashes += 1
      } else {
        if bytes[i] == B.quote {
          if backslashes < depth { return Found(range: start..<i - backslashes, next: quote + 1) }
          // In the string's own terms: an even number leaves the quote bare.
          if (backslashes - depth) / (depth + 1) % 2 == 0 { return Found(range: start..<i + 1, next: quote + 1) }
        }
        backslashes = 0
      }
      i += 1
    }
    return Found(range: start..<B.lineEnd(quote, bytes), next: quote + 1)
  }
}
