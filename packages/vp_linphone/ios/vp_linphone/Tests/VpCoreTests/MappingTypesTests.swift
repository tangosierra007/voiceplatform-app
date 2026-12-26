import XCTest

@testable import VpCore

/// The mirrors against the wrapper's own source: names and raw values.
final class MappingTypesTests: XCTestCase {

  private static let wrapper: [Substring] = {
    let file = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/linphonesw/LinphoneWrapper.swift")
    return ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n")
  }()

  /// The cases of an enum in LinphoneWrapper.swift, inside a class if given.
  private func cases(of name: String, in owner: String? = nil) throws -> [Int: String] {
    var lines = Self.wrapper[...]
    func skip(to declaration: String) throws {
      let i = try XCTUnwrap(
        lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == declaration }, "\(declaration) not found")
      lines = lines[(i + 1)...]
    }
    if let owner { try skip(to: "public class \(owner) : LinphoneObject") }
    try skip(to: "public enum \(name):Int")
    var found: [Int: String] = [:]
    for line in lines {
      let words = line.split(whereSeparator: \.isWhitespace)
      if words.first == "}" { break }
      if words.count == 4, words[0] == "case", let raw = Int(words[3]) { found[raw] = String(words[1]) }
    }
    return found
  }

  private func check<T: LpMirror>(_ type: T.Type, _ theirs: [Int: String], line: UInt = #line) {
    XCTAssertFalse(theirs.isEmpty, line: line)
    // -1 is ours, for enums where liblinphone has no Unknown.
    let ours = Dictionary(
      uniqueKeysWithValues: T.allCases.filter { $0.rawValue >= 0 }.map { ($0.rawValue, "\($0)".lowercased()) })
    XCTAssertEqual(ours, theirs.mapValues { $0.lowercased() }, line: line)
    XCTAssertEqual(T(linphone: 9999), .unknown, line: line)
    XCTAssertEqual(T(linphone: nil), .unknown, line: line)
    for c in T.allCases { XCTAssertEqual(T(linphone: c.rawValue), c, line: line) }
  }

  func testMirrorsMatchTheWrapper() throws {
    check(LpCallState.self, try cases(of: "State", in: "Call"))
    check(LpCallDirection.self, try cases(of: "Dir", in: "Call"))
    check(LpCallStatus.self, try cases(of: "Status", in: "Call"))
    check(LpReason.self, try cases(of: "Reason"))
    check(LpRegistrationState.self, try cases(of: "RegistrationState"))
    check(LpAudioDeviceKind.self, try cases(of: "Kind", in: "AudioDevice"))
    check(LpMediaEncryption.self, try cases(of: "MediaEncryption"))
  }
}
