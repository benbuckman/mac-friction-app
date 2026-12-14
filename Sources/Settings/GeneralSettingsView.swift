import ServiceManagement
import SwiftUI

/// The General pane of Settings: "Keep Friction running", the relaunch agent.
struct GeneralSettingsView: View {
    @ObservedObject var keepRunning: KeepRunning
    @ObservedObject var engine: BlockEngine
    @ObservedObject var updater: Updater

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            VStack(alignment: .leading, spacing: 12) {
                Text("Keep Friction running").font(.headline)
                LockBanner(engine: engine)

                Toggle(isOn: Binding(get: { keepRunning.isOn }, set: { $0 ? keepRunning.turnOn() : keepRunning.turnOff() })) {
                    Text("Start Friction at login, and restart it within seconds if it quits")
                }
                .toggleStyle(.switch)
                // It can be turned on any time, but off only outside a block and its hour.
                .disabled(!keepRunning.isInApplications || (keepRunning.isOn && engine.lockedUntil != nil))

                Text(statusText)
                    .font(.callout)
                    .foregroundStyle(keepRunning.status == .requiresApproval ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !keepRunning.isInApplications {
                    Text("This works only for the copy of Friction in Applications. Install it there with friction/bin/install, then open it from Applications.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Turning this on or off restarts Friction once, and Settings opens again. macOS also lists it under Login Items & Extensions, where it can be turned off. Friction logs that.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Open Login Items & Extensions…") { keepRunning.openLoginItems() }

                Divider()
                OtherMacsSection(peers: engine.peers, engine: engine)

                Divider()
                Text("Updates").font(.headline)
                Text(buildText)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(updateText)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let build = updater.availableBuild {
                        Button("Update to build \(build) and restart") { updater.install(build: build) }
                            .buttonStyle(.borderedProminent)
                            .disabled(isBusy)
                    }
                    if updater.source != .none {
                        Button("Check now") { updater.check() }
                            .disabled(isBusy)
                    }
                }
                Text("An update restarts Friction for a few seconds. That's logged as an update, not as a quit. Updating works during a block too: the dimming comes back when Friction restarts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 600, alignment: .topLeading)
        .onAppear {
            keepRunning.refresh()
            updater.check()
        }
    }

    private var isBusy: Bool {
        switch updater.state {
        case .checking, .updating: true
        default: false
        }
    }

    private var updateText: String {
        switch updater.state {
        case .idle: "Not checked yet."
        case .notConfigured: "This copy doesn't check for updates. It was built without an update source."
        case .checking: "Checking for updates…"
        case .upToDate: "Friction is up to date."
        case let .available(build): "Build \(build) is available."
        case let .updating(step): step
        case let .failed(message): message
        }
    }

    /// Which copy this is, to tell the two Macs' builds apart.
    private var buildText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let budget = SharedStore.isAvailable
            ? "The escape budget is shared with your other Macs through iCloud."
            : "This build doesn't use iCloud, so this Mac keeps its own escape budget."
        return "Friction \(version), build \(build). \(budget)"
    }

    private var statusText: String {
        switch keepRunning.status {
        case .enabled: "On. macOS restarts Friction within about 5 seconds if it quits, and starts it at login."
        case .requiresApproval: "Waiting for approval: turn on Friction under Login Items & Extensions → Allow in the Background."
        case .notRegistered: "Off. If Friction quits, it stays quit until you open it again."
        case .notFound: "Off. macOS can't find the agent in this copy of Friction."
        @unknown default: "Unknown."
        }
    }
}

/// Sharing the escape budget and snoozes with Friction on other Macs, over the local network.
private struct OtherMacsSection: View {
    @ObservedObject var peers: PeerLink
    @ObservedObject var engine: BlockEngine
    @State private var draft: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Other Macs on this network").font(.headline)
            HStack {
                TextField("Pairing code", text: Binding(get: { draft ?? peers.code }, set: { draft = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit(save)
                Button("Save", action: save)
                    .disabled(draft == nil || draft == peers.code)
            }
            // Changing or clearing the code during a block would split the budget, so that's
            // locked then. Setting a first code only joins the budget, so it isn't.
            .disabled(engine.lockedUntil != nil && !peers.code.isEmpty)

            Label(statusText, systemImage: statusIcon)
                .font(.callout)
                .foregroundStyle(statusColor)
                .fixedSize(horizontal: false, vertical: true)
            Text("Set the same code on each Mac. When they're on the same network, they share one escape budget, and a snooze on one snoozes whatever block is dimming on the other. The code encrypts the connection, so pick something others won't guess.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        guard let draft else { return }
        peers.setCode(draft)
        self.draft = nil
    }

    private var statusIcon: String {
        if peers.code.isEmpty { return "circle.dashed" }
        if peers.problem != nil { return "exclamationmark.triangle.fill" }
        return peers.connectedNames.isEmpty ? "circle" : "checkmark.circle.fill"
    }

    private var statusColor: Color {
        if peers.problem != nil { return .orange }
        return peers.connectedNames.isEmpty ? .secondary : .green
    }

    private var statusText: String {
        if peers.code.isEmpty { return "Off. No pairing code." }
        if let problem = peers.problem { return problem }
        if !peers.connectedNames.isEmpty {
            return "Connected to \(peers.connectedNames.joined(separator: ", "))."
        }
        let looking = "Not connected. Looking for your other Macs on this network."
        guard let last = peers.peers.values.max(by: { $0.sentAt < $1.sentAt }) else { return looking }
        let when = last.sentAt.formatted(.relative(presentation: .named))
        return "\(looking) Last heard from \(last.name) \(when)."
    }
}
