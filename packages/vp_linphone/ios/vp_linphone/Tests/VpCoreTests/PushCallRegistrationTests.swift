import XCTest

@testable import VpCore

@MainActor final class PushCallRegistrationTests: XCTestCase {
  private final class Registry: PushCallRegistering {
    var asked = 0
    /// PushKit may answer while it is being asked.
    var answer: (() -> Void)?
    func registerForCalls() {
      asked += 1
      answer?()
    }
  }
  private final class Receiver: PushCallTokenReceiving {
    var told: [String?] = []
    func voipTokenChanged(_ token: String?) { told.append(token) }
  }

  private let registry = Registry()
  private let token = PushCallToken()
  private var now = Date(timeIntervalSince1970: 1_800_000_000)
  private var logs: [String] = []
  private lazy var pushes = PushCallRegistration(
    registry: registry, token: token, clock: { [unowned self] in now }, log: { [unowned self] in logs.append($0) })

  func testEveryLaunchAsksSignedInOrNot() {
    pushes.launched(signedIn: false)
    XCTAssertEqual(registry.asked, 1)
    PushCallRegistration(registry: registry, token: PushCallToken()).launched(signedIn: true)
    XCTAssertEqual(registry.asked, 2)
  }

  func testWithNoTokenEveryChanceAsksAgainAndSaysSo() {
    pushes.launched(signedIn: false)
    pushes.tokenAsked()
    pushes.signedIn()
    pushes.opened()
    XCTAssertEqual(registry.asked, 4)
    XCTAssertEqual(logs.count, 3)
    pushes.received(Data([1]))
    pushes.tokenAsked()
    pushes.signedIn()
    pushes.opened()
    XCTAssertEqual(registry.asked, 4, "it has one")
    XCTAssertEqual(logs.last, "VoIP token received")
  }

  func testSignOutKeepsTheTokenForTheNextSignIn() {
    pushes.launched(signedIn: true)
    pushes.received(Data([1]))
    pushes.signedOut()
    XCTAssertEqual(token.current, "01")
    pushes.received(Data([2]))
    XCTAssertEqual(token.current, "02", "one that comes meanwhile is the phone's too")
    pushes.signedIn()
    XCTAssertEqual(registry.asked, 1)
  }

  func testATokenPushKitAlreadyHas() {
    registry.answer = { [unowned self] in pushes.alreadyHad(Data([2])) }
    pushes.launched(signedIn: false)
    XCTAssertEqual(token.current, "02")
  }

  func testAWithdrawnTokenIsToldAndNotTakenBackFromTheCache() {
    let receiver = Receiver()
    token.receiver = receiver
    pushes.launched(signedIn: true)
    pushes.received(Data([7]))
    pushes.invalidated()
    registry.answer = { [unowned self] in pushes.alreadyHad(Data([7])) }
    pushes.opened()
    XCTAssertNil(token.current, "PushKit's cache still had it")
    pushes.received(Data([8]))
    XCTAssertEqual(receiver.told, ["07", nil, "08"])
    // iOS itself may give the old one again.
    pushes.invalidated()
    pushes.received(Data([8]))
    XCTAssertEqual(token.current, "08")
  }

  func testSupportHearsOfASignedInPhoneWithNoToken() {
    pushes.launched(signedIn: false)
    now += 1000
    XCTAssertNil(pushes.supportNote(), "nobody is signed in")
    pushes.signedIn()
    now += 170
    pushes.signedIn()
    XCTAssertNil(pushes.supportNote(), "it may still come")
    now += 70
    XCTAssertEqual(
      pushes.supportNote(),
      "[vp_linphone: signed in with no VoIP token for 4 min. Calls ring only while the app is open]")
    pushes.received(Data([1]))
    XCTAssertNil(pushes.supportNote())
    pushes.invalidated()
    now += 200
    XCTAssertNotNil(pushes.supportNote())
    pushes.signedOut()
    XCTAssertNil(pushes.supportNote())
  }

  func testTheTokenIsNeverLogged() {
    pushes.launched(signedIn: true)
    pushes.opened()
    pushes.received(Data([0xab, 0xcd, 0xef]))
    pushes.invalidated()
    XCTAssertFalse(logs.isEmpty)
    XCTAssertFalse(logs.contains { $0.contains("abcdef") })
  }
}
