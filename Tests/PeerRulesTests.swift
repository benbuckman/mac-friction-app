import XCTest
@testable import Friction

final class PeerRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func snooze(_ id: String = "s1", at: TimeInterval = -10, until: TimeInterval = 1790,
                        endedAt: TimeInterval? = nil) -> PeerSnooze {
        PeerSnooze(id: id, at: now.addingTimeInterval(at), until: now.addingTimeInterval(until),
                   endedAt: endedAt.map { now.addingTimeInterval($0) })
    }

    // Counts from other Macs

    func testAddsUpOtherMacsAndLeavesOutThisOne() {
        XCTAssertEqual(PeerRules.othersTotal([["me": 2, "a": 1], ["b": 1]], excluding: "me"), 2)
    }

    func testAMacInTwoSourcesCountsOnceAtItsHighest() {
        XCTAssertEqual(PeerRules.othersTotal([["a": 1], ["a": 2]], excluding: "me"), 2)
    }

    func testNoSourcesMeansNothingSpent() {
        XCTAssertEqual(PeerRules.othersTotal([], excluding: "me"), 0)
    }

    // Another Mac's snooze

    func testAppliesAFreshSnooze() {
        XCTAssertEqual(PeerRules.action(for: snooze(), applied: [], ended: [], now: now),
                       .apply(until: now.addingTimeInterval(1790)))
    }

    func testAppliesASnoozeOnce() {
        XCTAssertEqual(PeerRules.action(for: snooze(), applied: ["s1"], ended: [], now: now), .none)
    }

    func testIgnoresASnoozeSpentWhileApart() {
        XCTAssertEqual(PeerRules.action(for: snooze(at: -600), applied: [], ended: [], now: now), .none)
    }

    func testIgnoresASnoozeThatHasRunOut() {
        XCTAssertEqual(PeerRules.action(for: snooze(at: -1900, until: -100), applied: [], ended: [], now: now), .none)
    }

    func testEndsAnAppliedSnoozeOnce() {
        let ended = snooze(endedAt: -1)
        XCTAssertEqual(PeerRules.action(for: ended, applied: ["s1"], ended: [], now: now),
                       .end(until: now.addingTimeInterval(1790)))
        XCTAssertEqual(PeerRules.action(for: ended, applied: ["s1"], ended: ["s1"], now: now), .none)
    }

    func testDoesNotEndASnoozeThatWasNeverApplied() {
        XCTAssertEqual(PeerRules.action(for: snooze(endedAt: -1), applied: [], ended: [], now: now), .none)
    }

    func testNoSnoozeMeansNothingToDo() {
        XCTAssertEqual(PeerRules.action(for: nil, applied: [], ended: [], now: now), .none)
    }
}
