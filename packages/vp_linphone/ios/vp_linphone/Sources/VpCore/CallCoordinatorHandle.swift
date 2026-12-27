import Foundation

/// The text of a number as Siri, a car or the phone's Recents hands it over:
/// perhaps a `tel:` or `sip:` address, percent-encoded, with spaces, invisible
/// direction marks or another script's digits.
struct CallCoordinatorHandle {
  /// Every reading of it, for the emergency rule: if any is an emergency
  /// number, the call goes to the phone's dialler.
  let forms: [String]
  /// What to dial: digits, "+", "*" and "#". Nil when it isn't a number.
  let number: String?

  init(_ raw: String) {
    let decoded = Self.asciiDigits(raw.removingPercentEncoding ?? raw)
    let address = Self.address(decoded)
    forms = [Self.asciiDigits(raw), decoded, address]
    let isWords = address.unicodeScalars.contains { $0.properties.isAlphabetic || $0 == "@" }
    let kept = String(String.UnicodeScalarView(address.unicodeScalars.filter { "0123456789+*#".unicodeScalars.contains($0) }))
    number = !isWords && kept.contains(where: \.isNumber) ? kept : nil
  }

  /// Without the scheme, a SIP domain, parameters or dial pauses.
  private static func address(_ text: String) -> String {
    var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
    let lower = rest.lowercased()
    if let scheme = ["tel:", "sips:", "sip:"].first(where: lower.hasPrefix) {
      rest = rest.dropFirst(scheme.count)
      if scheme != "tel:" { rest = rest.prefix { $0 != "@" } }
    }
    return String(rest.prefix { $0 != ";" && $0 != "," })
  }

  private static func asciiDigits(_ text: String) -> String {
    var out = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      if scalar.properties.generalCategory == .decimalNumber, let value = scalar.properties.numericValue,
        let digit = Unicode.Scalar(48 + Int(value))
      {
        out.append(digit)
      } else {
        out.append(scalar)
      }
    }
    return String(out)
  }
}
