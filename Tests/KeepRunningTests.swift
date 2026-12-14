import XCTest
@testable import Friction

final class KeepRunningTests: XCTestCase {
    func testReopensSettingsRightAfterTheToggle() {
        XCTAssertTrue(KeepRunning.shouldReopenSettings(askedAt: 1000, now: 1005))
    }

    func testIgnoresARequestThatIsStale() {
        XCTAssertFalse(KeepRunning.shouldReopenSettings(askedAt: 1000, now: 1000 + KeepRunning.reopenWindow))
    }

    func testIgnoresNoRequestOrOneFromTheFuture() {
        XCTAssertFalse(KeepRunning.shouldReopenSettings(askedAt: nil, now: 1000))
        XCTAssertFalse(KeepRunning.shouldReopenSettings(askedAt: 2000, now: 1000))
    }
}
