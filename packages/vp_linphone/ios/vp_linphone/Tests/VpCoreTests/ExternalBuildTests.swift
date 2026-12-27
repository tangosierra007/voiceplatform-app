import XCTest

/// A switch, not a test: while it is skipped, `tool/ios/release/testflight.sh
/// external` makes no build for people outside the company.
final class ExternalBuildTests: XCTestCase {
  func testExternalBuildsAreSignedOff() throws {
    throw XCTSkip("builds for people outside the company aren't allowed yet")
  }
}
