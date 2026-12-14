import AppKit
import SwiftUI

/// Friction: dims the screen during scheduled blocks, to make the computer hard to keep using.
/// It reads blocks from a calendar and dims during them, with the cooling-off rule, snoozes and
/// undims, warnings, a settings lock, a log, a relaunch agent, and an updater. See DESIGN.md.
@main
enum Main {
    static func main() {
        // When the unit tests launch Friction as their host, start an empty app instead. A full
        // Friction would run the block engine against the real files: it could dim the screen,
        // write to the log, and replace the running copy's scheduled warnings.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            TestHostApp.main()
        } else {
            FrictionApp.main()
        }
    }
}

/// The empty app the unit tests run in.
struct TestHostApp: App {
    var body: some Scene { Settings { EmptyView() } }
}

struct FrictionApp: App {
    @StateObject private var settings: DimSettings
    @StateObject private var dimmer: Dimmer
    @StateObject private var reader: CalendarReader
    @StateObject private var engine: BlockEngine
    @StateObject private var keepRunning: KeepRunning
    @StateObject private var updater: Updater

    init() {
        // Before anything else, so only one copy of Friction dims.
        KeepRunning.claimSingleInstance()
        let settings = DimSettings()
        let dimmer = Dimmer(settings: settings)
        let reader = CalendarReader()
        _settings = StateObject(wrappedValue: settings)
        _dimmer = StateObject(wrappedValue: dimmer)
        _reader = StateObject(wrappedValue: reader)
        let engine = BlockEngine(reader: reader, dimmer: dimmer, settings: settings)
        _engine = StateObject(wrappedValue: engine)
        _keepRunning = StateObject(wrappedValue: KeepRunning(log: engine.log))
        let updater = Updater(log: engine.log)
        _updater = StateObject(wrappedValue: updater)
        URLCommands.shared.updater = updater
        URLCommands.shared.install()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(dimmer: dimmer, reader: reader, engine: engine, keepRunning: keepRunning, updater: updater)
        } label: {
            MenuBarIcon(isDimming: dimmer.isOn)
        }

        Settings {
            TabView {
                GeneralSettingsView(keepRunning: keepRunning, engine: engine, updater: updater)
                    .tabItem { Label("General", systemImage: "gearshape") }
                DimmingSettingsView(settings: settings, dimmer: dimmer, engine: engine)
                    .tabItem { Label("Dimming", systemImage: "circle.lefthalf.filled") }
                CalendarSettingsView(reader: reader, engine: engine)
                    .tabItem { Label("Calendar", systemImage: "calendar") }
            }
        }
    }
}

/// The menu-bar icon. It's on screen from launch, so it's where Friction reopens Settings after
/// turning "Keep Friction running" on or off restarted it.
private struct MenuBarIcon: View {
    let isDimming: Bool
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Image(systemName: isDimming ? "circle.lefthalf.filled" : "circle.dotted")
            .onAppear {
                KeepRunning.reopenSettingsIfAsked { openSettings() }
            }
    }
}

private struct MenuContent: View {
    @ObservedObject var dimmer: Dimmer
    @ObservedObject var reader: CalendarReader
    @ObservedObject var engine: BlockEngine
    @ObservedObject var keepRunning: KeepRunning
    @ObservedObject var updater: Updater
    @Environment(\.openSettings) private var openSettings

    /// The choices under "Dim for", like Amphetamine's durations in reverse.
    private static let durations: [(String, TimeInterval)] = [
        ("15 minutes", 15 * 60), ("30 minutes", 30 * 60), ("1 hour", 60 * 60), ("2 hours", 2 * 60 * 60),
    ]

    var body: some View {
        if dimmer.isOn {
            Text(statusText)
            if dimmer.mode == .manual {
                if dimmer.fade != nil {
                    Button("Dim now") { dimmer.dimNow() }
                }
                Button("Stop dimming") { dimmer.stop() }
            }
        } else if let snoozed = engine.snoozedBlock, let until = snoozed.snoozedUntil {
            Text("Snoozed until \(until.formatted(date: .omitted, time: .shortened)): \(snoozed.title)")
            Button("End snooze now") { engine.endSnooze() }
        }
        if engine.calendarUnavailable {
            Text("Calendar unavailable. Using Friction's own copy")
        }
        Text(nextBlockText)
        Menu(dimmer.isOn ? "Dim instead for" : "Dim for") {
            ForEach(Self.durations, id: \.0) { name, seconds in
                Button(name) { dimmer.start(for: seconds, fadeIn: true) }
            }
            Divider()
            Button("Until stopped") { dimmer.start(fadeIn: true) }
        }
        .disabled(dimmer.mode == .block)
        Divider()
        Text(engine.thisWeekSummary)
        Button("Show log…") { engine.log.openAsText() }
        Divider()
        if let build = updater.availableBuild {
            Text("Update available: build \(build). See Settings")
        }
        Button("About Friction") { AboutPanel.show() }
        Button("Settings…") {
            // A menu-bar app isn't frontmost, so bring it forward or the window opens behind others.
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }
        .keyboardShortcut(",")
        Divider()
        Button(keepRunning.isOn ? "Quit Friction (it restarts)" : "Quit Friction") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var nextBlockText: String {
        guard reader.hasAccess else { return "Calendar: no access yet. See Settings" }
        guard !reader.calendarIDs.isEmpty else { return "Calendar: none chosen. See Settings" }
        guard let block = engine.nextBlock else { return "No more blocks in the next 7 days" }
        let start = block.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        return "Next block \(start): \(block.title)"
    }

    private var statusText: String {
        if dimmer.mode == .block, let title = engine.activeTitle, let end = dimmer.endsAt {
            return "Block: \(title), dimmed until \(end.formatted(date: .omitted, time: .shortened))"
        }
        if let full = dimmer.fadeEndsAt {
            return "Fading in, full at \(full.formatted(date: .omitted, time: .shortened))"
        }
        guard let end = dimmer.endsAt else { return "Dimming until stopped" }
        return "Dimming until \(end.formatted(date: .omitted, time: .shortened))"
    }
}

