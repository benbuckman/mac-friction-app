import Foundation
import UserNotifications

/// The warnings before a block, as minutes, such as "15, 10, 5, 1".
enum WarningList {
    static let defaultText = "15, 10, 5, 1"

    /// Parses a comma-separated list of whole minutes, from 1 to 1,440. Spaces and order don't
    /// matter, and repeats count once. An empty list is valid and means no warnings. Returns nil
    /// when any item isn't a whole number in range.
    static func parse(_ text: String) -> [Int]? {
        let items = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var minutes = Set<Int>()
        for item in items {
            guard let n = Int(item), (1...1440).contains(n) else { return nil }
            minutes.insert(n)
        }
        return minutes.sorted(by: >)
    }
}

/// Posts Friction's notifications: the warnings before each block, and the weekly summary.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private var lastSignature = ""

    override init() {
        super.init()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Replaces every pending warning with one for each block and each warning time still
    /// ahead, for blocks in the next 24 hours. Missed warnings aren't sent late.
    func scheduleWarnings(blocks: [PlannedBlock], minutes: [Int], dimEnd: (PlannedBlock) -> Date, now: Date = Date()) {
        let horizon = now.addingTimeInterval(24 * 3600)
        var requests: [UNNotificationRequest] = []
        let time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }

        for block in blocks where !block.ended && block.start > now && block.start < horizon {
            for minute in minutes {
                let fire = block.start.addingTimeInterval(-TimeInterval(minute) * 60)
                guard fire > now else { continue }
                let content = UNMutableNotificationContent()
                content.title = "\(block.title) in \(minute) minute\(minute == 1 ? "" : "s")"
                content.body = "The screen dims \(time(block.start)) to \(time(dimEnd(block)))."
                content.sound = .default
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                requests.append(UNNotificationRequest(identifier: "warn.\(block.id).\(minute)", content: content, trigger: trigger))
            }
        }

        let signature = requests.map { "\($0.identifier)|\($0.content.title)|\($0.content.body)" }.joined(separator: ";")
        guard signature != lastSignature else { return }
        lastSignature = signature
        center.removeAllPendingNotificationRequests()
        for request in requests { center.add(request) }
    }

    func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        center.add(UNNotificationRequest(identifier: "now.\(UUID().uuidString)", content: content, trigger: nil))
    }

    /// Show notifications even while Friction's Settings window is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
