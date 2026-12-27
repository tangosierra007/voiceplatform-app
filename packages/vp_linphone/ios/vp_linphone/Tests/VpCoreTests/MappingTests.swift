import XCTest

@testable import VpCore

/// MappingTest.kt, with every value of each enum spelt out.
final class MappingTests: XCTestCase {

  func testEveryLinphoneCallStateIsMapped() {
    let expected: [LpCallState: VpCallState?] = [
      .idle: nil,
      .incomingReceived: .incoming,
      .pushIncomingReceived: .incoming,
      .outgoingInit: .dialling,
      .outgoingProgress: .dialling,
      .outgoingRinging: .ringing,
      .outgoingEarlyMedia: .ringing,
      .connected: .connected,
      .streamsRunning: .connected,
      .pausing: .heldByMe,
      .paused: .heldByMe,
      .resuming: .connected,
      .referred: nil,
      .error: .ended,
      .end: .ended,
      .pausedByRemote: .heldByRemote,
      .updatedByRemote: .connected,
      .incomingEarlyMedia: .incoming,
      .updating: .connected,
      .released: .ended,
      .earlyUpdatedByRemote: nil,
      .earlyUpdating: nil,
      .unknown: nil,
    ]
    XCTAssertEqual(expected.count, LpCallState.allCases.count)
    for (state, want) in expected { XCTAssertEqual(Mapping.callState(state), want, "\(state)") }
  }

  private func reason(
    incoming: Bool = true,
    connected: Bool = false,
    intent: Mapping.LocalIntent? = nil,
    state: LpCallState = .end,
    status: LpCallStatus = .unknown,
    reason: LpReason = .none,
    proto: String? = nil,
    code: Int = 0
  ) -> VpEndReason {
    Mapping.endReason(
      .init(
        incoming: incoming, wasConnected: connected, localIntent: intent, finalState: state,
        logStatus: status, reason: reason, proto: proto, protocolCode: code))
  }

  func testCancelWithCause200IsAnsweredElsewhere() {
    XCTAssertEqual(reason(proto: "SIP", code: 200), .answeredElsewhere)
    XCTAssertEqual(reason(proto: "sip", code: 200), .answeredElsewhere)
    XCTAssertEqual(reason(status: .acceptedElsewhere), .answeredElsewhere)
    // A plain CANCEL from the caller is the remote ending it.
    XCTAssertEqual(reason(status: .missed), .remote)
    // Not for another protocol, a call that was up, or one we placed.
    XCTAssertEqual(reason(proto: "Q.850", code: 200), .remote)
    XCTAssertEqual(reason(connected: true, proto: "SIP", code: 200), .remote)
    XCTAssertEqual(reason(incoming: false, proto: "SIP", code: 200), .remote)
    XCTAssertEqual(reason(status: .declinedElsewhere), .declined)
  }

  func testLocalIntentWins() {
    XCTAssertEqual(reason(intent: .decline), .declined)
    XCTAssertEqual(reason(intent: .toVoicemail), .toVoicemail)
    XCTAssertEqual(reason(connected: true, intent: .hangUp), .local)
    XCTAssertEqual(reason(connected: true, intent: .insecureMedia), .failed)
    XCTAssertEqual(reason(incoming: false, intent: .redirected), .failed)
    // Whatever the far end says.
    XCTAssertEqual(reason(intent: .hangUp, state: .error, reason: .busy, code: 488), .local)
  }

  func testMediaRefusedForWantOfSrtpIsFailedNeverRemote() {
    for incoming in [true, false] {
      XCTAssertEqual(reason(incoming: incoming, code: 488), .failed)
      XCTAssertEqual(reason(incoming: incoming, reason: .notAcceptable), .failed)
    }
  }

  func testOutgoingFailures() {
    XCTAssertEqual(reason(incoming: false, state: .error, code: 486), .busy)
    XCTAssertEqual(reason(incoming: false, state: .error, code: 600), .busy)
    XCTAssertEqual(reason(incoming: false, state: .error, reason: .busy), .busy)
    XCTAssertEqual(reason(incoming: false, state: .error, code: 603), .declined)
    XCTAssertEqual(reason(incoming: false, state: .error, reason: .declined), .declined)
    XCTAssertEqual(reason(incoming: false, state: .error, code: 480), .noAnswer)
    XCTAssertEqual(reason(incoming: false, state: .error, code: 408), .noAnswer)
    XCTAssertEqual(reason(incoming: false, state: .error, reason: .notAnswered), .noAnswer)
    XCTAssertEqual(reason(incoming: false, state: .error, code: 404), .failed)
    XCTAssertEqual(reason(incoming: false, state: .error, reason: .ioError), .failed)
    XCTAssertEqual(reason(incoming: false, state: .error, code: 503), .failed)
  }

