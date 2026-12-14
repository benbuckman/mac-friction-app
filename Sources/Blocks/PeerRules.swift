import Foundation

/// What one copy of Friction tells another over the local network. See "Other Macs on the
/// local network" in DESIGN.md.
struct PeerState: Codable, Equatable {
    /// The sender's Mac ID, the same one it uses in the iCloud store.
    var mac: String
    /// The sender's computer name, for Settings and the log.
    var name: String
    var sentAt: Date
    /// Snoozes the sender spent, by budget day, named by the day's date as `yyyy-MM-dd`.
    var snoozes: [String: Int]
    /// Undims the sender spent, by budget week, named by its Monday as `yyyy-MM-dd`.
    var undims: [String: Int]
    /// The sender's latest snooze, so the receiver can snooze its own blocks too.
    var snooze: PeerSnooze?
    /// Snoozes the sender ended early with "End snooze now", its own or another Mac's, by ID.
    /// Only those still running are listed.
    var endedSnoozes: [String] = []
}

/// A snooze one Mac spent, as told to the others.
struct PeerSnooze: Codable, Equatable {
    var id: String
    /// When it was spent.
    var at: Date
    var until: Date
}

/// The rules for sharing with other Macs. Pure, so they're tested without a network.
enum PeerRules {
    /// A snooze heard about later than this after it was spent isn't applied. So a snooze spent
    /// while the Macs were apart doesn't carry over when they meet again.
    static let freshness: TimeInterval = 120

    /// The total that other Macs spent, from several sources such as iCloud and the local
    /// network. Each source maps a Mac ID to its count. A Mac that appears in more than one
    /// source counts once, at the highest count any source reports for it.
    static func othersTotal(_ sources: [[String: Int]], excluding mac: String) -> Int {
        var best: [String: Int] = [:]
        for source in sources {
            for (other, count) in source where other != mac {
                best[other] = max(best[other] ?? 0, count)
            }
        }
        return best.values.reduce(0, +)
    }

    /// Whether to apply another Mac's latest snooze here: one not applied yet, still running,
    /// and fresh.
    /// - Parameter known: IDs of the snoozes this Mac already has, its own and others'.
    static func shouldApply(_ snooze: PeerSnooze?, known: Set<String>, ended: Set<String>, now: Date) -> Bool {
        guard let snooze else { return false }
        return !known.contains(snooze.id) && !ended.contains(snooze.id) && now < snooze.until
            && now.timeIntervalSince(snooze.at) < freshness
    }

    /// The snoozes to end here because another Mac ended them: ones this Mac has, that are
    /// still running and not ended here yet. Returns when each one runs until.
    /// - Parameter known: this Mac's snoozes, its own and others', by ID, with when each ends.
    static func snoozesToEnd(_ endedThere: [String], known: [String: Date], ended: Set<String>, now: Date) -> [String: Date] {
        var result: [String: Date] = [:]
        for id in endedThere where !ended.contains(id) {
            if let until = known[id], now < until { result[id] = until }
        }
        return result
    }

    /// Whether a block's snooze is the one that runs until `until`. The saved copy of the blocks
    /// keeps whole seconds, so the times may differ by less than a second.
    static func sameSnooze(_ blockUntil: Date?, _ until: Date) -> Bool {
        guard let blockUntil else { return false }
        return abs(blockUntil.timeIntervalSince(until)) < 1.5
    }
}
