import XCTest
@testable import Friction

/// The cooling-off rule from DESIGN.md: changes less than 1 hour before a block, or during
/// it, don't simply apply.
final class ReconcilerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
    /// Dims for the first 5 minutes, or to the event's end if sooner.
    private let fiveMinutes: (Date, Date) -> Date = { start, end in min(end, start.addingTimeInterval(300)) }

    private func block(_ id: String, _ start: Double, _ end: Double, title: String = "🛑 🏃 Run") -> Block {
        Block(id: id, title: title, kind: .run, start: at(start), end: at(end))
    }

    private func run(_ snapshot: [PlannedBlock], _ calendar: [Block], snoozes: Int = 2) -> Reconciler.Result {
        Reconciler.reconcile(snapshot: snapshot, calendar: calendar, now: now, dimEnd: fiveMinutes, snoozesLeft: snoozes)
    }

    func testNewBlocksAreAdded() {
        let result = run([], [block("a", 120, 150)])
        XCTAssertEqual(result.blocks.map(\.id), ["a"])
        XCTAssertEqual(result.events, [])
    }

    func testEarlyDeleteRemovesTheBlock() {
        let snapshot = [PlannedBlock(block("a", 120, 150))]
        XCTAssertEqual(run(snapshot, []).blocks, [])
    }

    func testLateDeleteKeepsTheBlockAndLogsOnce() {
        let snapshot = [PlannedBlock(block("a", 30, 60))]
        let first = run(snapshot, [])
        XCTAssertEqual(first.blocks.map(\.id), ["a"])
        XCTAssertTrue(first.blocks[0].orphaned)
        XCTAssertEqual(first.events, [.lateDelete(title: "🛑 🏃 Run")])
        XCTAssertEqual(run(first.blocks, []).events, [], "a second pass doesn't log it again")
    }

    func testLateDeleteOfAnEndedBlockIsNotLogged() {
        var planned = PlannedBlock(block("a", -2, 30))
        planned.ended = true
        XCTAssertEqual(run([planned], []).events, [])
    }

    func testDeleteDuringTheBlockKeepsIt() {
        let snapshot = [PlannedBlock(block("a", -2, 30))]
        XCTAssertEqual(run(snapshot, []).blocks.map(\.id), ["a"])
    }

    func testEarlyMoveIsFree() {
        let snapshot = [PlannedBlock(block("a", 120, 150))]
        let result = run(snapshot, [block("a", 180, 210)], snoozes: 0)
        XCTAssertEqual(result.blocks.first?.start, at(180))
        XCTAssertEqual(result.events, [])
    }

    func testLateMoveSpendsASnooze() {
        let snapshot = [PlannedBlock(block("a", 30, 60))]
        let result = run(snapshot, [block("a", 90, 120)], snoozes: 1)
        XCTAssertEqual(result.blocks.first?.start, at(90))
        XCTAssertEqual(result.events, [.lateMove(title: "🛑 🏃 Run", from: at(30), to: at(90))])
    }

    func testLateMoveWithNoSnoozesKeepsTheOriginalTimeAndLogsOnce() {
        let snapshot = [PlannedBlock(block("a", 30, 60))]
        let first = run(snapshot, [block("a", 90, 120)], snoozes: 0)
        XCTAssertEqual(first.blocks.first?.start, at(30))
        XCTAssertEqual(first.events, [.lateMoveRefused(title: "🛑 🏃 Run", to: at(90))])
        XCTAssertEqual(run(first.blocks, [block("a", 90, 120)], snoozes: 0).events, [])
    }

    func testShorteningSoTheDimmingEndsSoonerCountsAsAMove() {
        // Ending the event 2 minutes after its start cuts the 5-minute dimming short.
        let snapshot = [PlannedBlock(block("a", 30, 60))]
        let result = run(snapshot, [block("a", 30, 32)], snoozes: 0)
        XCTAssertEqual(result.blocks.first?.end, at(60))
        XCTAssertEqual(result.events.count, 1)
    }

    func testShorteningThatLeavesTheDimmingWholeIsFree() {
        // With 5-minute dimming, a 30-minute block cut to 10 minutes still dims for 5.
        let snapshot = [PlannedBlock(block("a", 30, 60))]
        let result = run(snapshot, [block("a", 30, 40)], snoozes: 0)
        XCTAssertEqual(result.blocks.first?.end, at(40))
        XCTAssertEqual(result.events, [])
    }

    func testMovingEarlierIsFreeWhenItCoversTheOldDimming() {
        let snapshot = [PlannedBlock(block("a", 30, 60))]
        let result = run(snapshot, [block("a", 20, 60)], snoozes: 0)
        XCTAssertEqual(result.blocks.first?.start, at(20))
        XCTAssertEqual(result.events, [])
    }

    func testMovingEarlierKeepingTheSameLengthIsFree() {
        // With 5-minute dimming, 30–60 moved to 20–50 still dims for 5 minutes.
        let snapshot = [PlannedBlock(block("a", 30, 60))]
        let result = run(snapshot, [block("a", 20, 50)], snoozes: 0)
        XCTAssertEqual(result.blocks.first?.start, at(20))
        XCTAssertEqual(result.events, [])
    }

    func testMovingAStartedBlockEarlierIsNotFree() {
        // Two minutes into a 5-minute dimming, moving it 10 minutes earlier would end it.
        let snapshot = [PlannedBlock(block("a", -2, 30))]
        let result = run(snapshot, [block("a", -12, 20)], snoozes: 0)
        XCTAssertEqual(result.blocks.first?.start, at(-2))
        XCTAssertEqual(result.events.count, 1)
    }

    func testMovingEarlierIntoThePastIsNotFree() {
        // Moving a block to before now would end it without dimming, so it's a move.
        let snapshot = [PlannedBlock(block("a", 30, 60))]
        let result = run(snapshot, [block("a", -60, -30)], snoozes: 0)
        XCTAssertEqual(result.blocks.first?.start, at(30))
        XCTAssertEqual(result.events.count, 1)
    }

    func testRenamingKeepsTheTimes() {
        let snapshot = [PlannedBlock(block("a", 30, 60))]
        let result = run(snapshot, [block("a", 30, 60, title: "🛑 🚴 Ride")])
        XCTAssertEqual(result.blocks.first?.title, "🛑 🚴 Ride")
        XCTAssertEqual(result.events, [])
    }

    func testFinishedBlocksAreDropped() {
        let snapshot = [PlannedBlock(block("a", -30, 0))]
        XCTAssertEqual(run(snapshot, []).blocks, [])
    }

    func testSnoozeAndEndedSurviveAReconcile() {
        var planned = PlannedBlock(block("a", -2, 30))
        planned.snoozedUntil = at(28)
        let result = run([planned], [block("a", -2, 30)])
        XCTAssertEqual(result.blocks.first?.snoozedUntil, at(28))
    }

    // A change counts as late only if Friction saw the block within its last hour.

    func testDeletionWhileTheMacSleptIsFree() {
        // Last seen 2 hours ago; the block starts in 30 minutes, so its hour began 30 minutes ago.
        var planned = PlannedBlock(block("a", 30, 60))
        planned.lastSeen = at(-120)
        let result = run([planned], [])
        XCTAssertEqual(result.blocks, [])
        XCTAssertEqual(result.events, [])
    }

    func testDeletionAfterBeingSeenInTheHourIsLate() {
        var planned = PlannedBlock(block("a", 30, 60))
        planned.lastSeen = at(-10)
        XCTAssertEqual(run([planned], []).events, [.lateDelete(title: "🛑 🏃 Run")])
    }

    func testMoveMadeBeforeTheHourIsFree() {
        var moved = block("a", 90, 120)
        moved.lastModified = at(-60)
        let result = run([PlannedBlock(block("a", 30, 60))], [moved], snoozes: 0)
        XCTAssertEqual(result.blocks.first?.start, at(90))
        XCTAssertEqual(result.events, [])
    }

    func testMoveMadeInTheHourSpendsASnooze() {
        var moved = block("a", 90, 120)
        moved.lastModified = at(-5)
        let result = run([PlannedBlock(block("a", 30, 60))], [moved], snoozes: 1)
        XCTAssertEqual(result.events, [.lateMove(title: "🛑 🏃 Run", from: at(30), to: at(90))])
    }

    func testMoveWithoutATimeWhileTheMacSleptIsFree() {
        var planned = PlannedBlock(block("a", 30, 60))
        planned.lastSeen = at(-120)
        let result = run([planned], [block("a", 90, 120)], snoozes: 0)
        XCTAssertEqual(result.blocks.first?.start, at(90))
        XCTAssertEqual(result.events, [])
    }

    func testSeenBlocksRecordWhenTheyWereSeen() {
        XCTAssertEqual(run([], [block("a", 120, 150)]).blocks.first?.lastSeen, now)
        XCTAssertEqual(run([PlannedBlock(block("a", 120, 150))], [block("a", 120, 150)]).blocks.first?.lastSeen, now)
    }

    // A snooze postpones the dimming when blocks dim for their first N minutes.

    func testSnoozePostponesTheDimming() {
        var planned = PlannedBlock(block("a", -2, 30))
        planned.snoozedUntil = at(28)
        XCTAssertEqual(Reconciler.dimEnd(of: planned, base: fiveMinutes, snoozePostpones: true), at(33))
        XCTAssertEqual(Reconciler.dimEnd(of: planned, base: fiveMinutes, snoozePostpones: false), at(3))
    }

    func testEndingASnoozeEarlyRunsTheFullDimmingFromThen() {
        // Snoozed 2 minutes in, ended 5 minutes later, at "now": 5 minutes of dimming from now.
        var planned = PlannedBlock(block("a", -7, 30))
        planned.snoozedUntil = now
        XCTAssertEqual(Reconciler.dimEnd(of: planned, base: fiveMinutes, snoozePostpones: true), at(5))
    }

    func testAnEventThatEndedDuringASnoozeIsNotADelete() {
        // The event ran from 30 to 5 minutes ago. The snooze moved its 5 minutes of dimming to
        // end 3 minutes from now. The calendar no longer lists the event, because it has ended.
        var planned = PlannedBlock(block("a", -30, -5))
        planned.snoozedUntil = at(-2)
        planned.lastSeen = at(-10)
        let result = Reconciler.reconcile(snapshot: [planned], calendar: [], now: now,
                                          dimEnd: fiveMinutes, snoozesLeft: 2, snoozePostpones: true)
        XCTAssertEqual(result.events, [])
        XCTAssertEqual(result.blocks.map(\.id), ["a"])
        XCTAssertEqual(result.blocks.first?.orphaned, false)
    }

    func testASnoozedBlockIsKeptUntilItsPostponedDimmingEnds() {
        // The block's own 5 minutes ended 2 minutes ago, but the snooze moved them later.
        var planned = PlannedBlock(block("a", -7, 30))
        planned.snoozedUntil = at(20)
        let result = Reconciler.reconcile(snapshot: [planned], calendar: [block("a", -7, 30)], now: now,
                                          dimEnd: fiveMinutes, snoozesLeft: 2, snoozePostpones: true)
        XCTAssertEqual(result.blocks.map(\.id), ["a"])
    }

    func testTwoLateMovesSpendTwoSnoozesThenStop() {
        let snapshot = [PlannedBlock(block("a", 10, 40)), PlannedBlock(block("b", 20, 50)), PlannedBlock(block("c", 30, 60))]
        let calendar = [block("a", 70, 100), block("b", 80, 110), block("c", 90, 120)]
        let result = run(snapshot, calendar, snoozes: 2)
        XCTAssertEqual(result.events.filter { if case .lateMove = $0 { true } else { false } }.count, 2)
        XCTAssertEqual(result.events.filter { if case .lateMoveRefused = $0 { true } else { false } }.count, 1)
    }
}

