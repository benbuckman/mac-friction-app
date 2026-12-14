import AppKit
import Combine
import Foundation

/// Runs the blocks: keeps Friction's own copy of them, dims during each one, handles snoozes,
/// undims, and "I did my workout", locks Settings around a block, logs every way around one,
/// and schedules the warnings. The rules are in DESIGN.md.
@MainActor
final class BlockEngine: ObservableObject {
    /// The ways out of a block, each of which asks for a reason.
    enum Escape {
        case snooze, undim, didIt

        var question: String {
            switch self {
            case .snooze: "Why snooze this block for 30 minutes?"
            case .undim: "Why end this block now? This uses the week's undim."
            case .didIt: "Which workout did you do?"
            }
        }

        var confirmLabel: String {
            switch self {
            case .snooze: "Snooze"
            case .undim: "Undim"
            case .didIt: "End the block"
            }
        }
    }

    /// When a block was already running, too late to start its fade on schedule, the dimming
    /// comes up over this many seconds instead of at once.
    static let lateFade: TimeInterval = 10

    @Published private(set) var blocks: [PlannedBlock] = []
    @Published private(set) var calendarUnavailable = false
    /// The escape being asked about on the card, if any.
    @Published var prompt: Escape?
    @Published var warningText: String {
        didSet {
            UserDefaults.standard.set(warningText, forKey: Key.warnings)
            scheduleWarnings()
        }
    }

    let log: EscapeLog
    /// The iCloud store shared with the user's other Macs, and with a companion app if there is one.
    let shared = SharedStore()
    /// Friction on the user's other Macs, over the local network, for Macs without iCloud.
    let peers: PeerLink
    private let reader: CalendarReader
    private let dimmer: Dimmer
    private let settings: DimSettings
    private let notifier = Notifier()
    private let snapshotURL: URL
    /// The clock and a timer that keeps counting through sleep, at the last tick. They move
    /// together unless someone changes the clock.
    private var clockBaseline = (wall: Date(), steady: BlockEngine.steadySeconds())
    private var cancellables: Set<AnyCancellable> = []

    private enum Key {
        static let warnings = "blocks.warnings"
        static let snapshotSource = "blocks.snapshotSource"
        static let lastSummary = "blocks.lastWeeklySummary"
    }

    /// Written every 15 seconds, and marked clean on a normal quit. An unmarked heartbeat at
    /// launch means Friction stopped some other way, such as a Force Quit or a crash.
    private struct Heartbeat: Codable {
        var beat: Date
        var clean: Bool
    }
    private let heartbeatURL: URL
    private var lastBeat = Date.distantPast

