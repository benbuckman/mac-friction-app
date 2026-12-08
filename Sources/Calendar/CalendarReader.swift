import AppKit
import Combine
import EventKit

/// One block found on the calendar.
struct Block: Identifiable, Equatable {
    /// The event's ID from its calendar server, which stays the same when the event is moved, so
    /// Friction can tell a move from a deletion. It's also the same for one event that appears
    /// on two calendars, such as an invitation, so that event counts once. An occurrence of a
    /// repeating event adds its original date, which stays the same when that occurrence moves.
    var id: String
    var title: String
    var kind: BlockKind?
    var start: Date
    var end: Date
    /// When the event was last changed, if the calendar says.
    var lastModified: Date?

    func isInProgress(at now: Date = Date()) -> Bool { start <= now && now < end }

    /// Blocks from several calendars, with duplicates removed and in start order. Two blocks
    /// are the same when they share an ID, or share a title, a start, and an end, such as an
    /// event copied onto a second calendar.
    static func deduplicated(_ blocks: [Block]) -> [Block] {
        var ids = Set<String>()
        var slots = Set<String>()
        var result: [Block] = []
        for block in blocks.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            let slot = "\(block.title)|\(block.start.timeIntervalSince1970)|\(block.end.timeIntervalSince1970)"
            guard !ids.contains(block.id), !slots.contains(slot) else { continue }
            ids.insert(block.id)
            slots.insert(slot)
            result.append(block)
        }
        return result
    }
}

/// How long a block dims. The event's length isn't binding: a block is a planned time, and
/// Friction may dim for only its first few minutes, enough to get you off the computer.
enum DimLength: String, CaseIterable, Identifiable {
    /// From the event's start to its end.
    case wholeBlock
    /// From the event's start, for a set number of minutes, or to the event's end if that's sooner.
    case minutes

    var id: String { rawValue }
}

/// A calendar the Mac knows about, for the picker.
struct CalendarChoice: Identifiable, Hashable {
    var id: String
    var title: String
    /// The account it belongs to, such as a Google account or "On My Mac".
    var account: String
}

/// Reads the chosen calendars through EventKit and finds the marked blocks in the coming week.
/// It only reads. It never changes the calendar.
@MainActor
final class CalendarReader: ObservableObject {
    /// How far ahead to look. A block that started up to 12 hours ago is included too, so a
    /// block in progress is found.
    static let lookAhead: TimeInterval = 7 * 24 * 3600
    static let lookBehind: TimeInterval = 12 * 3600

    @Published private(set) var access: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var calendars: [CalendarChoice] = []
    @Published private(set) var blocks: [Block] = []
    @Published private(set) var lastRead: Date?

    /// Bumped after every read, successful or not, so the block engine looks again.
    @Published private(set) var generation = 0

    /// The calendars Friction follows. Each Mac chooses its own, so one Mac can follow a
    /// calendar the others don't, and a block there dims only that Mac.
    @Published var calendarIDs: Set<String> {
        didSet { UserDefaults.standard.set(calendarIDs.sorted(), forKey: Key.calendarIDs); refresh() }
    }

    func setFollowing(_ id: String, _ on: Bool) {
        if on { calendarIDs.insert(id) } else { calendarIDs.remove(id) }
    }
    @Published var marker: String {
        didSet { UserDefaults.standard.set(marker, forKey: Key.marker); refresh() }
    }
    @Published var dimLength: DimLength {
        didSet { UserDefaults.standard.set(dimLength.rawValue, forKey: Key.dimLength) }
    }
    /// Used when `dimLength` is `.minutes`. Whole minutes, at least 1.
    @Published var dimMinutes: Int {
        didSet { UserDefaults.standard.set(dimMinutes, forKey: Key.dimMinutes) }
    }

    /// When the dimming for `block` ends, under the current setting. With `.minutes`, it's N
    /// minutes after the start or the event's end, whichever comes first.
    func dimEnd(for block: Block) -> Date { dimEnd(start: block.start, end: block.end) }

    func dimEnd(start: Date, end: Date) -> Date {
        switch dimLength {
        case .wholeBlock: end
        case .minutes: min(end, start.addingTimeInterval(TimeInterval(max(dimMinutes, 1)) * 60))
        }
    }

    /// Whether every chosen calendar can be read now. If one is missing, Friction keeps its own
    /// copy of the blocks rather than treating that calendar's blocks as deleted.
    var isReadable: Bool {
        hasAccess && !calendarIDs.isEmpty && calendarIDs.allSatisfy { store.calendar(withIdentifier: $0) != nil }
    }

