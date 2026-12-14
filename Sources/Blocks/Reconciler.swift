import Foundation

/// A block in Friction's own copy of the schedule. It outlives the calendar event, so a block
/// deleted in its last hour still runs. See "Cooling off" in DESIGN.md.
struct PlannedBlock: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var kind: String?
    var start: Date
    var end: Date
    /// Not dimming until this time, after a snooze.
    var snoozedUntil: Date?
    /// Ended early, by an undim or "I did my workout".
    var ended = false
    /// Its event was deleted or unmarked in the last hour, so only Friction's copy remains.
    var orphaned = false
    /// The times of a late move that was refused for lack of snoozes, so it's logged once.
    var refusedMove: String?
    /// The last time Friction saw this block on the calendar. A change counts as late only if
    /// Friction saw the block within its last hour, so a change made while the Mac slept
    /// doesn't.
    var lastSeen: Date?

    init(_ block: Block) {
        id = block.id
        title = block.title
        kind = block.kind?.rawValue
        start = block.start
        end = block.end
    }
}

/// Compares the calendar with Friction's copy and applies the cooling-off rule. Pure, so it's
/// tested without a calendar.
enum Reconciler {
    /// Changes less than this before a block starts, or while it runs, don't simply apply.
    static let lockWindow: TimeInterval = 3600

    /// When `block` stops dimming. With `snoozePostpones`, a snooze moves the dimming after it:
    /// the block dims for its usual length once the snooze ends. This applies to the "first N
    /// minutes" setting, so a snooze can't simply outlast a short block.
    static func dimEnd(of block: PlannedBlock, base: (Date, Date) -> Date, snoozePostpones: Bool) -> Date {
        let normal = base(block.start, block.end)
        guard snoozePostpones, let until = block.snoozedUntil else { return normal }
        return max(normal, until.addingTimeInterval(normal.timeIntervalSince(block.start)))
    }

    struct Result: Equatable {
        var blocks: [PlannedBlock]
        var events: [Event]
    }

    /// What the reconciler noticed, for the log.
    enum Event: Equatable {
        case lateMove(title: String, from: Date, to: Date)
        case lateMoveRefused(title: String, to: Date)
        case lateDelete(title: String)
    }

    /// - Parameters:
    ///   - snapshot: Friction's copy, from the last run.
    ///   - calendar: the blocks on the calendar now.
    ///   - dimEnd: when a block with this start and end stops dimming, under the current setting.
    ///   - snoozesLeft: today's snoozes left. Each accepted late move spends one.
    ///   - snoozePostpones: whether a snooze moves the dimming after it. See `dimEnd(of:)`.
    static func reconcile(snapshot: [PlannedBlock], calendar: [Block], now: Date,
                          dimEnd: (Date, Date) -> Date, snoozesLeft: Int,
                          snoozePostpones: Bool = false) -> Result {
        var current: [String: Block] = [:]
        for block in calendar where current[block.id] == nil { current[block.id] = block }

        var result: [PlannedBlock] = []
        var events: [Event] = []
        var left = snoozesLeft
        var seen = Set<String>()

        for old in snapshot {
            // A block whose dimming has finished is done with.
            let oldEnd = Self.dimEnd(of: old, base: dimEnd, snoozePostpones: snoozePostpones)
            guard oldEnd > now else { continue }
            let lockStart = old.start.addingTimeInterval(-lockWindow)
            let locked = now >= lockStart
            // Friction saw the block within its last hour, so a change it notices now was made
            // in that hour. A block from before this rule has no record, so it counts as seen.
            let seenInWindow = old.lastSeen.map { $0 >= lockStart } ?? true

            guard let new = current[old.id] else {
                // The calendar lists only events that haven't ended. A block whose dimming a
                // snooze moved past its event's end is still running, not deleted.
                if old.end <= now {
                    result.append(old)
                    continue
                }
                // Gone from the calendar: deleted, unmarked, or declined. Late only if Friction
                // saw it within its last hour, so a deletion made while the Mac slept is free.
                if locked && seenInWindow {
                    // A block that already ended isn't being dodged, so its deletion isn't logged.
                    if !old.orphaned && !old.ended { events.append(.lateDelete(title: old.title)) }
                    var kept = old
                    kept.orphaned = true
                    result.append(kept)
                }
                continue
            }
            seen.insert(old.id)

            var updated = old
            updated.title = new.title
            updated.kind = new.kind?.rawValue
            updated.orphaned = false
            updated.lastSeen = now

            // When the change was made: the event's last-modified time when the calendar gives
            // one, or else judged by when Friction last saw the block.
            let changedInWindow = new.lastModified.map { $0 >= lockStart } ?? seenInWindow

            if new.start == old.start && new.end == old.end || !locked || !changedInWindow {
                updated.start = new.start
                updated.end = new.end
                updated.refusedMove = nil
                result.append(updated)
                continue
            }

            // A change in the last hour. It's free only if it tightens the block: it starts no
            // later, and the dimming still ahead is at least as long as before. So moving a block
            // earlier is free, but moving it into the past, or cutting its dimming short, isn't.
            let newRemaining = max(0, dimEnd(new.start, new.end).timeIntervalSince(max(now, new.start)))
            let oldRemaining = max(0, oldEnd.timeIntervalSince(max(now, old.start)))
            let tightens = new.start <= old.start && newRemaining >= oldRemaining
            if tightens {
                updated.start = new.start
                updated.end = new.end
                result.append(updated)
            } else if left > 0 {
                left -= 1
                events.append(.lateMove(title: new.title, from: old.start, to: new.start))
                updated.start = new.start
                updated.end = new.end
                updated.refusedMove = nil
                result.append(updated)
            } else {
                let signature = "\(new.start.timeIntervalSince1970)-\(new.end.timeIntervalSince1970)"
                if old.refusedMove != signature { events.append(.lateMoveRefused(title: new.title, to: new.start)) }
                var kept = old
                kept.title = new.title
                kept.refusedMove = signature
                result.append(kept)
            }
        }

        for block in calendar where !seen.contains(block.id) && dimEnd(block.start, block.end) > now {
            seen.insert(block.id)
            var added = PlannedBlock(block)
            added.lastSeen = now
            result.append(added)
        }
        result.sort { $0.start < $1.start }
        return Result(blocks: result, events: events)
    }
}
