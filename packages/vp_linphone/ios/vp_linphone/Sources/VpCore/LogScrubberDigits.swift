/// Removes phone numbers: runs of 6 or more digits, with a "+" in front, that
/// may be broken by up to three separators between two digits (0491 570 737,
/// 0491.570.737, (03) 5550 1201, 0491%20570%20737).
enum LogScrubberDigits {
  private typealias B = LogScrubberBytes

  static func scrub(_ text: String) -> String {
    let bytes = Array(text.utf8)
    var out: [UInt8] = []
    out.reserveCapacity(bytes.count)
    var i = 0
    while i < bytes.count {
      let plus = bytes[i] == UInt8(ascii: "+")
      let first = plus ? i + 1 : i
      guard first < bytes.count, B.isDigit(bytes[first]) else {
        out.append(bytes[i])
        i += 1
        continue
      }
      // A dotted IPv4 address is not a phone number, and it helps support.
      if !plus, let end = address(first, bytes) {
        out.append(contentsOf: bytes[i..<end])
        i = end
        continue
      }
      var end = first + 1
      var digits = 1
      while let next = nextDigit(end, bytes) {
        end = next + 1
        digits += 1
      }
      if digits >= 6 {
        out.append(contentsOf: LogScrubber.number.utf8)
      } else {
        out.append(contentsOf: bytes[i..<end])
      }
      i = end
    }
    return String(decoding: out, as: UTF8.self)
  }

  /// The next digit of the same number, or nil when it ends here.
  private static func nextDigit(_ start: Int, _ bytes: [UInt8]) -> Int? {
    if let near = nearDigit(start, bytes) { return near }
    var i = start
    for _ in 0..<3 {
      guard let after = separatorEnd(i, bytes) else { return nil }
      i = after
      // In "5061, 192.0.2.1" the address is on its own.
      if i < bytes.count, B.isDigit(bytes[i]) { return address(i, bytes) == nil ? i : nil }
    }
    return nil
  }

  /// Kotlin's and Dart's rule: up to two of " -()./".
  private static func nearDigit(_ start: Int, _ bytes: [UInt8]) -> Int? {
    for i in start...start + 2 {
      guard i < bytes.count else { return nil }
      if B.isDigit(bytes[i]) { return i }
      switch bytes[i] {
      case UInt8(ascii: " "), UInt8(ascii: "-"), UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "."),
        UInt8(ascii: "/"):
        continue
      default: return nil
      }
    }
    return nil
  }

  /// The end of the dotted IPv4 address at `start`: four parts of 0 to 255, no
  /// leading zero on three digits (as in Kotlin), and no more digits near it.
  private static func address(_ start: Int, _ bytes: [UInt8]) -> Int? {
    var i = start
    for part in 0..<4 {
      if part > 0 {
        guard i < bytes.count, bytes[i] == UInt8(ascii: ".") else { return nil }
        i += 1
      }
      let from = i
      var value = 0
      while i < bytes.count, i - from < 4, B.isDigit(bytes[i]) {
        value = value * 10 + Int(bytes[i] - 0x30)
        i += 1
      }
      let digits = i - from
      guard (1...3).contains(digits), value <= 255, digits < 3 || value >= 100 else { return nil }
    }
    return nearDigit(i, bytes) == nil ? i : nil
  }

  /// The end of the one separator at `start`, or nil: a space or a dash of any
  /// kind, a bracket, a dot, a slash, a comma, an underscore, or an invisible
  /// mark. Percent-encoded too, as in a URL.
  private static func separatorEnd(_ start: Int, _ bytes: [UInt8]) -> Int? {
    guard let (first, a) = byte(start, bytes) else { return nil }
    switch first {
    case 0x09, 0x20, 0x28, 0x29, 0x2C, 0x2D, 0x2E, 0x2F, 0x5F: return a
    case 0xC2, 0xE1, 0xE2, 0xE3, 0xEF: break
    default: return nil
    }
    guard let (second, b) = byte(a, bytes) else { return nil }
    // No-break space and soft hyphen.
    if first == 0xC2 { return second == 0xA0 || second == 0xAD ? b : nil }
    guard let (third, c) = byte(b, bytes) else { return nil }
    switch (first, second, third) {
    case (0xE1, 0x9A, 0x80),
      // Spaces, zero-width and direction marks, dashes.
      (0xE2, 0x80, 0x80...0x95), (0xE2, 0x80, 0xAA...0xAF), (0xE2, 0x81, 0x9F...0xA9),
      // The minus sign, and the wide and small forms.
      (0xE2, 0x88, 0x92), (0xE3, 0x80, 0x80), (0xEF, 0xB9, 0x98), (0xEF, 0xB9, 0xA3), (0xEF, 0xBC, 0x8D),
      (0xEF, 0xBB, 0xBF):
      return c
    default: return nil
    }
  }

  /// The byte at `i`, read through "%20", and where the next one is.
  private static func byte(_ i: Int, _ bytes: [UInt8]) -> (UInt8, Int)? {
    guard i < bytes.count else { return nil }
    guard bytes[i] == UInt8(ascii: "%") else { return (bytes[i], i + 1) }
    guard i + 2 < bytes.count, let high = hex(bytes[i + 1]), let low = hex(bytes[i + 2]) else { return nil }
    return (high << 4 | low, i + 3)
  }

  private static func hex(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 0x30...0x39: return byte - 0x30
    case 0x41...0x46: return byte - 0x37
    case 0x61...0x66: return byte - 0x57
    default: return nil
    }
  }
}
