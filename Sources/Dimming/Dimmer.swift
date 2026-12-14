import AppKit
import Combine
import SwiftUI

/// Puts the dimming on the screen and takes it off. While it's on, it follows `DimSettings` live.
///
/// - The color curve scales each display's output. macOS resets it when the app quits.
/// - The blur and dark layers are click-through windows over every screen, the dark one above the
///   blur. They're always hidden from capture, so screenshots and screen shares show the screen
///   normally. That was checked with `screencapture` on 2026-11-27. A real screen share isn't
///   checked yet.
@MainActor
final class Dimmer: ObservableObject {
    /// Who started the dimming: the user from the menu, which can be stopped freely, or a block on the
    /// calendar, which only the escape budget can end early.
    enum Mode { case manual, block }

    @Published private(set) var isOn = false
    @Published private(set) var mode: Mode = .manual
    /// Set by the block engine, so the card can offer snoozes and undims.
    weak var engine: BlockEngine?
    /// When the current dimming ends by itself, or nil when it lasts until stopped.
    @Published private(set) var endsAt: Date?
    /// While fading in: when the fade started and how long it lasts. Nil when not fading.
    @Published private(set) var fade: (start: Date, duration: TimeInterval)?

    let settings: DimSettings
    private var endTimer: Timer?
    private var fadeTimer: Timer?
    private var blurWindows: [NSWindow] = []
    private var darkWindows: [NSWindow] = []
    private var darkTints: [NSView] = []
    private var curveApplied = false
    private var stopPanel: NSPanel?
    private var cancellables: Set<AnyCancellable> = []

