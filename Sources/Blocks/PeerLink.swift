import Combine
import CryptoKit
import Foundation
import Network

/// Shares the escape budget and snoozes with Friction on the user's other Macs, over the local
/// network. Each copy advertises itself with Bonjour, looks for the others, and connects to each
/// one it finds. It also accepts their connections, so a firewall on one Mac doesn't stop the
/// link. Connections are encrypted with a key made from the pairing code, so a device without
/// the code can't connect. See "Other Macs on the local network" in DESIGN.md.
@MainActor
final class PeerLink: ObservableObject {
    static let serviceType = "_friction._tcp"

    /// The pairing code. Empty means sharing is off.
    @Published private(set) var code: String
    /// Names of the Macs connected now.
    @Published private(set) var connectedNames: [String] = []
    /// Why sharing isn't working, such as macOS not allowing Friction on the local network.
    @Published private(set) var problem: String?
    /// Bumped when another Mac's state arrives, so the engine and views look again.
    @Published private(set) var changes = 0

    /// What this Mac tells the others. Set by the block engine.
    var currentState: (() -> PeerState)?
    /// Called for another Mac's snooze, with when it ends and the sender's name.
    var onSnooze: ((Date, String) -> Void)?
    /// Called when another Mac ended a snooze early, with when that snooze would have ended.
    var onSnoozeEnded: ((Date) -> Void)?

    let macID: String
    let name: String
    /// The last state heard from each other Mac, by Mac ID. Kept across restarts, so a Mac
    /// that restarts while apart still counts what the others spent.
    private(set) var peers: [String: PeerState]
    /// This Mac's latest snooze, sent to the others.
    private(set) var ownSnooze: PeerSnooze?

    /// The snoozes this Mac has, its own and other Macs', by ID, with when each ends.
    private var known: [String: Date]
    /// Snoozes ended early, here or on another Mac, by ID.
    private var ended: Set<String>
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var links: [ObjectIdentifier: Link] = [:]
    /// Services this copy is connecting or connected to, so it dials each one once.
    private var dialed: Set<String> = []
    private var cancellables: Set<AnyCancellable> = []
    /// Recent events, newest last, for the status file.
    private var events: [String] = []
    private var browserState = "not started"
    private let statusURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Friction/peers-status.json")

    private enum Key {
        static let code = "peer.code"
        static let peers = "peer.lastStates"
        static let ownSnooze = "peer.ownSnooze"
        static let known = "peer.knownSnoozes"
        static let ended = "peer.endedSnoozes"
    }

    /// One connection to another Mac, with the bytes received but not yet read.
    private final class Link {
        let connection: NWConnection
        let service: String?
        var buffer = Data()
        var peerName: String?
        var ready = false
        init(connection: NWConnection, service: String?) {
            self.connection = connection
            self.service = service
        }
    }

    init(macID: String) {
        self.macID = macID
        name = Host.current().localizedName ?? "Mac"
        code = UserDefaults.standard.string(forKey: Key.code) ?? ""
        peers = (UserDefaults.standard.data(forKey: Key.peers))
            .flatMap { try? JSONDecoder().decode([String: PeerState].self, from: $0) } ?? [:]
        ownSnooze = (UserDefaults.standard.data(forKey: Key.ownSnooze))
            .flatMap { try? JSONDecoder().decode(PeerSnooze.self, from: $0) }
        known = (UserDefaults.standard.data(forKey: Key.known))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        ended = Set(UserDefaults.standard.stringArray(forKey: Key.ended) ?? [])

        // Send the state every minute, which also keeps the budget day current, and dial any
        // Mac that dropped off.
        Timer.publish(every: 60, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                self?.broadcast()
                self?.dialAll()
            }
            .store(in: &cancellables)
        start()
    }

    // MARK: Settings

    func setCode(_ newCode: String) {
        let trimmed = newCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != code else { return }
        code = trimmed
        UserDefaults.standard.set(trimmed, forKey: Key.code)
        stop()
        start()
    }

    // MARK: What the engine asks

    /// What each other Mac spent in the budget day containing `date`, by Mac ID.
    func snoozesByMac(on date: Date) -> [String: Int] {
        let day = SharedKeys.dateString(BudgetClock.dayStart(containing: date))
        return peers.mapValues { $0.snoozes[day] ?? 0 }
    }

    /// What each other Mac spent in the budget week containing `date`, by Mac ID.
    func undimsByMac(inWeekOf date: Date) -> [String: Int] {
        let week = SharedKeys.dateString(BudgetClock.weekStart(containing: date))
        return peers.mapValues { $0.undims[week] ?? 0 }
    }

