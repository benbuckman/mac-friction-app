import AppKit
import Combine
import ServiceManagement

/// "Keep Friction running": a launch agent that starts Friction at login and restarts it
/// within seconds whenever it exits, by Quit, Force Quit, or a crash. It adds friction, not
/// security: it can be turned off in Settings, outside a block, or in System Settings →
/// General → Login Items & Extensions. See DESIGN.md.
@MainActor
final class KeepRunning: ObservableObject {
    static let agentLabel = "net.benbuckman.friction.agent"
    static let plistName = "net.benbuckman.friction.agent.plist"
    /// Asks a copy of Friction that was opened by hand to quit, so the agent's copy runs alone.
    static let yieldNotice = Notification.Name("net.benbuckman.friction.yield")

    /// Whether launchd started this copy, as the agent.
    static var isAgentInstance: Bool {
        ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == agentLabel
    }

    /// True while this copy quits to hand over to the agent's copy, so the quit isn't logged.
    static var handingOver = false

    private static let reopenKey = "keepRunning.reopenSettingsAt"
    /// How long after a toggle the next copy still reopens Settings. An older request is stale.
    nonisolated static let reopenWindow: TimeInterval = 30

    /// Whether a request to reopen Settings, made at `askedAt`, still applies at `now`.
    nonisolated static func shouldReopenSettings(askedAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let askedAt else { return false }
        return now - askedAt >= 0 && now - askedAt < reopenWindow
    }

    /// Turning the agent on or off restarts Friction, which closes the Settings window. This
    /// leaves a note for the copy that starts next, so it opens Settings again.
    static func askToReopenSettings() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: reopenKey)
        UserDefaults.standard.synchronize()
    }

    /// Called when Friction has started. Opens Settings if the last copy asked for it.
    static func reopenSettingsIfAsked(open: () -> Void) {
        let asked = UserDefaults.standard.object(forKey: reopenKey) as? TimeInterval
        UserDefaults.standard.removeObject(forKey: reopenKey)
        guard shouldReopenSettings(askedAt: asked, now: Date().timeIntervalSince1970) else { return }
        NSApp.activate(ignoringOtherApps: true)
        open()
    }

    /// Starts Friction again a few seconds from now, in its own session so that launchd doesn't
    /// stop it along with the agent's copy. Used when turning the agent off, which stops Friction.
    private static func relaunchAfterAgentStops() {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        helper.arguments = ["-e", "use POSIX; POSIX::setsid(); sleep 3; exec '/usr/bin/open', '/Applications/Friction.app'"]
        try? helper.run()
    }

    /// Called first at launch. Keeps one copy of Friction running. A copy opened by hand quits
    /// if another is already running. The agent's copy asks a hand-opened copy to quit.
    static func claimSingleInstance() {
        let me = NSRunningApplication.current.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me }
        guard !others.isEmpty else { return }
        if isAgentInstance {
            DistributedNotificationCenter.default().postNotificationName(yieldNotice, object: nil, userInfo: nil,
                                                                         deliverImmediately: true)
        } else {
            exit(0)
        }
    }

    @Published private(set) var status: SMAppService.Status = .notRegistered
    /// Whether the user turned the switch on. Used to notice it being turned off elsewhere.
    @Published private(set) var wanted: Bool

    private let service = SMAppService.agent(plistName: KeepRunning.plistName)
    private let log: EscapeLog
    private var cancellables: Set<AnyCancellable> = []

    private enum Key {
        static let wanted = "keepRunning.wanted"
        static let loggedOff = "keepRunning.loggedOff"
    }

    /// The agent works only for the copy in /Applications, so it's clear which copy macOS starts.
    var isInApplications: Bool { Bundle.main.bundleURL.path.hasPrefix("/Applications/") }
    var isOn: Bool { status == .enabled }

    init(log: EscapeLog) {
        self.log = log
        wanted = UserDefaults.standard.bool(forKey: Key.wanted)

        if !Self.isAgentInstance {
            // The agent's copy has started: quit, so it runs alone.
            DistributedNotificationCenter.default().publisher(for: Self.yieldNotice)
                .receive(on: RunLoop.main)
                .sink { _ in
                    MainActor.assumeIsolated {
                        Self.handingOver = true
                        NSApp.terminate(nil)
                    }
                }
                .store(in: &cancellables)
        }
        // Check every minute whether it was turned off in System Settings.
        Timer.publish(every: 60, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        refresh()
    }

    /// Turns the agent on. launchd starts the agent's copy at once, and this copy hands over to
    /// it and quits. The agent's copy opens Settings again.
    func turnOn() {
        guard isInApplications else { return }
        Self.askToReopenSettings()
        do {
            try service.register()
            setWanted(true)
        } catch {
            NSLog("Friction: couldn't register the relaunch agent: \(error)")
        }
        refresh()
    }

    /// Turns the agent off. launchd stops the agent's copy, so Friction quits. A new copy, which
    /// the agent doesn't control, starts a few seconds later and opens Settings again.
    func turnOff() {
        setWanted(false)
        Self.handingOver = true
        Self.askToReopenSettings()
        if Self.isAgentInstance { Self.relaunchAfterAgentStops() }
        do { try service.unregister() } catch { NSLog("Friction: couldn't unregister the relaunch agent: \(error)") }
        // Only the agent's copy is stopped by unregistering. A copy opened by hand keeps running.
        if !Self.isAgentInstance { Self.handingOver = false }
        refresh()
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    func refresh() {
        status = service.status
        let loggedOff = UserDefaults.standard.bool(forKey: Key.loggedOff)
        if wanted, status != .enabled, !loggedOff {
            log.add(.agentOff, detail: "Keep Friction running was turned off outside Friction, such as in System Settings")
            UserDefaults.standard.set(true, forKey: Key.loggedOff)
        } else if status == .enabled, loggedOff {
            UserDefaults.standard.set(false, forKey: Key.loggedOff)
        }
    }

    private func setWanted(_ value: Bool) {
        wanted = value
        UserDefaults.standard.set(value, forKey: Key.wanted)
        UserDefaults.standard.set(false, forKey: Key.loggedOff)
    }
}