    init(settings: DimSettings) {
        self.settings = settings
        // objectWillChange fires before the new value is stored, so apply on the next turn.
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let self, self.isOn else { return }
                self.apply()
            }
            .store(in: &cancellables)
        // Follow screens being plugged in, unplugged, or rearranged.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self, self.isOn else { return }
                self.rebuild()
            }
            .store(in: &cancellables)
        // Undo the dimming when the app quits.
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
            .store(in: &cancellables)
        // Undo anything a previous run left behind.
        CGDisplayRestoreColorSyncSettings()
    }

    func toggle() { isOn ? stop() : start() }

    /// How far the fade-in has got at `now`, from 0 to 1. 1 when not fading.
    func fadeProgress(at now: Date = Date()) -> Double {
        guard let fade, fade.duration > 0 else { return 1 }
        return min(max(now.timeIntervalSince(fade.start) / fade.duration, 0), 1)
    }

    /// When the fade-in reaches full strength, or nil when not fading.
    var fadeEndsAt: Date? { fade.map { $0.start.addingTimeInterval($0.duration) } }

    /// Dims now, from the menu. With a duration, the dimming ends by itself after it. Without
    /// one, it lasts until stopped. With `fadeIn`, it grows from nothing to full over the fade
    /// time in Settings. Starting again while on replaces the end time.
    func start(for duration: TimeInterval? = nil, fadeIn: Bool = false) {
        let fade = fadeIn && !isOn ? (Date(), settings.fadeInSeconds) : nil
        begin(endsAt: duration.map { Date().addingTimeInterval($0) }, fade: fade, mode: .manual)
    }

    /// Dims for a block, until `end`. The fade follows the clock from `fadeStart`, so dimming
    /// that starts late begins partway through the fade instead of earning extra time.
    func startBlock(until end: Date, fadeStart: Date, fadeDuration: TimeInterval) {
        begin(endsAt: end, fade: (fadeStart, fadeDuration), mode: .block)
    }

    /// Moves the end of the current dimming, such as when overlapping blocks merge.
    func updateEnd(_ end: Date) { setEnd(end) }

    private func begin(endsAt end: Date?, fade newFade: (start: Date, duration: TimeInterval)?, mode newMode: Mode) {
        fadeTimer?.invalidate()
        fadeTimer = nil
        fade = nil
        if let newFade, newFade.duration > 0, Date() < newFade.start.addingTimeInterval(newFade.duration) {
            fade = newFade
            // Twenty steps a second is smooth enough to look continuous.
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.fadeStep() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fadeTimer = timer
        }
        if mode != newMode, let panel = stopPanel {
            panel.orderOut(nil)
            stopPanel = nil
        }
        mode = newMode
        setEnd(end)
        isOn = true
        apply()
    }

    private func setEnd(_ end: Date?) {
        endTimer?.invalidate()
        endTimer = nil
        endsAt = end
        if let end {
            // A timer fires late if the Mac sleeps past it, which then ends the dimming on wake.
            let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
            RunLoop.main.add(timer, forMode: .common)
            endTimer = timer
        }
    }

    private func fadeStep() {
        apply()
        if fadeProgress() >= 1 {
            fadeTimer?.invalidate()
            fadeTimer = nil
            fade = nil
        }
    }

    /// Skips the rest of the fade-in: the dimming goes to full strength now.
    func dimNow() {
        guard fade != nil else { return }
        fadeTimer?.invalidate()
        fadeTimer = nil
        fade = nil
        apply()
    }

    func stop() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        fade = nil
        endTimer?.invalidate()
        endTimer = nil
        endsAt = nil
        isOn = false
        mode = .manual
        if curveApplied {
            CGDisplayRestoreColorSyncSettings()
            curveApplied = false
        }
        close(&blurWindows)
        close(&darkWindows)
        darkTints = []
        stopPanel?.orderOut(nil)
        stopPanel = nil
    }

    private func rebuild() {
        close(&blurWindows)
        close(&darkWindows)
        darkTints = []
        apply()
    }

    /// Makes the screen match the settings.
    private func apply() {
        guard isOn else { return }
        let progress = fadeProgress()

        if settings.curveOn {
            let level = Float(1 - (1 - DimSettings.curveLevel(settings.curveAmount)) * progress)
            for display in onlineDisplays() {
                CGSetDisplayTransferByFormula(display, 0, level, 1, 0, level, 1, 0, level, 1)
            }
            curveApplied = true
        } else if curveApplied {
            CGDisplayRestoreColorSyncSettings()
            curveApplied = false
        }

        if settings.blurOn {
            if blurWindows.isEmpty {
                blurWindows = NSScreen.screens.map { screen in
                    let effect = NSVisualEffectView()
                    effect.material = .fullScreenUI
                    effect.blendingMode = .behindWindow
                    effect.state = .active
                    return makeOverlay(screen: screen, content: effect)
                }
            }
            // A partly see-through blur mixes with the sharp screen, so it looks less blurry.
            for window in blurWindows { window.alphaValue = settings.blurAmount * progress }
        } else {
            close(&blurWindows)
        }

        if settings.darkOn {
            if darkWindows.isEmpty {
                darkTints = []
                darkWindows = NSScreen.screens.map { screen in
                    let tint = NSView()
                    tint.wantsLayer = true
                    darkTints.append(tint)
                    return makeOverlay(screen: screen, content: tint)
                }
            }
            let color = NSColor.black.withAlphaComponent(DimSettings.darkAlpha(settings.darkAmount) * progress).cgColor
            for tint in darkTints { tint.layer?.backgroundColor = color }
        } else {
            close(&darkWindows)
            darkTints = []
        }

        // Keep the dark layer above the blur, and the Stop button above both.
        for window in darkWindows { window.orderFrontRegardless() }
        if stopPanel == nil { stopPanel = makeStopPanel() }
        stopPanel?.orderFrontRegardless()
    }

    private func makeOverlay(screen: NSScreen, content: NSView) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.sharingType = .none
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.orderFrontRegardless()
        return window
    }

    private func close(_ windows: inout [NSWindow]) {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
    }

    private func onlineDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    /// A status card above the overlays, at the top center of the main screen. Hidden from
    /// capture, like the overlays. It sizes itself to its content.
    private func makeStopPanel() -> NSPanel? {
        guard NSScreen.main != nil else { return nil }
        let panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 120),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.sharingType = .none
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: StatusCard(dimmer: self))
        place(panel, size: panel.frame.size)
        return panel
    }

    /// Called by the card when its content changes size. Keeps the card's top edge in place.
    fileprivate func cardSizeChanged(_ size: CGSize) {
        guard let panel = stopPanel, size.width > 0, size.height > 0 else { return }
        place(panel, size: size)
    }

    private func place(_ panel: NSPanel, size: CGSize) {
        guard let screen = NSScreen.main else { return }
        let origin = NSPoint(x: screen.visibleFrame.midX - size.width / 2,
                             y: screen.visibleFrame.maxY - size.height - 20)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// Brings the card forward to type in, for a reason prompt.
    func focusCard() {
        NSApp.activate(ignoringOtherApps: true)
        stopPanel?.makeKeyAndOrderFront(nil)
    }
}