  func testDroppedConnectedCallIsNetworkLost() {
    XCTAssertEqual(reason(connected: true, state: .error, reason: .ioError), .networkLost)
    XCTAssertEqual(reason(connected: true, state: .error, reason: .noResponse), .networkLost)
    XCTAssertEqual(reason(connected: true), .remote)
  }

  func testRegistrationStates() {
    let expected: [LpRegistrationState: VpRegistrationState?] = [
      .none: VpRegistrationState.none, .progress: .progress, .ok: .ok, .cleared: .cleared, .failed: .failed,
      // Still registered: nothing to report.
      .refreshing: nil, .unknown: nil,
    ]
    XCTAssertEqual(expected.count, LpRegistrationState.allCases.count)
    for (state, want) in expected { XCTAssertEqual(Mapping.registrationState(state), want, "\(state)") }
  }

  func testRegistrationFailures() {
    func failure(_ code: Int, _ reason: LpReason = .none, _ phrase: String? = nil) -> VpRegistrationFailure {
      Mapping.registrationFailure(code: code, reason: reason, phrase: phrase)
    }
    XCTAssertEqual(failure(401, .none, "Unauthorized"), .badCredentials)
    XCTAssertEqual(failure(407), .badCredentials)
    XCTAssertEqual(failure(0, .unauthorized), .badCredentials)
    XCTAssertEqual(failure(403, .forbidden, "Forbidden"), .forbidden)
    XCTAssertEqual(failure(0, .ioError, "TLS handshake failed"), .tls)
    XCTAssertEqual(failure(503, .none, "Bad Certificate"), .tls)
    XCTAssertEqual(failure(408, .none, "Request Timeout"), .timeout)
    XCTAssertEqual(failure(504), .timeout)
    XCTAssertEqual(failure(0, .noResponse), .timeout)
    XCTAssertEqual(failure(0, .serverTimeout), .timeout)
    XCTAssertEqual(failure(503, .none, "Service Unavailable"), .network)
    XCTAssertEqual(failure(0, .ioError), .network)
    XCTAssertEqual(failure(500, .none, "Server Internal Error"), .unknown)
  }

  func testCodecOrderIsOpusG722PcmaPcmu() {
    let have = ["PCMU", "speex", "opus", "PCMA", "telephone-event", "G722", "GSM", "speex"]
    let plan = Mapping.codecPlan(have)
    XCTAssertEqual(
      plan.filter(\.enabled).map { have[$0.index] }, ["opus", "G722", "PCMA", "PCMU", "telephone-event"])
    XCTAssertEqual(plan.filter { !$0.enabled }.map { have[$0.index] }, ["speex", "GSM", "speex"])
    XCTAssertEqual(plan.map(\.index).sorted(), Array(have.indices))
  }

  func testHdIsOpusOrG722() {
    XCTAssertTrue(Mapping.isHd(mimeType: "opus"))
    XCTAssertTrue(Mapping.isHd(mimeType: "G722"))
    XCTAssertTrue(Mapping.isHd(mimeType: "g722"))
    XCTAssertFalse(Mapping.isHd(mimeType: "PCMA"))
    XCTAssertFalse(Mapping.isHd(mimeType: nil))
  }

  func testLinphoneDeviceKinds() {
    let expected: [LpAudioDeviceKind: VpAudioRoute] = [
      .earpiece: .earpiece, .speaker: .speaker,
      .bluetooth: .bluetooth, .bluetoothA2DP: .bluetooth, .hearingAid: .bluetooth,
      .headset: .wiredHeadset, .headphones: .wiredHeadset, .genericUsb: .wiredHeadset,
    ]
    for kind in LpAudioDeviceKind.allCases {
      XCTAssertEqual(Mapping.audioRoute(kind), expected[kind], "\(kind)")
    }
  }

  func testAudioSessionPorts() {
    let expected: [VpAudioPort: VpAudioRoute] = [
      .builtInReceiver: .earpiece, .builtInSpeaker: .speaker,
      // AirPods: hands-free in a call, A2DP outside one, LE for newer ones.
      .bluetoothHFP: .bluetooth, .bluetoothA2DP: .bluetooth, .bluetoothLE: .bluetooth,
      .headphones: .wiredHeadset, .headsetMic: .wiredHeadset, .usbAudio: .wiredHeadset,
      .carAudio: .car,
    ]
    for port in VpAudioPort.allCases {
      XCTAssertEqual(Mapping.audioRoute(port: port), expected[port], "\(port)")
    }
    // Every route the app can show is reachable from a port.
    XCTAssertEqual(Set(expected.values), Set(VpAudioRoute.allCases))
  }

  func testDeviceKindsLeadBackToTheirRoute() {
    for route in VpAudioRoute.allCases {
      for kind in Mapping.deviceKinds(for: route) { XCTAssertEqual(Mapping.audioRoute(kind), route) }
    }
    XCTAssertEqual(Mapping.deviceKinds(for: .bluetooth).first, .bluetooth)
    XCTAssertTrue(Mapping.deviceKinds(for: .car).isEmpty)
  }
}