    var hasAccess: Bool { access == .fullAccess }
    var nextBlock: Block? {
        let now = Date()
        return blocks.first { $0.end > now }
    }

    private let store = EKEventStore()
    private var cancellables: Set<AnyCancellable> = []

    private enum Key {
        static let calendarID = "calendar.id"
        static let calendarIDs = "calendar.ids"
        static let marker = "calendar.marker"
        static let dimLength = "calendar.dimLength"
        static let dimMinutes = "calendar.dimMinutes"
    }

    init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Key.calendarIDs) {
            calendarIDs = Set(saved)
        } else if let old = UserDefaults.standard.string(forKey: Key.calendarID) {
            // From when Friction followed one calendar.
            calendarIDs = [old]
        } else {
            calendarIDs = []
        }
        marker = UserDefaults.standard.string(forKey: Key.marker) ?? BlockMatcher.defaultMarker
        dimLength = UserDefaults.standard.string(forKey: Key.dimLength).flatMap(DimLength.init(rawValue:)) ?? .minutes
        let minutes = UserDefaults.standard.integer(forKey: Key.dimMinutes)
        dimMinutes = minutes > 0 ? minutes : 5

        // EventKit posts this when any calendar changes, including after a sync from Google.
        NotificationCenter.default.publisher(for: .EKEventStoreChanged, object: store)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        // Read again after the Mac wakes, since the calendar may have changed while it slept.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        // And every few minutes, so "next block" stays current and past blocks drop off.
        Timer.publish(every: 300, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        refresh()
    }

    /// Asks macOS for calendar access. macOS shows its prompt only the first time. After a
    /// refusal, access can only be turned on in System Settings.
    func requestAccess() {
        Task {
            _ = try? await store.requestFullAccessToEvents()
            store.reset()
            refresh()
        }
    }

    /// Asks the Mac to fetch from the calendar's account now, if its copy is out of date, then
    /// reads again. For the Refresh button. Apple doesn't say exactly when it counts as out of
    /// date, so it may not always fetch.
    func refreshNow() {
        store.refreshSourcesIfNecessary()
        refresh()
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func refresh() {
        defer { generation += 1 }
        access = EKEventStore.authorizationStatus(for: .event)
        guard hasAccess else {
            calendars = []
            blocks = []
            return
        }

        calendars = store.calendars(for: .event)
            .map { CalendarChoice(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "Other") }
            .sorted { ($0.account, $0.title) < ($1.account, $1.title) }

        let chosen = calendarIDs.compactMap { store.calendar(withIdentifier: $0) }
        guard !chosen.isEmpty, chosen.count == calendarIDs.count else {
            blocks = []
            return
        }

        let now = Date()
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-Self.lookBehind),
                                                 end: now.addingTimeInterval(Self.lookAhead),
                                                 calendars: chosen)
        blocks = Block.deduplicated(store.events(matching: predicate)
            .compactMap(block(from:))
            .filter { $0.end > now })
        lastRead = now
    }

    /// Turns an event into a block, or nil when it isn't one. See DESIGN.md.
    private func block(from event: EKEvent) -> Block? {
        guard !event.isAllDay,
              event.status != .canceled,
              let match = BlockMatcher.match(title: event.title ?? "", marker: marker)
        else { return nil }

        // Every marked event counts, whoever organized it. An earlier rule counted only events
        // the user organized, but macOS judges that by the account a calendar syncs through, so
        // the user's own events could fail it on a Mac that reaches the calendar through another
        // account.
        //
        // A declined event doesn't count. This is best effort, for the same reason: it
        // recognizes a decline only by the account the calendar syncs through.
        if event.attendees?.first(where: { $0.isCurrentUser })?.participantStatus == .declined { return nil }

        let repeats = event.hasRecurrenceRules || event.isDetached
        // The server's ID is shared by copies of one event on several calendars. A calendar kept
        // only on this Mac may not have one, so fall back to the local ID.
        let external = event.calendarItemExternalIdentifier ?? ""
        let base = external.isEmpty ? event.calendarItemIdentifier : external
        let id = repeats ? "\(base)@\(event.occurrenceDate.timeIntervalSince1970)" : base
        return Block(id: id, title: event.title ?? "", kind: match.kind, start: event.startDate, end: event.endDate,
                     lastModified: event.lastModifiedDate)
    }
}