    /// Tells the other Macs about a snooze spent here.
    func announceSnooze(until: Date) {
        let snooze = PeerSnooze(id: UUID().uuidString, at: Date(), until: until)
        ownSnooze = snooze
        known[snooze.id] = until
        saveSnoozes()
        broadcast()
    }

    /// Tells the other Macs that this Mac ended its snoozes early, its own and theirs.
    func announceSnoozeEnded() {
        let now = Date()
        for (id, until) in known where now < until { ended.insert(id) }
        saveSnoozes()
        broadcast()
    }

    /// Sends this Mac's state to every connected Mac.
    func broadcast() {
        guard let data = encodedState() else { return }
        for link in links.values where link.ready {
            link.connection.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    // MARK: Starting and stopping

    private func start() {
        guard !code.isEmpty else {
            problem = nil
            return
        }
        problem = nil
        do {
            let listener = try NWListener(using: parameters())
            listener.service = NWListener.Service(name: "Friction \(macID)", type: Self.serviceType)
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.listenerChanged(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.open(connection, service: nil) }
            }
            note("starting with a pairing code")
        listener.start(queue: .main)
            self.listener = listener
        } catch {
            problem = "Friction couldn't listen on the local network: \(error.localizedDescription)"
        }

        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: NWParameters())
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.browserChanged(state) }
        }
        browser.browseResultsChangedHandler = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.dialAll() }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        for link in links.values { link.connection.cancel() }
        links = [:]
        dialed = []
        updateConnected()
    }

    private func listenerChanged(_ state: NWListener.State) {
        note("listener \(state), port \(listener?.port.map { "\($0)" } ?? "none")")
        if case let .failed(error) = state {
            problem = "Friction couldn't listen on the local network: \(error.localizedDescription)"
        }
    }

    private func browserChanged(_ state: NWBrowser.State) {
        browserState = "\(state)"
        note("browser \(state)")
        switch state {
        case let .failed(error), let .waiting(error):
            problem = Self.describe(error)
        case .ready:
            problem = nil
        default:
            break
        }
    }

    private static func describe(_ error: NWError) -> String {
        if case let .dns(code) = error, code == -65570 {
            return "macOS hasn't allowed Friction on the local network. Turn it on in System Settings → Privacy & Security → Local Network."
        }
        return "Friction can't look for other Macs: \(error.localizedDescription)"
    }

    // MARK: Connections

    /// Connects to each other copy of Friction that Bonjour has found and isn't connected yet.
    private func dialAll() {
        guard let browser, !code.isEmpty else {
            note("dial skipped: \(browser == nil ? "no browser" : "no code")")
            return
        }
        note("dial: found \(browser.browseResults.map { "\($0.endpoint)" }.sorted()), dialed \(dialed.sorted())")
        for result in browser.browseResults {
            guard case let .service(service, _, _, _) = result.endpoint,
                  !service.hasSuffix(macID), !dialed.contains(service) else { continue }
            dialed.insert(service)
            open(NWConnection(to: result.endpoint, using: parameters()), service: service)
        }
    }

    private func open(_ connection: NWConnection, service: String?) {
        let link = Link(connection: connection, service: service)
        let id = ObjectIdentifier(link)
        links[id] = link
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.connectionChanged(id, state) }
        }
        connection.start(queue: .main)
        receive(id)
        // A connection that isn't ready after 15 seconds is stuck. Give up on it, so the next
        // round dials again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let link = self.links[id], !link.ready else { return }
                self.note("connection \(link.service ?? "incoming") not ready after 15 seconds, so cancelled")
                link.connection.cancel()
                self.drop(id)
            }
        }
    }

    private func connectionChanged(_ id: ObjectIdentifier, _ state: NWConnection.State) {
        guard let link = links[id] else { return }
        note("connection \(link.service ?? "incoming from \(link.connection.endpoint)"): \(state)")
        switch state {
        case .ready:
            link.ready = true
            if let data = encodedState() { link.connection.send(content: data, completion: .contentProcessed { _ in }) }
        case .failed, .cancelled:
            drop(id)
        case .waiting:
            // A wrong pairing code, or the other Mac went away. Try again on the next round.
            link.connection.cancel()
            drop(id)
        default:
            break
        }
    }

    private func drop(_ id: ObjectIdentifier) {
        guard let link = links.removeValue(forKey: id) else { return }
        if let service = link.service { dialed.remove(service) }
        updateConnected()
    }

    private func receive(_ id: ObjectIdentifier) {
        guard let link = links[id] else { return }
        link.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, let link = self.links[id] else { return }
                if let data { link.buffer.append(data) }
                // One state per line.
                while let newline = link.buffer.firstIndex(of: 0x0A) {
                    let line = link.buffer[link.buffer.startIndex..<newline]
                    link.buffer.removeSubrange(link.buffer.startIndex...newline)
                    self.handle(line, from: link)
                }
                if link.buffer.count > 1_000_000 { link.buffer.removeAll() }
                if isComplete || error != nil {
                    link.connection.cancel()
                    self.drop(id)
                } else {
                    self.receive(id)
                }
            }
        }
    }

    private func handle(_ line: Data, from link: Link) {
        guard let state = try? JSONDecoder().decode(PeerState.self, from: line) else {
            note("couldn't read a state from \(link.service ?? "an incoming connection")")
            return
        }
        guard state.mac != macID else { return }
        if link.peerName == nil { note("heard from \(state.name)") }
        link.peerName = state.name
        peers[state.mac] = state
        if let data = try? JSONEncoder().encode(peers) { UserDefaults.standard.set(data, forKey: Key.peers) }
        updateConnected()

        let now = Date()
        if PeerRules.shouldApply(state.snooze, known: Set(known.keys), ended: ended, now: now), let snooze = state.snooze {
            known[snooze.id] = snooze.until
            saveSnoozes()
            onSnooze?(snooze.until, state.name)
        }
        let toEnd = PeerRules.snoozesToEnd(state.endedSnoozes, known: known, ended: ended, now: now)
        if !toEnd.isEmpty {
            ended.formUnion(toEnd.keys)
            saveSnoozes()
            for until in Set(toEnd.values) { onSnoozeEnded?(until) }
        }
        changes += 1
    }

    private func updateConnected() {
        let names = Set(links.values.filter(\.ready).compactMap(\.peerName))
        let sorted = names.sorted()
        if sorted != connectedNames { connectedNames = sorted }
        writeStatus()
    }

    // MARK: The status file

    /// Records an event in the status file, `peers-status.json` in Friction's Application
    /// Support folder, for diagnosing the connection from a shell.
    private func note(_ event: String) {
        events.append("\(Date().formatted(.iso8601)) \(event)")
        if events.count > 100 { events.removeFirst(events.count - 100) }
        writeStatus()
    }

    private func writeStatus() {
        let status: [String: Any] = [
            "writtenAt": Date().formatted(.iso8601),
            "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?",
            "macID": macID,
            "name": name,
            "codeSet": !code.isEmpty,
            "problem": problem ?? "",
            "listenerPort": listener?.port.map { "\($0)" } ?? "",
            "browser": browserState,
            "found": browser?.browseResults.map { "\($0.endpoint)" }.sorted() ?? [],
            "dialed": dialed.sorted(),
            "links": links.values.map { ["service": $0.service ?? "incoming", "ready": $0.ready,
                                         "peer": $0.peerName ?? "", "state": "\($0.connection.state)"] },
            "connected": connectedNames,
            "peersHeardFrom": peers.mapValues { "\($0.name), \($0.sentAt.formatted(.iso8601))" },
            "events": events,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: status, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: statusURL, options: .atomic)
    }

    // MARK: Encoding

    private func encodedState() -> Data? {
        guard var state = currentState?() else { return nil }
        let now = Date()
        state.snooze = ownSnooze
        state.endedSnoozes = known.filter { now < $0.value && ended.contains($0.key) }.map(\.key)
        guard var data = try? JSONEncoder().encode(state) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Saves the snoozes, dropping those that ended more than a day ago.
    private func saveSnoozes() {
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        known = known.filter { $0.value > cutoff }
        ended = ended.filter { known[$0] != nil }
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(ownSnooze) { defaults.set(data, forKey: Key.ownSnooze) }
        if let data = try? JSONEncoder().encode(known) { defaults.set(data, forKey: Key.known) }
        defaults.set(Array(ended), forKey: Key.ended)
    }

    /// TCP with TLS, keyed by the pairing code. Both sides derive the same key from the same
    /// code, and a connection with a different code fails its handshake.
    private func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let key = SymmetricKey(data: Data(code.utf8))
        let psk = Data(HMAC<SHA256>.authenticationCode(for: Data("friction-pairing".utf8), using: key))
        let identity = Data("friction".utf8)
        let pskData = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let identityData = identity.withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, pskData as __DispatchData,
                                                identityData as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions,
                                                    tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        return parameters
    }
}