final class BudgetClockTests: XCTestCase {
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

    func testDayStartsAt4AM() {
        XCTAssertEqual(BudgetClock.dayStart(containing: date("2026-12-08 10:00"), calendar: calendar), date("2026-12-08 04:00"))
        XCTAssertEqual(BudgetClock.dayStart(containing: date("2026-12-08 04:00"), calendar: calendar), date("2026-12-08 04:00"))
        // Past midnight, still the evening before for the budget.
        XCTAssertEqual(BudgetClock.dayStart(containing: date("2026-12-09 01:30"), calendar: calendar), date("2026-12-08 04:00"))
    }

    func testWeekStartsAt4AMMonday() {
        // 2026-12-07 is a Monday.
        XCTAssertEqual(BudgetClock.weekStart(containing: date("2026-12-07 09:00"), calendar: calendar), date("2026-12-07 04:00"))
        XCTAssertEqual(BudgetClock.weekStart(containing: date("2026-12-13 23:00"), calendar: calendar), date("2026-12-07 04:00"))
        // Early Monday morning still belongs to the week before.
        XCTAssertEqual(BudgetClock.weekStart(containing: date("2026-12-14 03:00"), calendar: calendar), date("2026-12-07 04:00"))
        XCTAssertEqual(BudgetClock.weekStart(containing: date("2026-12-14 04:00"), calendar: calendar), date("2026-12-14 04:00"))
    }

