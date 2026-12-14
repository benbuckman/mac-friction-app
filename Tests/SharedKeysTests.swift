import XCTest
@testable import Friction

final class SharedKeysTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    private func date(_ text: String) -> Date {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: text)!
    }

    func testKeyNames() {
        XCTAssertEqual(SharedKeys.dateString(date("2026-12-08 01:30"), calendar: calendar), "2026-12-08")
        XCTAssertEqual(SharedKeys.snoozes(day: "2026-12-08", mac: "ABCD1234"), "friction.snoozes.2026-12-08.ABCD1234")
        XCTAssertEqual(SharedKeys.undims(week: "2026-12-07", mac: "ABCD1234"), "friction.undims.2026-12-07.ABCD1234")
        XCTAssertEqual(SharedKeys.dayStatus(day: "2026-12-08"), "day-status.2026-12-08")
    }

    func testOthersTotalLeavesOutThisMacAndOtherDays() {
        let values: [String: Any] = [
            "friction.snoozes.2026-12-08.MINE": 2,
            "friction.snoozes.2026-12-08.WORK": 1,
            "friction.snoozes.2026-12-07.WORK": 1,
            "friction.undims.2026-12-07.WORK": 1,
            "day-status.2026-12-08": ["done": true],
        ]
        let prefix = SharedKeys.snoozes(day: "2026-12-08", mac: "")
        XCTAssertEqual(SharedKeys.othersTotal(prefix: prefix, excluding: "MINE", in: values), 1)
    }

    func testDayStatus() {
        XCTAssertTrue(SharedKeys.dayIsSettled(["done": true, "skipped": false]))
        XCTAssertTrue(SharedKeys.dayIsSettled(["done": false, "skipped": true]))
        XCTAssertFalse(SharedKeys.dayIsSettled(["done": false, "skipped": false]))
        XCTAssertFalse(SharedKeys.dayIsSettled(nil))
        XCTAssertFalse(SharedKeys.dayIsSettled("yes"))
    }

    func testStaleKeysAreOnlyOldFrictionKeys() {
        let keys = [
            "friction.snoozes.2026-10-01.MINE",
            "friction.undims.2026-10-26.WORK",
            "friction.snoozes.2026-12-01.MINE",
            "day-status.2026-10-01",
        ]
        let stale = SharedKeys.stale(keys, now: date("2026-12-08 10:00"), calendar: calendar)
        XCTAssertEqual(Set(stale), ["friction.snoozes.2026-10-01.MINE", "friction.undims.2026-10-26.WORK"])
    }
}

final class BlockDedupeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func block(_ id: String, _ title: String, _ startMin: Double, _ endMin: Double) -> Block {
        Block(id: id, title: title, kind: nil, start: t0.addingTimeInterval(startMin * 60), end: t0.addingTimeInterval(endMin * 60))
    }

    func testOneEventOnTwoCalendarsCountsOnce() {
        // An invitation has the same server ID on both calendars.
        let result = Block.deduplicated([block("uid-1", "🛑 Run", 0, 30), block("uid-1", "🛑 Run", 0, 30)])
        XCTAssertEqual(result.map(\.id), ["uid-1"])
    }

    func testACopyWithTheSameTitleAndTimesCountsOnce() {
        let result = Block.deduplicated([block("b", "🛑 Run", 0, 30), block("a", "🛑 Run", 0, 30)])
        XCTAssertEqual(result.map(\.id), ["a"], "the kept copy is the same one every time")
    }

    func testDifferentBlocksAreKeptInStartOrder() {
        let result = Block.deduplicated([block("b", "🛑 Errands", 60, 90), block("a", "🛑 Run", 0, 30), block("c", "🛑 Run", 0, 45)])
        XCTAssertEqual(result.map(\.id), ["a", "c", "b"])
    }

    func testCountsByMac() {
        let prefix = SharedKeys.snoozes(day: "2026-12-14", mac: "")
        let values: [String: Any] = [prefix + "A": 1, prefix + "B": 2, "friction.snoozes.2026-12-13.A": 5, "other": 3]
        XCTAssertEqual(SharedKeys.byMac(prefix: prefix, in: values), ["A": 1, "B": 2])
    }
}
