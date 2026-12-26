/// What the hand-written half of the scrubber reads, on UTF-8.
enum LogScrubberBytes {
  static let quote = UInt8(ascii: "\"")
  static let backslash = UInt8(ascii: "\\")

  static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

  /// Dart's \w: ASCII only.
  static func isWord(_ byte: UInt8) -> Bool {
    isDigit(byte) || (byte | 0x20 >= 0x61 && byte | 0x20 <= 0x7A) || byte == 0x5F
  }

  static func isLineEnd(_ byte: UInt8) -> Bool { byte == 0x0A || byte == 0x0D }

  /// How many bytes of white space (Dart's \s) one character at `i` takes; 0
  /// when it is none.
  static func spaceLength(_ i: Int, _ bytes: [UInt8]) -> Int {
    let first = bytes[i]
    if first < 0x80 { return first == 0x20 || (first >= 0x09 && first <= 0x0D) ? 1 : 0 }
    if first == 0xC2 { return i + 1 < bytes.count && bytes[i + 1] == 0xA0 ? 2 : 0 }
    guard i + 2 < bytes.count else { return 0 }
    switch (first, bytes[i + 1], bytes[i + 2]) {
    case (0xE1, 0x9A, 0x80), (0xE2, 0x80, 0x80...0x8A), (0xE2, 0x80, 0xA8), (0xE2, 0x80, 0xA9),
      (0xE2, 0x80, 0xAF), (0xE2, 0x81, 0x9F), (0xE3, 0x80, 0x80), (0xEF, 0xBB, 0xBF):
      return 3
    default: return 0
    }
  }

  static func skipSpace(_ start: Int, _ bytes: [UInt8]) -> Int {
    var i = start
    while i < bytes.count {
      let length = spaceLength(i, bytes)
      if length == 0 { break }
      i += length
    }
    return i
  }

  static func skipBackslashes(_ start: Int, _ bytes: [UInt8]) -> Int {
    var i = start
    while i < bytes.count, bytes[i] == backslash { i += 1 }
    return i
  }

  static func lineEnd(_ start: Int, _ bytes: [UInt8]) -> Int {
    var i = start
    while i < bytes.count, !isLineEnd(bytes[i]) { i += 1 }
    return i
  }
}
