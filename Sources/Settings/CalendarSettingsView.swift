import EventKit
import SwiftUI

/// The Calendar pane of Settings: which calendar holds the blocks, the marker that starts a
/// block's title, and the blocks found in the coming week.
struct CalendarSettingsView: View {
    @ObservedObject var reader: CalendarReader
    @ObservedObject var engine: BlockEngine

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            VStack(alignment: .leading, spacing: 14) {
                Text("Friction finds your blocks on the calendars you choose: events whose titles start with the marker.")
                    .font(.headline)
                LockBanner(engine: engine)

                if reader.hasAccess {
                    chooser.disabled(engine.lockedUntil != nil)
                    Divider()
                    blockList
                } else {
                    accessRequest
                }
            }
        }
        .padding(20)
        .frame(width: 600, height: 760, alignment: .topLeading)
    }

    private var accessRequest: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Friction needs permission to read your calendars. It only reads them.")
            if reader.access == .notDetermined {
                Button("Allow calendar access…") { reader.requestAccess() }
                    .buttonStyle(.borderedProminent)
            } else {
                Text("Access is off. Turn on Friction under Privacy & Security → Calendars, with Full Access.")
                    .foregroundStyle(.secondary)
                Button("Open Privacy & Security…") { reader.openPrivacySettings() }
            }
            Text("Calendars from a Google account appear once the account is added in System Settings → Internet Accounts, with Calendars turned on.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Calendars to follow on this Mac").font(.subheadline.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(groupedCalendars, id: \.account) { group in
                        Text(group.account).font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                        ForEach(group.calendars) { calendar in
                            Toggle(calendar.title, isOn: Binding(
                                get: { reader.calendarIDs.contains(calendar.id) },
                                set: { reader.setFollowing(calendar.id, $0) }))
                                .toggleStyle(.checkbox)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 130)

            HStack {
                Text("Marker")
                TextField("🛑", text: $reader.marker)
                    .frame(width: 120)
                Text("An emoji or a word. A block's title starts with it, as in “\(example)”.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Every event that starts with the marker counts, including invitations from others. All-day, canceled, and declined events don't count.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .firstTextBaseline) {
                Picker("Dim for", selection: $reader.dimLength) {
                    Text("The whole block").tag(DimLength.wholeBlock)
                    Text("The first").tag(DimLength.minutes)
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .fixedSize()
                Stepper(value: $reader.dimMinutes, in: 1...240) {
                    Text("\(reader.dimMinutes) min").monospacedDigit()
                }
                .disabled(reader.dimLength != .minutes)
            }
            Text(reader.dimLength == .minutes
                 ? "Each block dims for \(reader.dimMinutes) minutes from its start, or until the event ends if that's sooner."
                 : "Each block dims from its start to its end.")
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Text("Warn before a block, minutes")
                TextField(WarningList.defaultText, text: $engine.warningText)
                    .frame(width: 140)
            }
            if WarningList.parse(engine.warningText) == nil {
                Text("Use whole minutes separated by commas, such as \(WarningList.defaultText). Until then, no warnings are sent.")
                    .font(.caption).foregroundStyle(.red)
            } else {
                Text("A notification before each block, at each of these times. Leave it empty for no warnings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var blockList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Blocks in the next 7 days").font(.headline)
            if reader.calendarIDs.isEmpty {
                Text("Choose at least one calendar to see its blocks.").foregroundStyle(.secondary)
            } else if engine.blocks.isEmpty {
                Text("None found. Add an event whose title starts with “\(reader.marker)”.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(engine.blocks) { block in
                            HStack(alignment: .firstTextBaseline) {
                                Text(when(block)).monospacedDigit().frame(width: 250, alignment: .leading)
                                Text(block.title).lineLimit(1)
                                Spacer()
                                if let note = note(block) {
                                    Text(note).font(.caption.bold()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                if let read = reader.lastRead {
                    Text("Read at \(read.formatted(date: .omitted, time: .shortened)). Friction reads again when the Mac's calendar changes, every 5 minutes, and on wake.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Refresh") { reader.refreshNow() }
            }
        }
    }

    private var example: String { "\(reader.marker.isEmpty ? "🛑" : reader.marker) 🏃 Run" }

    private var groupedCalendars: [(account: String, calendars: [CalendarChoice])] {
        Dictionary(grouping: reader.calendars, by: \.account)
            .map { ($0.key, $0.value) }
            .sorted { $0.account < $1.account }
    }

    private func note(_ block: PlannedBlock) -> String? {
        let now = Date()
        if block.ended { return "ended" }
        if engine.dayAlreadyDone(block) { return "skipped: day done" }
        if let until = block.snoozedUntil, now < until { return "snoozed" }
        if block.orphaned { return "kept: deleted late" }
        if block.start <= now && now < engine.dimEnd(block) { return "now" }
        return nil
    }

    private func when(_ block: PlannedBlock) -> String {
        let day = block.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let from = block.start.formatted(date: .omitted, time: .shortened)
        let to = engine.dimEnd(block).formatted(date: .omitted, time: .shortened)
        return "\(day), dims \(from)–\(to)"
    }
}
