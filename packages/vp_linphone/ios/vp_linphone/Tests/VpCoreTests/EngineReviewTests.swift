import XCTest

@testable import VpCore

/// What the engine review found and has been fixed since. The others it found
/// have their tests beside the rule: the REFER, the call nobody placed and the
/// redirect in EngineUnaskedCallTests, the second push in EngineLinkTests.
/// Source references are to Belledonne's linphone-sdk at tag 5.5.49.
@MainActor final class EngineReviewTests: XCTestCase {
  private var clock: EngineTestClock!
  private var host: EngineFakeHost!
  private var kit: EngineFakeCallKit!
  private var calls: EngineCalls!

  override func setUp() async throws {
    clock = EngineTestClock()
    host = EngineFakeHost()
    kit = EngineFakeCallKit()
    kit.host = host
    var n = 0
    calls = EngineCalls(
      host: host, scheduler: clock, clock: { [clock] in clock!.now },
      newId: {
        n += 1
        return "c\(n)"
      })
    calls.reporting = kit
    kit.calls = calls
  }

  private func go(_ leg: EngineFakeLeg, _ states: LpCallState...) {
    for s in states {
      leg.state = s
      calls.legChanged(leg, s)
    }
    clock.advance(0)
  }

  private func up() -> EngineFakeLeg {
    let leg = EngineFakeLeg(incoming: true)
    go(leg, .incomingReceived, .connected, .streamsRunning)
    leg.forget()
    return leg
  }

  private func states() -> [VpCallState?] { ["c1", "c2"].map(calls.state(of:)) }

  /// c1 and c2, live and merged.
  private func merged() throws -> (EngineFakeLeg, EngineFakeLeg) {
    let a = up()
    go(a, .paused)
    let b = up()
    try calls.merge("c1", "c2")
    go(a, .resuming, .streamsRunning)
    XCTAssertEqual(states(), [.connected, .connected])
    kit.told = []
    host.order = []
    host.events = []
    return (a, b)
  }

  // MARK: Merged calls on hold

  /// liblinphone refuses to pause a call in a conference this phone hosts
  /// (MediaSessionPrivate::pause), and the fake does too.
  func testMergedCallsAreHeldAndResumedTogether() throws {
    let (a, b) = try merged()
    try calls.setHeld("c1", true)
    XCTAssertEqual(states(), [.heldByMe, .heldByMe])
    XCTAssertEqual(kit.told, ["held c1 true", "held c2 true"])
    XCTAssertEqual(host.events.map(\.state), [.heldByMe, .heldByMe])
    // CallKit asks for each call of the group.
    XCTAssertNoThrow(try calls.setHeld("c2", true))
    XCTAssertEqual(host.order.filter { $0 == "leaveMerge" }.count, 1)
    XCTAssertEqual(a.did + b.did, [], "liblinphone never sees a pause")

    kit.told = []
    try calls.setHeld("c2", false)
    XCTAssertEqual(states(), [.connected, .connected])
    XCTAssertEqual(kit.told, ["held c1 false", "held c2 false"])
    XCTAssertNoThrow(try calls.setHeld("c1", false))
    XCTAssertEqual(host.order.filter { $0 == "rejoinMerge" }.count, 1)
    XCTAssertEqual(a.did + b.did, [])
  }

  func testAMergeThatCannotBeResumedStaysOnHold() throws {
    _ = try merged()
    try calls.hold("c1")
    host.rejoinRefused = true
    XCTAssertThrowsError(try calls.resume("c1"))
    XCTAssertEqual(states(), [.heldByMe, .heldByMe])
  }

  /// linphone_core_preempt_sound_resources leaves the conference by itself when
  /// a third call is answered, and reports nothing for the calls in it.
  func testAThirdCallPutsTheMergeOnHold() throws {
    let (a, _) = try merged()
    let third = EngineFakeLeg(incoming: true)
    go(third, .incomingReceived)
    XCTAssertEqual(states(), [.connected, .connected])
    a.conference?.isIn = false
    go(third, .connected)
    XCTAssertEqual(states(), [.heldByMe, .heldByMe])
    XCTAssertEqual(kit.told.filter { $0.hasPrefix("held") }, ["held c1 true", "held c2 true"])
  }

  /// A party that holds or resumes on its side while we are out changes nothing
  /// here, and one that leaves makes the other an ordinary call again.
  func testTheOtherEndsWhileAMergeIsOnHold() throws {
    let (a, b) = try merged()
    try calls.hold("c1")
    go(b, .pausedByRemote)
    XCTAssertEqual(calls.state(of: "c2"), .heldByMe)
    go(b, .streamsRunning)
    XCTAssertEqual(calls.state(of: "c2"), .heldByMe)
    a.conference = nil
    go(a, .end)
    b.conference = nil
    go(b, .pausing, .paused)
    XCTAssertEqual(calls.state(of: "c2"), .heldByMe)
    try calls.resume("c2")
    XCTAssertEqual(b.did, ["resume"])
  }

