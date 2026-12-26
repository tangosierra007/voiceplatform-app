import Foundation

/// The test app's line about itself (`_facts` in lib/phone_call.dart):
///
///     facts ready=yes route=earpiece calls=2 1:incoming:heldByMe:open:ios-held 2:outgoing:connected:muted:ios-live
struct Facts: Equatable {
  struct Call: Equatable {
    /// 1 for the first call since the app was opened.
    let number: Int
    let incoming: Bool
    /// `CallState` in call_engine.dart.
    let state: String
    let muted: Bool
    /// iOS's own view: ios-held, ios-live, or ios-none when it hasn't the call.
    let system: String

    /// Both ways, and not on hold.
    var talking: Bool { state == "connected" }
    var held: Bool { state == "heldByMe" }
    var ringing: Bool { state == "incoming" }
    /// iOS doesn't say whether it shows a call as muted, only whether it is held.
    var iOSAgrees: Bool { system == (held ? "ios-held" : "ios-live") }
  }

  let ready: Bool
  let route: String
  let calls: [Call]

  /// Nil for anything that isn't the whole line.
  init?(_ line: String) {
    let words = line.split(separator: " ").map(String.init)
    guard words.count >= 4, words[0] == "facts", words[1].hasPrefix("ready="), words[2].hasPrefix("route="),
      words[3].hasPrefix("calls="), let count = Int(words[3].dropFirst(6)), words.count == 4 + count
    else { return nil }
    var calls: [Call] = []
    for word in words[4...] {
      let parts = word.split(separator: ":").map(String.init)
      guard parts.count == 5, let number = Int(parts[0]) else { return nil }
      calls.append(
        Call(
          number: number, incoming: parts[1] == "incoming", state: parts[2], muted: parts[3] == "muted",
          system: parts[4]))
    }
    ready = words[1] == "ready=yes"
    route = String(words[2].dropFirst(6))
    self.calls = calls
  }

  func call(_ number: Int) -> Call? { calls.first { $0.number == number } }
}
