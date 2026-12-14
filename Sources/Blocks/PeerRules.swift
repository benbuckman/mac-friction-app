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
}

/// A snooze one Mac spent, as told to the others.
struct PeerSnooze: Codable, Equatable {
    var id: String
    /// When it was spent.
    var at: Date
    var until: Date
    /// When it was ended early with "End snooze now", if it was.
    var endedAt: Date?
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

    enum SnoozeAction: Equatable {
        case none
        /// Snooze the blocks dimming now, until this time.
        case apply(until: Date)
        /// End the snoozes that run until this time.
        case end(until: Date)
    }

    /// What to do about another Mac's latest snooze.
    /// - Parameters:
    ///   - applied: IDs of snoozes from other Macs already applied here.
    ///   - ended: IDs of those whose early end was already applied here.
    static func action(for snooze: PeerSnooze?, applied: Set<String>, ended: Set<String>, now: Date) -> SnoozeAction {
        guard let snooze else { return .none }
        if snooze.endedAt != nil {
            return applied.contains(snooze.id) && !ended.contains(snooze.id) ? .end(until: snooze.until) : .none
        }
        guard !applied.contains(snooze.id), now < snooze.until,
              now.timeIntervalSince(snooze.at) < freshness else { return .none }
        return .apply(until: snooze.until)
    }
}
