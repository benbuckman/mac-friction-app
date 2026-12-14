import XCTest
@testable import Friction

final class PeerRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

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

    private func snooze(_ id: String = "s1", at: TimeInterval = -10, until: TimeInterval = 1790) -> PeerSnooze {
        PeerSnooze(id: id, at: now.addingTimeInterval(at), until: now.addingTimeInterval(until))
    }

    func testAppliesAFreshSnooze() {
        XCTAssertTrue(PeerRules.shouldApply(snooze(), known: [], ended: [], now: now))
    }

    func testAppliesASnoozeOnce() {
        XCTAssertFalse(PeerRules.shouldApply(snooze(), known: ["s1"], ended: [], now: now))
    }

    func testIgnoresASnoozeSpentWhileApart() {
        XCTAssertFalse(PeerRules.shouldApply(snooze(at: -600), known: [], ended: [], now: now))
    }

    func testIgnoresASnoozeThatHasRunOut() {
        XCTAssertFalse(PeerRules.shouldApply(snooze(at: -1900, until: -100), known: [], ended: [], now: now))
    }

    func testNoSnoozeMeansNothingToApply() {
        XCTAssertFalse(PeerRules.shouldApply(nil, known: [], ended: [], now: now))
    }

    // Ending a snooze early, from either Mac

    func testEndsASnoozeThisMacHasOnce() {
        let until = now.addingTimeInterval(600)
        XCTAssertEqual(PeerRules.snoozesToEnd(["s1"], known: ["s1": until], ended: [], now: now), ["s1": until])
        XCTAssertEqual(PeerRules.snoozesToEnd(["s1"], known: ["s1": until], ended: ["s1"], now: now), [:])
    }

    func testIgnoresEndsOfSnoozesThisMacDoesNotHaveOrThatRanOut() {
        XCTAssertEqual(PeerRules.snoozesToEnd(["other"], known: ["s1": now.addingTimeInterval(600)], ended: [], now: now), [:])
        XCTAssertEqual(PeerRules.snoozesToEnd(["s1"], known: ["s1": now.addingTimeInterval(-1)], ended: [], now: now), [:])
    }

    func testMatchesASnoozeSavedInWholeSeconds() {
        let until = now.addingTimeInterval(600.4)
        XCTAssertTrue(PeerRules.sameSnooze(now.addingTimeInterval(600), until))
        XCTAssertFalse(PeerRules.sameSnooze(now.addingTimeInterval(660), until))
        XCTAssertFalse(PeerRules.sameSnooze(nil, until))
    }
}
