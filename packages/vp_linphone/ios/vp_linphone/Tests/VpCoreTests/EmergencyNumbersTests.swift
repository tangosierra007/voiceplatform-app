import XCTest

@testable import VpCore

/// The same shared table as the Dart and Kotlin tests, then the Dart test's
/// forms for which of the three numbers each one dials.
final class EmergencyNumbersTests: XCTestCase {
  func testTheSharedTableEveryLine() throws {
    let text = try String(contentsOf: Repo.file("packages/vp_linphone/test/fixtures/emergency_numbers.txt"), encoding: .utf8)
    var emergency = 0
    var not = 0
    // By LF only: a next-line character is part of some rows.
    for (i, line) in text.components(separatedBy: "\n").enumerated() {
      if line.isEmpty || line.hasPrefix("#") { continue }
      let columns = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
      guard columns.count == 2, columns[0] == "E" || columns[0] == "N" else {
        XCTFail("line \(i + 1) is not a row")
        continue
      }
      let expected = columns[0] == "E"
      if expected { emergency += 1 } else { not += 1 }
      XCTAssertEqual(EmergencyNumbers.isEmergency(String(columns[1])), expected, "line \(i + 1): '\(columns[1])'")
    }
    // Every row was read: a table that didn't load must not pass.
    XCTAssertGreaterThan(emergency, 250)
    XCTAssertGreaterThan(not, 80)
  }

  private func expect(_ dialled: String, _ number: String?, line: UInt = #line) {
    let shown = dialled.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
    XCTAssertEqual(EmergencyNumbers.emergencyNumber(in: dialled), number, "'\(dialled)' (\(shown))", line: line)
    XCTAssertEqual(EmergencyNumbers.isEmergency(dialled), number != nil, "'\(dialled)'", line: line)
  }

  func testEveryWrittenFormGivesTheThreeDigits() {
    for n in ["000", "112", "106"] {
      let spaced = n.map(String.init).joined(separator: " ")
      for form in [
        n, spaced, "(\(n))", "\(n)#", "*\(n)", "+\(n)", "0\(n)", "0 \(n)", "(0) \(n)",
        "+61 \(n)", "+61\(n)", "+61 \(spaced)", "61 \(n)", "61\(n)", "+61-\(n)", "(+61) \(n)",
        "+61 0 \(n)", "+61 (0) \(n)", "+61 (0)\(n)", "+610\(n)", "610\(n)", "61 0 \(n)", "61 (0) \(n)",
        "0061 \(n)", "0061\(n)", "00 61 \(n)", "+0061 \(n)", "0061 0 \(n)", "0061 (0) \(n)",
        "0011 61 \(n)", "001161\(n)", "0011 61 0 \(n)", "0011 61 (0) \(n)", "+0011 61 \(n)",
      ] {
        expect(form, n)
      }
      for prefix in ["1831 ", "1832 ", "1831", "#31#", "*31#", "#31# "] {
        for form in [n, "0\(n)", "+61 \(n)", "61 \(n)", "0061 \(n)", "0011 61 \(n)", "+61 (0) \(n)"] {
          expect(prefix + form, n)
        }
      }
    }
  }

  func testAfterAnInternational61ALeftover00Is000() {
    for form in [
      "+61 00", "+6100", "+61 0 0", "+61 (0) 0", "(+61) 00", "0061 00", "006100", "00 61 00",
      "0011 61 00", "00116100", "+0011 61 00", "1831 +61 00", "#31# 0011 61 00",
    ] {
      expect(form, "000")
    }
    expect("61 00", nil)
    expect("1831 61 00", nil)
  }

  func testEveryLeadingCallerIdPrefixIsDroppedNotJustOne() {
    expect("1831 1831 000", "000")
    expect("#31#*31#000", "000")
    expect("1832 1831 112", "112")
    expect("*31#1831#31#1832 112", "112")
    expect("#31#*31# +61 (0) 106", "106")
    expect("1831 1833 000", nil)
    expect("#31#*31#", nil)
  }

  func testSpacesAndInvisibleCharactersNeverHideOne() {
    // BOM, next line, no-break space and zero-width space, as in the Dart
    // test. Then what Swift would join to the digit before it as one
    // Character: zero-width joiner, variation selector, combining marks.
    for s in [
      "\u{FEFF}", "\u{85}", "\u{A0}", "\u{200B}", "\u{200D}", "\u{FE0F}", "\u{301}", "\u{20E3}", "\u{202A}", "\r\n",
    ] {
      expect("\(s)000", "000")
      expect("\(s) 112", "112")
      expect("\(s)1831 000", "000")
      expect("1831\(s)000", "000")
      expect("1\(s)8\(s)3\(s)2 106", "106")
      expect("#31#\(s)106", "106")
      expect("#\(s)31#\(s)106", "106")
      expect("\(s)#31#000", "000")
      expect("\(s)+61 112", "112")
      expect("+\(s)61\(s)112\(s)", "112")
      expect("0\(s)0\(s)0\(s)", "000")
      expect("0011\(s)61\(s)00", "000")
      expect("\(s)+61 00", "000")

      expect("\(s)1833 000", nil)
      expect("61\(s)00", nil)
      expect("1831\(s)0001", nil)
      expect("0\(s)0\(s)0\(s)1", nil)
    }
    // Keycap emoji are the ASCII digit with marks after it.
    expect("0️⃣0️⃣0️⃣", "000")
  }

  func testOnlyAsciiDigitsCount() {
    // Arabic-Indic, Devanagari, full-width, mathematical bold and superscript:
    // none of them is ever dialled.
    for other in ["٠٠٠", "०००", "０００", "𝟎𝟎𝟎", "⁰⁰⁰", "１１２"] {
      XCTAssertFalse(Rules.isDialable(Rules.dialString(other)), other)
    }
    // They are dropped, not turned into digits or taken as a break.
    expect("0٠00", "000")
    expect("000１", "000")
    expect("＋61 00", nil)
  }

  func testOtherNumbersAreLeftAlone() {
    for n in [
      "", "0", "00", "0001", "1120", "1061", "00000", "00 000", "0000 0", "00112", "61", "+61", "0011 61",
      "+61 0001", "610001", "+61 0 0000", "0061 61 000", "0011 0061 000", "1831", "1831 0001", "#32#000",
      "0011 000", "000 61", "204", "*97", "sos", "0491 570 006", "+61 491 570 006", "03 5550 0001",
    ] {
      expect(n, nil)
    }
  }
}

/// Files elsewhere in the repo, found from this one: the shared test data stays
/// in one place.
enum Repo {
  static func file(_ path: String, from here: String = #filePath) throws -> URL {
    var dir = URL(fileURLWithPath: here)
    while dir.path != "/" {
      dir.deleteLastPathComponent()
      let found = dir.appendingPathComponent(path)
      if FileManager.default.fileExists(atPath: found.path) { return found }
    }
    throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: path])
  }
}