  func testAnOrdinaryCallIsStillPaused() throws {
    let leg = up()
    try calls.hold("c1")
    go(leg, .paused)
    try calls.resume("c1")
    XCTAssertEqual(leg.did, ["pause", "resume"])
    XCTAssertFalse(host.order.contains("leaveMerge") || host.order.contains("rejoinMerge"))
  }

  // MARK: The connection

  /// The connection closes 5 s after the app leaves the front, so each return has
  /// a moment with an account and no registration.
  func testACallTappedAsTheAppOpensIsNotRefused() throws {
    host.isRegistered = false
    host.registrationMayCome = true
    host.onInvite = { EngineFakeLeg(incoming: false) }
    let id = try calls.place(number: "0355501234", callerId: nil, waits: true)
    XCTAssertEqual(calls.state(of: id), .dialling)
    XCTAssertEqual(host.invites, [])
    host.isRegistered = true
    calls.registrationChanged(.ok, canRetry: false)
    clock.advance(0)
    XCTAssertEqual(host.invites, ["sip:0355501234@democo.sip.example.com"])
  }

  /// The same address keeps its contact: an un-REGISTER could arrive last.
  func testOnlyAnAccountAtAnotherAddressIsUnregistered() {
    let me = "sip:app-1@democo.sip.example.com"
    XCTAssertFalse(EngineRegistration.mustLeave(old: nil, new: me))
    XCTAssertFalse(EngineRegistration.mustLeave(old: me, new: me), "a new password, or the same one again")
    XCTAssertFalse(EngineRegistration.mustLeave(old: me, new: "sip:app-1@DEMOCO.sip.example.com"))
    XCTAssertTrue(EngineRegistration.mustLeave(old: me, new: "sip:app-2@democo.sip.example.com"))
    XCTAssertTrue(EngineRegistration.mustLeave(old: me, new: "sip:app-1@other.sip.example.com"))
  }

  // MARK: Audio

  private let inputs: [(port: VpAudioPort, name: String)] = [
    (.builtInMic, "iPhone Microphone"), (.bluetoothHFP, "Mia's AirPods"), (.bluetoothLE, "LE earbuds"),
    (.usbAudio, "USB desk set"), (.carAudio, "CarPlay"),
  ]
  /// As au_detect lists them (msiounit.mm).
  private let devices: [EngineAudio.Device] = [
    .init(name: "[default]", kind: .speaker, followsSystem: true),
    .init(name: "[iPhone Microphone]", kind: .microphone, followsSystem: false),
    .init(name: "[Mia's AirPods]", kind: .bluetooth, followsSystem: false),
    .init(name: "[LE earbuds]", kind: .unknown, followsSystem: false),
    .init(name: "[USB desk set]", kind: .unknown, followsSystem: false),
    .init(name: "[CarPlay]", kind: .unknown, followsSystem: false),
    .init(name: "[Speaker]", kind: .speaker, followsSystem: false),
  ]

  private func device(_ route: VpAudioRoute, only: [VpAudioPort] = VpAudioPort.allCases) -> String? {
    EngineAudio.device(for: route, inputs: inputs.filter { only.contains($0.port) }, among: devices)
      .map { devices[$0].name }
  }

  /// Left on the device before it, liblinphone moves the sound back there at the
  /// next stream start: speaker, then car, then hold and resume.
  func testEveryRouteGivesLiblinphoneItsDevice() {
    XCTAssertEqual(device(.car), "[CarPlay]")
    XCTAssertEqual(device(.speaker), "[Speaker]", "never the default one, whose kind only looks right")
    XCTAssertEqual(device(.earpiece), "[iPhone Microphone]")
    XCTAssertEqual(device(.bluetooth), "[Mia's AirPods]")
    XCTAssertEqual(device(.bluetooth, only: [.builtInMic, .bluetoothLE]), "[LE earbuds]")
    XCTAssertEqual(device(.wiredHeadset), "[USB desk set]")
    XCTAssertEqual(device(.wiredHeadset, only: [.builtInMic]), "[iPhone Microphone]", "headphones without one")
  }

  /// A car that liblinphone has not listed yet.
  func testWithNoDeviceOfItsOwnARouteIsLeftToIOS() {
    let old = Array(devices.prefix(2))
    XCTAssertEqual(EngineAudio.device(for: .car, inputs: inputs, among: old), 0)
    XCTAssertNil(EngineAudio.device(for: .car, inputs: inputs, among: []))
  }
}
