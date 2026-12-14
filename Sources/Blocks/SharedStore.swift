import Combine
import Foundation
import Security

/// The keys in Friction's shared iCloud key-value store. See "The shared store" in DESIGN.md.
/// Pure, so it's tested without iCloud.
enum SharedKeys {
    /// A local date as `yyyy-MM-dd`.
    static func dateString(_ date: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Snoozes this Mac spent in the budget day that starts on `day`, named by that day's date.
    static func snoozes(day: String, mac: String) -> String { "friction.snoozes.\(day).\(mac)" }
    /// Undims this Mac spent in the budget week that starts on `week`, named by its Monday.
    static func undims(week: String, mac: String) -> String { "friction.undims.\(week).\(mac)" }
    /// A calendar day's status, for a companion app that tracks the habit the blocks serve: a
    /// dictionary with `done` and `skipped` (Bools) and `writtenAt` (seconds since 1970). Friction
    /// only reads it.
    static func dayStatus(day: String) -> String { "day-status.\(day)" }

    /// The total under `prefix` from every Mac except `mac`.
    static func othersTotal(prefix: String, excluding mac: String, in values: [String: Any]) -> Int {
        values.reduce(0) { total, item in
            guard item.key.hasPrefix(prefix), item.key != prefix + mac, let n = item.value as? Int else { return total }
            return total + n
        }
    }

    /// The counts under `prefix`, by the Mac ID that ends each key.
    static func byMac(prefix: String, in values: [String: Any]) -> [String: Int] {
        var result: [String: Int] = [:]
        for (key, value) in values where key.hasPrefix(prefix) {
            guard let n = value as? Int else { continue }
            result[String(key.dropFirst(prefix.count))] = n
        }
        return result
    }

    /// Whether a stored day status says done or skipped.
    static func dayIsSettled(_ value: Any?) -> Bool {
        guard let dict = value as? [String: Any] else { return false }
        return (dict["done"] as? Bool ?? false) || (dict["skipped"] as? Bool ?? false)
    }

    /// Friction's keys older than `days` days before `now`, to delete. A companion app prunes its own.
    static func stale(_ keys: [String], now: Date, days: Int = 40, calendar: Calendar = .current) -> [String] {
        guard let cutoff = calendar.date(byAdding: .day, value: -days, to: now) else { return [] }
        let cutoffString = dateString(cutoff, calendar: calendar)
        return keys.filter { key in
            let parts = key.split(separator: ".")
            guard parts.count == 4, parts[0] == "friction" else { return false }
            return String(parts[2]) < cutoffString
        }
    }
}

/// The shared iCloud key-value store: Friction's escape counts from each Mac, and a companion
/// app's day status. Changes from other devices usually arrive within seconds to a minute.
@MainActor
final class SharedStore: ObservableObject {
    /// Bumped when another device changes the store, so views and the engine look again.
    @Published private(set) var changes = 0

    /// Whether this build may use the store. A build without the entitlement, such as one for
    /// a Mac where iCloud key-value syncing is turned off, keeps its budget on that Mac.
    static let isAvailable: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.developer.ubiquity-kvstore-identifier" as CFString, nil) != nil
    }()

    private let store: NSUbiquitousKeyValueStore? = SharedStore.isAvailable ? .default : nil
    /// A short ID for this Mac, kept locally, so each Mac writes its own counts.
    let macID: String
    private var cancellables: Set<AnyCancellable> = []

    init() {
        if let saved = UserDefaults.standard.string(forKey: "shared.macID") {
            macID = saved
        } else {
            macID = String(UUID().uuidString.prefix(8))
            UserDefaults.standard.set(macID, forKey: "shared.macID")
        }
        guard let store else { return }
        NotificationCenter.default.publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.changes += 1 }
            .store(in: &cancellables)
        store.synchronize()
        prune()
    }

    /// Snoozes each Mac spent in the budget day containing `date`, by Mac ID, this one included.
    func snoozesByMac(on date: Date) -> [String: Int] {
        guard let store else { return [:] }
        let day = SharedKeys.dateString(BudgetClock.dayStart(containing: date))
        return SharedKeys.byMac(prefix: SharedKeys.snoozes(day: day, mac: ""), in: store.dictionaryRepresentation)
    }

    /// Undims each Mac spent in the budget week containing `date`, by Mac ID, this one included.
    func undimsByMac(inWeekOf date: Date) -> [String: Int] {
        guard let store else { return [:] }
        let week = SharedKeys.dateString(BudgetClock.weekStart(containing: date))
        return SharedKeys.byMac(prefix: SharedKeys.undims(week: week, mac: ""), in: store.dictionaryRepresentation)
    }

    /// Writes this Mac's counts for the day and week containing `date`.
    func publish(snoozes: Int, undims: Int, at date: Date) {
        guard let store else { return }
        let day = SharedKeys.dateString(BudgetClock.dayStart(containing: date))
        let week = SharedKeys.dateString(BudgetClock.weekStart(containing: date))
        store.set(snoozes, forKey: SharedKeys.snoozes(day: day, mac: macID))
        store.set(undims, forKey: SharedKeys.undims(week: week, mac: macID))
        store.synchronize()
    }

    /// Whether a companion app has marked the calendar day containing `date` done or skipped.
    func dayIsSettled(_ date: Date) -> Bool {
        guard let store else { return false }
        return SharedKeys.dayIsSettled(store.object(forKey: SharedKeys.dayStatus(day: SharedKeys.dateString(date))))
    }

    private func prune() {
        guard let store else { return }
        let stale = SharedKeys.stale(Array(store.dictionaryRepresentation.keys), now: Date())
        for key in stale { store.removeObject(forKey: key) }
        if !stale.isEmpty { store.synchronize() }
    }
}
