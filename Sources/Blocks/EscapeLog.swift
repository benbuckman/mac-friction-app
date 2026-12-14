import AppKit
import Foundation

/// One entry in Friction's log: every escape from a block, and every way around one.
struct LogEntry: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        /// A 30-minute snooze, with a reason.
        case snooze
        /// A block ended early from the budget, with a reason.
        case undim
        /// "I did my workout": ends an exercise or meditation block, uncounted, on the honor system.
        case didIt
        /// A block moved in its last hour. Spends a snooze.
        case lateMove
        /// A late move with no snoozes left, so the block kept its original time.
        case lateMoveRefused
        /// A block deleted or unmarked in its last hour, so Friction kept it.
        case lateDelete
        /// Friction quit during a block or the hour before it.
        case quitDuringBlock
        /// Friction couldn't read the calendar, so it kept using its own copy.
        case calendarUnavailable
        /// The system clock was changed.
        case clockChanged
        /// Friction stopped without quitting, such as a Force Quit or a crash, near a block.
        case stoppedUnexpectedly
        /// "Keep Friction running" was turned off outside Friction, such as in System Settings.
        case agentOff
        /// Friction updated itself to a newer build. Not a way around a block.
        case updated
        /// Another Mac snoozed, so this Mac's blocks were snoozed too. Spent on that Mac.
        case snoozeFromOtherMac
        /// Restarted on request, with `friction://restart`.
        case restarted

        /// Whether this spends one of the day's snoozes.
        var spendsSnooze: Bool { self == .snooze || self == .lateMove }
        /// Whether this spends the week's undim.
        var spendsUndim: Bool { self == .undim }

        var label: String {
            switch self {
            case .snooze: "Snoozed 30 minutes"
            case .undim: "Undimmed a block"
            case .didIt: "Ended a block: did the workout"
            case .lateMove: "Moved a block in its last hour, which spent a snooze"
            case .lateMoveRefused: "Moved a block in its last hour with no snoozes left, so it kept its time"
            case .lateDelete: "Deleted or unmarked a block in its last hour, so Friction kept it"
            case .quitDuringBlock: "Quit Friction during a block or the hour before it"
            case .calendarUnavailable: "Calendar unavailable, so Friction used its own copy"
            case .clockChanged: "The system clock changed"
            case .stoppedUnexpectedly: "Friction stopped without quitting, such as a Force Quit or a crash, near a block"
            case .agentOff: "Keep Friction running was turned off"
            case .updated: "Friction updated itself"
            case .snoozeFromOtherMac: "Snoozed with another Mac's snooze"
            case .restarted: "Friction restarted on request"
            }
        }
    }

    var id = UUID()
    var date: Date
    var kind: Kind
    var blockTitle: String?
    var reason: String?
    var detail: String?
}

/// The escape budget: two 30-minute snoozes a day, then 1 undim a week. With the shared iCloud
/// store, the budget is counted across every Mac that uses it. See DESIGN.md.
enum EscapeBudget {
    static let snoozesPerDay = 2
    static let undimsPerWeek = 1
    static let snoozeLength: TimeInterval = 30 * 60

    static func snoozesUsed(_ entries: [LogEntry], on date: Date, calendar: Calendar = .current) -> Int {
        let day = BudgetClock.dayStart(containing: date, calendar: calendar)
        return entries.filter { $0.kind.spendsSnooze && BudgetClock.dayStart(containing: $0.date, calendar: calendar) == day }.count
    }

    static func undimsUsed(_ entries: [LogEntry], inWeekOf date: Date, calendar: Calendar = .current) -> Int {
        let week = BudgetClock.weekStart(containing: date, calendar: calendar)
        return entries.filter { $0.kind.spendsUndim && BudgetClock.weekStart(containing: $0.date, calendar: calendar) == week }.count
    }
}

/// Friction's log, kept in Application Support. It's the record the weekly summary reads.
@MainActor
final class EscapeLog: ObservableObject {
    @Published private(set) var entries: [LogEntry] = []
    private let url: URL
    /// What the other Mac has spent, from the shared iCloud store: snoozes on the budget day and
    /// undims in the budget week containing the date. Set by the block engine.
    var otherCounts: ((Date) -> (snoozes: Int, undims: Int))?
    /// Called after this Mac spends a snooze or an undim, so the shared store gets the new count.
    var onSpend: (() -> Void)?

    init(directory: URL) {
        url = directory.appendingPathComponent("log.json")
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder.friction.decode([LogEntry].self, from: data) {
            entries = saved
        }
    }

    func add(_ kind: LogEntry.Kind, block: String? = nil, reason: String? = nil, detail: String? = nil, at date: Date = Date()) {
        entries.append(LogEntry(date: date, kind: kind, blockTitle: block, reason: reason, detail: detail))
        // Keep about a year, which is plenty for weekly summaries.
        let cutoff = date.addingTimeInterval(-370 * 24 * 3600)
        entries.removeAll { $0.date < cutoff }
        save()
        if kind.spendsSnooze || kind.spendsUndim { onSpend?() }
    }

    /// This Mac's own spending, for the shared store.
    func ownSnoozes(at date: Date = Date()) -> Int { EscapeBudget.snoozesUsed(entries, on: date) }
    func ownUndims(at date: Date = Date()) -> Int { EscapeBudget.undimsUsed(entries, inWeekOf: date) }

    /// Snoozes left today, across both Macs.
    func snoozesLeft(at date: Date = Date()) -> Int {
        let others = otherCounts?(date).snoozes ?? 0
        return max(0, EscapeBudget.snoozesPerDay - ownSnoozes(at: date) - others)
    }

    /// Undims left this week, across both Macs.
    func undimsLeft(at date: Date = Date()) -> Int {
        let others = otherCounts?(date).undims ?? 0
        return max(0, EscapeBudget.undimsPerWeek - ownUndims(at: date) - others)
    }

    /// Counts for the week that starts at `weekStart`.
    func summary(weekStart: Date) -> (snoozes: Int, undims: Int, other: Int) {
        let weekEnd = Calendar.current.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart
        let week = entries.filter { $0.date >= weekStart && $0.date < weekEnd }
        let snoozes = week.filter(\.kind.spendsSnooze).count
        let undims = week.filter(\.kind.spendsUndim).count
        // An update or a restart isn't a way around a block, and another Mac's snooze is counted
        // on that Mac.
        let notCounted = week.filter { [.updated, .restarted, .snoozeFromOtherMac].contains($0.kind) }.count
        return (snoozes, undims, week.count - snoozes - undims - notCounted)
    }

    /// Writes the log as readable text and opens it.
    func openAsText() {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE yyyy-MM-dd HH:mm"
        var lines = ["Friction log, newest first", ""]
        for entry in entries.reversed() {
            var line = "\(formatter.string(from: entry.date))  \(entry.kind.label)"
            if let block = entry.blockTitle { line += ". Block: \(block)" }
            if let detail = entry.detail { line += ". \(detail)" }
            if let reason = entry.reason { line += ". Reason: \(reason)" }
            lines.append(line)
        }
        if entries.isEmpty { lines.append("Nothing yet.") }
        let textURL = url.deletingLastPathComponent().appendingPathComponent("log.txt")
        try? lines.joined(separator: "\n").write(to: textURL, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(textURL)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder.friction.encode(entries) { try? data.write(to: url, options: .atomic) }
    }
}

extension JSONEncoder {
    static var friction: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var friction: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
