import Foundation

/// A number a lab UI test may call or transfer to. This is the only way to have
/// one: the tests' dialling takes a `LabNumber` and never a text.
///
/// The number comes from an environment variable, and the app's own guard decides
/// (EngineDialOnly.swift and what it needs are compiled into these tests too), with
/// the build's list in LAB_DIAL_ONLY. So a test can't type what the app refuses,
/// and an emergency number isn't even typed.
struct LabNumber {
  let digits: String

  /// `name` is the variable's: LAB_ANSWERS, for example.
  init(_ name: String, in env: [String: String]) throws {
    guard let list = env["LAB_DIAL_ONLY"], !list.isEmpty else { throw LabRefusal("no LAB_DIAL_ONLY: the build's own list") }
    guard let number = env[name], !number.isEmpty else { throw LabRefusal("no \(name)") }
    // As it stands, so what is typed is what was checked.
    guard number == Rules.dialString(number), !EmergencyNumbers.isEmergency(number), !EngineDialOnly.isNever(number),
      EngineDialOnly(list).allows(number)
    else { throw LabRefusal("\(name) isn't a number this session may call") }
    digits = number
  }
}

/// Never quotes the number.
struct LabRefusal: Error, CustomStringConvertible {
  let description: String
  init(_ why: String) { description = why }
}