    init(reader: CalendarReader, dimmer: Dimmer, settings: DimSettings) {
        self.reader = reader
        self.dimmer = dimmer
        self.settings = settings
        peers = PeerLink(macID: shared.macID)
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Friction", isDirectory: true)
        log = EscapeLog(directory: directory)
        snapshotURL = directory.appendingPathComponent("blocks.json")
        heartbeatURL = directory.appendingPathComponent("heartbeat.json")
        warningText = UserDefaults.standard.string(forKey: Key.warnings) ?? WarningList.defaultText

        if let data = try? Data(contentsOf: snapshotURL),
           let saved = try? JSONDecoder.friction.decode([PlannedBlock].self, from: data) {
            blocks = saved
        }
        dimmer.engine = self

        // One escape budget across both Macs, through the shared store.
        // One escape budget across the Macs, through iCloud and the local network. A Mac
        // heard from both ways counts once.
        log.otherCounts = { [shared, peers] date in
            (PeerRules.othersTotal([shared.snoozesByMac(on: date), peers.snoozesByMac(on: date)], excluding: shared.macID),
             PeerRules.othersTotal([shared.undimsByMac(inWeekOf: date), peers.undimsByMac(inWeekOf: date)], excluding: shared.macID))
        }
        peers.currentState = { [weak self] in self?.peerState() ?? PeerState(mac: "", name: "", sentAt: Date(), snoozes: [:], undims: [:]) }
        peers.onSnooze = { [weak self] until, from in self?.applyPeerSnooze(until: until, from: from) }
        peers.onSnoozeEnded = { [weak self] until in self?.endPeerSnooze(until: until) }
        peers.$changes
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.tick() }
            .store(in: &cancellables)
        log.onSpend = { [weak self] in self?.publishCounts() }
        publishCounts()
        // When another device changes the store, such as a companion app marking today done, look again.
        shared.$changes
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.scheduleWarnings()
                self?.tick()
            }
            .store(in: &cancellables)

        // Reconcile whenever the reader has read the calendar again.
        reader.$generation
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reconcile() }
            .store(in: &cancellables)
        // The dim length changes when each block's dimming ends.
        reader.$dimLength.combineLatest(reader.$dimMinutes)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleWarnings() }
            .store(in: &cancellables)
        // Check every second whether a block should be dimming.
        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.tick() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.writeHeartbeat(clean: true)
                    // Handing over to the agent's copy isn't a way around a block.
                    guard !KeepRunning.handingOver, let title = self.lockingBlock?.title else { return }
                    self.log.add(.quitDuringBlock, block: title)
                }
            }
            .store(in: &cancellables)

        checkLastStop()
        reconcile()
        tick()
    }

    // MARK: What's happening now

    /// When `block` stops dimming, including a snooze that postpones it.
    func dimEnd(_ block: PlannedBlock) -> Date {
        Reconciler.dimEnd(of: block, base: { [reader] in reader.dimEnd(start: $0, end: $1) },
                          snoozePostpones: snoozePostpones)
    }

    /// A snooze postpones the dimming when each block dims for its first N minutes. With "the
    /// whole block", a snooze just pauses it within the block.
    private var snoozePostpones: Bool { reader.dimLength == .minutes }

    /// Blocks that should be dimming now: started, not past their dimming, not ended early, not
    /// snoozed, and not an exercise or meditation block on a day already marked done.
    func activeBlocks(at now: Date = Date()) -> [PlannedBlock] {
        blocks.filter { block in
            !block.ended && !dayAlreadyDone(block) && block.start <= now && now < dimEnd(block)
                && (block.snoozedUntil.map { now >= $0 } ?? true)
        }
    }

    /// An exercise or meditation block on a day that a companion app has marked done or skipped
    /// in the shared store. Blocks with only the marker always run. See DESIGN.md.
    func dayAlreadyDone(_ block: PlannedBlock) -> Bool {
        block.kind != nil && shared.dayIsSettled(block.start)
    }

    private func publishCounts() {
        shared.publish(snoozes: log.ownSnoozes(), undims: log.ownUndims(), at: Date())
        peers.broadcast()
    }

    /// What this Mac tells its other Macs: its own counts for the current budget day and week.
    private func peerState() -> PeerState {
        let now = Date()
        let day = SharedKeys.dateString(BudgetClock.dayStart(containing: now))
        let week = SharedKeys.dateString(BudgetClock.weekStart(containing: now))
        return PeerState(mac: shared.macID, name: peers.name, sentAt: now,
                         snoozes: [day: log.ownSnoozes(at: now)], undims: [week: log.ownUndims(at: now)])
    }

    /// Another Mac snoozed: snooze the blocks dimming here now, until the same time, without
    /// spending a snooze here.
    private func applyPeerSnooze(until: Date, from name: String) {
        let active = activeBlocks(at: Date())
        guard !active.isEmpty else { return }
        update(active) { $0.snoozedUntil = until }
        log.add(.snoozeFromOtherMac, block: active.map(\.title).joined(separator: ", "), detail: "From \(name)")
        prompt = nil
        dimmer.stop()
        save()
        scheduleWarnings()
        tick()
    }

    /// Another Mac ended a snooze early: end it here too, on the blocks it snoozed.
    private func endPeerSnooze(until: Date) {
        let now = Date()
        let snoozed = blocks.filter { !$0.ended && PeerRules.sameSnooze($0.snoozedUntil, until) && now < until }
        guard !snoozed.isEmpty else { return }
        update(snoozed) { $0.snoozedUntil = now }
        save()
        scheduleWarnings()
        tick()
    }

    /// A block within its cooling-off window: from 1 hour before it starts until its dimming
    /// ends. Settings are locked while one exists.
    var lockingBlock: PlannedBlock? {
        let now = Date()
        return blocks.filter { !$0.ended && !dayAlreadyDone($0) && now >= $0.start.addingTimeInterval(-Reconciler.lockWindow) && now < dimEnd($0) }
            .max { dimEnd($0) < dimEnd($1) }
    }

    /// When Settings unlock, or nil when they aren't locked.
    var lockedUntil: Date? { lockingBlock.map(dimEnd) }

    var activeTitle: String? { activeBlocks().map(\.title).first }

    var activeIsWorkout: Bool { activeBlocks().contains { $0.kind != nil } }

    /// A snoozed block that's still within its dimming time.
    var snoozedBlock: PlannedBlock? {
        let now = Date()
        return blocks.first { !$0.ended && ($0.snoozedUntil.map { now < $0 } ?? false) && now < dimEnd($0) }
    }

    var nextBlock: PlannedBlock? {
        let now = Date()
        return blocks.first { !$0.ended && !dayAlreadyDone($0) && $0.start > now }
    }

    // MARK: Escapes

    func ask(_ escape: Escape) {
        prompt = escape
        dimmer.focusCard()
    }

    func confirm(_ escape: Escape, reason: String) {
        let now = Date()
        let active = activeBlocks(at: now)
        guard !active.isEmpty else { prompt = nil; return }
        let titles = active.map(\.title).joined(separator: ", ")

        switch escape {
        case .snooze:
            guard log.snoozesLeft(at: now) > 0 else { prompt = nil; return }
            let until = now.addingTimeInterval(EscapeBudget.snoozeLength)
            update(active) { $0.snoozedUntil = until }
            log.add(.snooze, block: titles, reason: reason)
            peers.announceSnooze(until: until)
        case .undim:
            guard log.snoozesLeft(at: now) == 0, log.undimsLeft(at: now) > 0 else { prompt = nil; return }
            update(active) { $0.ended = true }
            log.add(.undim, block: titles, reason: reason)
        case .didIt:
            update(active) { $0.ended = true }
            log.add(.didIt, block: titles, reason: reason)
        }
        prompt = nil
        save()
        dimmer.stop()
        scheduleWarnings()
    }

    /// Ends a snooze early: the dimming fades back in now. The snooze stays spent, so snoozing
    /// briefly isn't free. With "the first N minutes", the dimming then runs its N minutes.
    func endSnooze() {
        let now = Date()
        let snoozed = blocks.filter { !$0.ended && ($0.snoozedUntil.map { now < $0 } ?? false) && now < dimEnd($0) }
        guard !snoozed.isEmpty else { return }
        update(snoozed) { $0.snoozedUntil = now }
        save()
        scheduleWarnings()
        peers.announceSnoozeEnded()
    }

    private func update(_ targets: [PlannedBlock], _ change: (inout PlannedBlock) -> Void) {
        let ids = Set(targets.map(\.id))
        for index in blocks.indices where ids.contains(blocks[index].id) { change(&blocks[index]) }
    }

    // MARK: Keeping the copy current

    private func reconcile() {
        guard reader.isReadable else {
            // Keep using Friction's own copy. Log it once, and only if a block is near.
            if !calendarUnavailable {
                calendarUnavailable = true
                let soon = Date().addingTimeInterval(24 * 3600)
                if blocks.contains(where: { !$0.ended && $0.start < soon }) { log.add(.calendarUnavailable) }
            }
            return
        }
        calendarUnavailable = false

        // Choosing another calendar or marker starts a fresh copy. Settings are locked near a
        // block, so this can't be used to dodge one.
        let source = "v2|\(reader.calendarIDs.sorted().joined(separator: ","))|\(reader.marker)"
        if UserDefaults.standard.string(forKey: Key.snapshotSource) != source, lockingBlock == nil {
            blocks = []
            UserDefaults.standard.set(source, forKey: Key.snapshotSource)
        }

        let result = Reconciler.reconcile(snapshot: blocks, calendar: reader.blocks, now: Date(),
                                          dimEnd: { [reader] in reader.dimEnd(start: $0, end: $1) },
                                          snoozesLeft: log.snoozesLeft(),
                                          snoozePostpones: snoozePostpones)
        let time: (Date) -> String = { $0.formatted(date: .abbreviated, time: .shortened) }
        for event in result.events {
            switch event {
            case let .lateMove(title, from, to):
                log.add(.lateMove, block: title, detail: "Moved from \(time(from)) to \(time(to))")
            case let .lateMoveRefused(title, to):
                log.add(.lateMoveRefused, block: title, detail: "Tried to move it to \(time(to))")
            case let .lateDelete(title):
                log.add(.lateDelete, block: title)
            }
        }
        if result.blocks != blocks {
            blocks = result.blocks
            save()
        }
        scheduleWarnings()
        tick()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder.friction.encode(blocks) { try? data.write(to: snapshotURL, options: .atomic) }
    }

    private func scheduleWarnings() {
        let minutes = WarningList.parse(warningText) ?? []
        notifier.scheduleWarnings(blocks: blocks.filter { !dayAlreadyDone($0) }, minutes: minutes, dimEnd: { [weak self] in self?.dimEnd($0) ?? $0.end })
    }

    // MARK: Every second

    /// Seconds on a clock that only moves forward, including while the Mac sleeps.
    private static func steadySeconds() -> TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }

    /// Logs a change to the system clock of more than a minute. macOS's own notice also fires
    /// for small adjustments, such as a sync with time servers, so it isn't used.
    private func checkClock(now: Date) {
        let steady = Self.steadySeconds()
        let jump = now.timeIntervalSince(clockBaseline.wall) - (steady - clockBaseline.steady)
        clockBaseline = (now, steady)
        guard abs(jump) > 60 else { return }
        let minutes = Int((abs(jump) / 60).rounded())
        log.add(.clockChanged, detail: "The clock jumped \(jump > 0 ? "forward" : "back") about \(minutes) minute\(minutes == 1 ? "" : "s")")
    }

    /// At launch: if the last run stopped without quitting, during a block or the hour before
    /// it, log it.
    private func checkLastStop() {
        defer { writeHeartbeat(clean: false) }
        guard let data = try? Data(contentsOf: heartbeatURL),
              let last = try? JSONDecoder.friction.decode(Heartbeat.self, from: data),
              !last.clean else { return }
        let near = blocks.first { block in
            last.beat >= block.start.addingTimeInterval(-Reconciler.lockWindow) && last.beat < dimEnd(block)
        }
        guard let near else { return }
        let time = last.beat.formatted(date: .omitted, time: .shortened)
        log.add(.stoppedUnexpectedly, block: near.title, detail: "Last seen running at \(time)")
    }

    private func writeHeartbeat(clean: Bool, now: Date = Date()) {
        lastBeat = now
        try? FileManager.default.createDirectory(at: heartbeatURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder.friction.encode(Heartbeat(beat: now, clean: clean)) {
            try? data.write(to: heartbeatURL, options: .atomic)
        }
    }

    private func tick() {
        let now = Date()
        checkClock(now: now)
        if now.timeIntervalSince(lastBeat) >= 15 { writeHeartbeat(clean: false, now: now) }
        let active = activeBlocks(at: now)

        if active.isEmpty {
            if dimmer.isOn, dimmer.mode == .block { dimmer.stop() }
            if prompt != nil { prompt = nil }
        } else {
            let end = active.map(dimEnd).max() ?? now
            if !dimmer.isOn || dimmer.mode != .block {
                // Follow the clock: the fade runs from the block's start, or the end of its
                // snooze. If that fade would be over already, come up quickly instead.
                let fadeStart = active.map { max($0.start, $0.snoozedUntil ?? $0.start) }.min() ?? now
                let fade = settings.fadeInSeconds
                if now.timeIntervalSince(fadeStart) < fade {
                    dimmer.startBlock(until: end, fadeStart: fadeStart, fadeDuration: fade)
                } else {
                    dimmer.startBlock(until: end, fadeStart: now, fadeDuration: Self.lateFade)
                }
            } else if dimmer.endsAt != end {
                dimmer.updateEnd(end)
            }
        }

        // Drop blocks whose dimming finished more than a day ago.
        let cutoff = now.addingTimeInterval(-24 * 3600)
        if blocks.contains(where: { dimEnd($0) < cutoff }) {
            blocks.removeAll { dimEnd($0) < cutoff }
            save()
        }

        postWeeklySummaryIfDue(now: now)
    }

    /// Once a week, after 4:00 a.m. Monday, a notification with last week's counts.
    private func postWeeklySummaryIfDue(now: Date) {
        let thisWeek = BudgetClock.weekStart(containing: now)
        let last = UserDefaults.standard.object(forKey: Key.lastSummary) as? Date
        guard last.map({ $0 < thisWeek }) ?? true else { return }
        UserDefaults.standard.set(thisWeek, forKey: Key.lastSummary)
        // The first run only records the week, with nothing to report yet.
        guard last != nil, let lastWeek = Calendar.current.date(byAdding: .day, value: -7, to: thisWeek) else { return }
        let counts = log.summary(weekStart: lastWeek)
        notifier.post(title: "Friction, last week",
                      body: "\(counts.snoozes) snoozes, \(counts.undims) undims, and \(counts.other) other ways around blocks. Open the log from Friction's menu for details.")
    }

    /// This week's counts, for the menu.
    var thisWeekSummary: String {
        let counts = log.summary(weekStart: BudgetClock.weekStart(containing: Date()))
        return "This week: \(counts.snoozes) snoozes, \(counts.undims) undims, \(counts.other) other"
    }
}