    func testBudgetCounts() {
        let entries = [
            LogEntry(date: date("2026-12-08 07:00"), kind: .snooze),
            LogEntry(date: date("2026-12-08 08:00"), kind: .lateMove),
            LogEntry(date: date("2026-12-09 02:00"), kind: .snooze),
            LogEntry(date: date("2026-12-08 09:00"), kind: .undim),
            LogEntry(date: date("2026-12-08 09:30"), kind: .didIt),
        ]
        XCTAssertEqual(EscapeBudget.snoozesUsed(entries, on: date("2026-12-08 22:00"), calendar: calendar), 3)
        XCTAssertEqual(EscapeBudget.snoozesUsed(entries, on: date("2026-12-09 10:00"), calendar: calendar), 0)
        XCTAssertEqual(EscapeBudget.undimsUsed(entries, inWeekOf: date("2026-12-12 10:00"), calendar: calendar), 1)
        XCTAssertEqual(EscapeBudget.undimsUsed(entries, inWeekOf: date("2026-12-14 10:00"), calendar: calendar), 0)
    }
}

final class WarningListTests: XCTestCase {
    func testParse() {
        XCTAssertEqual(WarningList.parse("15, 10, 5, 1"), [15, 10, 5, 1])
        XCTAssertEqual(WarningList.parse("1,5 ,15,5"), [15, 5, 1])
        XCTAssertEqual(WarningList.parse(""), [])
        XCTAssertEqual(WarningList.parse(" , "), [])
        XCTAssertNil(WarningList.parse("15, ten"))
        XCTAssertNil(WarningList.parse("0"))
        XCTAssertNil(WarningList.parse("2.5"))
    }
}