/// A borderless panel can't become key by default. Allowing it lets its buttons respond to the
/// first click, and its text field take typing.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct CardSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

/// Says what the dimming is doing: fading in, with a progress bar, or on until a time. For a
/// dim from the menu, a Stop button. For a block, the escape budget.
private struct StatusCard: View {
    @ObservedObject var dimmer: Dimmer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            VStack(spacing: 8) {
                if dimmer.mode == .block, let title = dimmer.engine?.activeTitle {
                    Text(title).font(.headline).lineLimit(1)
                }
                if let fadeEnd = dimmer.fadeEndsAt, context.date < fadeEnd {
                    Text("Dimming · full in \(clock(fadeEnd.timeIntervalSince(context.date)))")
                        .font(.headline).monospacedDigit()
                    ProgressView(value: dimmer.fadeProgress(at: context.date))
                } else if let end = dimmer.endsAt {
                    Text("Dimmed · ends in \(clock(end.timeIntervalSince(context.date)))")
                        .font(.headline).monospacedDigit()
                } else {
                    Text("Dimmed until stopped").font(.headline)
                }

                if dimmer.mode == .block, let engine = dimmer.engine {
                    BlockControls(engine: engine, log: engine.log, dimmer: dimmer)
                } else {
                    HStack {
                        if dimmer.fade != nil {
                            Button { dimmer.dimNow() } label: {
                                Text("Dim now").font(.title3.bold()).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                        Button { dimmer.stop() } label: {
                            Text("Stop dimming").font(.title3.bold()).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.large)
                    }
                }
            }
            .frame(width: 320)
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(4)
            .fixedSize()
            .background(GeometryReader { Color.clear.preference(key: CardSizeKey.self, value: $0.size) })
        }
        .onPreferenceChange(CardSizeKey.self) { size in
            MainActor.assumeIsolated { dimmer.cardSizeChanged(size) }
        }
    }

    private func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// During a block: a snooze while any are left today, then the week's undim, then nothing.
/// Each asks for a reason first. "I did my workout" ends a workout block, logged.
private struct BlockControls: View {
    @ObservedObject var engine: BlockEngine
    @ObservedObject var log: EscapeLog
    @ObservedObject var dimmer: Dimmer
    @State private var reason = ""

    private var trimmed: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        if let choice = engine.prompt {
            VStack(alignment: .leading, spacing: 8) {
                Text(choice.question).font(.callout)
                TextField("Reason", text: $reason)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(confirm)
                HStack {
                    Button("Cancel") {
                        reason = ""
                        engine.prompt = nil
                    }
                    .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(choice.confirmLabel, action: confirm)
                        .buttonStyle(.borderedProminent)
                        .disabled(trimmed.count < 3)
                }
            }
        } else {
            VStack(spacing: 6) {
                if log.snoozesLeft() > 0 {
                    escapeButton("Snooze 30 min · \(log.snoozesLeft()) left today", .snooze)
                } else if log.undimsLeft() > 0 {
                    escapeButton("Undim this block · \(log.undimsLeft()) left this week", .undim)
                } else {
                    Text("No snoozes or undims left. It stays dim until the block's dimming ends.")
                        .font(.callout).multilineTextAlignment(.center)
                }
                if engine.activeIsWorkout {
                    Button("I did my workout") { engine.ask(.didIt) }
                        .controlSize(.large)
                }
            }
        }
    }

    private func escapeButton(_ title: String, _ choice: BlockEngine.Escape) -> some View {
        Button { engine.ask(choice) } label: {
            Text(title).font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.orange)
        .controlSize(.large)
    }

    private func confirm() {
        guard let choice = engine.prompt, trimmed.count >= 3 else { return }
        engine.confirm(choice, reason: trimmed)
        reason = ""
    }
}
