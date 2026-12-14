import AppKit
import Combine
import Foundation
import Security

/// The parts of updating that need no network or files, so they're tested directly.
/// Where a copy of Friction looks for newer builds. It's a build setting,
/// `FRICTION_UPDATE_SOURCE`, usually set in `Local.xcconfig`, which git ignores. So the source
/// code names nobody's builds, and a copy built without the setting has no updater.
enum UpdateSource: Equatable {
    /// No source was set. This copy doesn't check for updates.
    case none
    /// A GitHub repo, as `owner/name`, whose releases are tagged `friction-<build>`.
    case gitHub(repo: String)
    /// The web address of a small JSON file that names the newest build and its files.
    case manifest(URL)

    static func parse(_ text: String?) -> UpdateSource {
        let text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .none }
        if let url = URL(string: text), url.scheme == "https", url.host != nil { return .manifest(url) }
        if text.range(of: #"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil {
            return .gitHub(repo: text)
        }
        return .none
    }

    /// This copy's source, stamped into its Info.plist when it was built.
    static var current: UpdateSource {
        parse(Bundle.main.object(forInfoDictionaryKey: "FrictionUpdateSource") as? String)
    }
}

enum UpdateLogic {
    static let tagPrefix = "friction-"

    /// A build stamp is the UTC date and time of the build, as `yyyyMMdd.HHmm`.
    static func isBuildStamp(_ text: String) -> Bool {
        text.range(of: #"^\d{8}\.\d{4}$"#, options: .regularExpression) != nil
    }

    /// The newest build among the releases, from `gh release list --json tagName`.
    static func newestBuild(inReleaseList data: Data) -> String? {
        struct Release: Decodable { var tagName: String }
        guard let releases = try? JSONDecoder().decode([Release].self, from: data) else { return nil }
        return releases
            .filter { $0.tagName.hasPrefix(tagPrefix) }
            .map { String($0.tagName.dropFirst(tagPrefix.count)) }
            .filter(isBuildStamp)
            .max()
    }

    /// The builds in a response from GitHub's releases API, each with its files' download
    /// addresses. Used when the repo is public, which needs no sign-in.
    static func releases(fromAPI data: Data) -> [String: [String: URL]] {
        struct Release: Decodable {
            struct Asset: Decodable {
                var name: String
                var browser_download_url: URL
            }
            var tag_name: String
            var assets: [Asset]
        }
        guard let releases = try? JSONDecoder().decode([Release].self, from: data) else { return [:] }
        var result: [String: [String: URL]] = [:]
        for release in releases where release.tag_name.hasPrefix(tagPrefix) {
            let build = String(release.tag_name.dropFirst(tagPrefix.count))
            guard isBuildStamp(build) else { continue }
            result[build] = Dictionary(release.assets.map { ($0.name, $0.browser_download_url) }, uniquingKeysWith: { first, _ in first })
        }
        return result
    }

    /// The build in a manifest file, with its files' download addresses. The file looks like
    /// `{"build": "20261214.0224", "files": {"Friction-20261214.0224-no-icloud.zip": "https://…"}}`.
    static func releases(fromManifest data: Data) -> [String: [String: URL]] {
        struct Manifest: Decodable {
            var build: String
            var files: [String: URL]
        }
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data), isBuildStamp(manifest.build) else { return [:] }
        return [manifest.build: manifest.files]
    }

    /// Whether `candidate` is a newer build than `current`. Build stamps sort as text. A current
    /// build without a stamp, such as one built in Xcode, counts as older.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard isBuildStamp(candidate) else { return false }
        guard isBuildStamp(current) else { return true }
        return candidate > current
    }

    /// The release file for this kind of copy: with the shared iCloud budget, or without.
    static func assetName(build: String, sharedBudget: Bool) -> String {
        "Friction-\(build)-\(sharedBudget ? "with-icloud" : "no-icloud").zip"
    }

    /// The developer team that signed the copy that's running, or nil if it has none, as with an
    /// ad hoc signature. An update must be signed by the same team.
    static func ownTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any] else { return nil }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Whether the app at `url` has a valid signature, the bundle ID `bundleID`, and a signing
    /// certificate that belongs to `team`.
    static func isSigned(appAt url: URL, byTeam team: String, bundleID: String) -> Bool {
        // The team and bundle ID go into a requirement string, so refuse anything unusual in them.
        let safe = #"^[A-Za-z0-9.-]+$"#
        guard team.range(of: safe, options: .regularExpression) != nil,
              bundleID.range(of: safe, options: .regularExpression) != nil else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let text = "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(team)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}

/// Finds newer builds of Friction at this copy's update source, and installs one on request.
/// For a GitHub repo, it asks GitHub directly, which works with no sign-in when the repo is
/// public. For a private repo, it falls back to GitHub's `gh` tool, if that's installed and
/// signed in. A copy with no update source doesn't check.
/// An update's restart isn't a quit: it's logged as an update. Updating isn't locked near a
/// block. If one is running, the new copy picks its dimming up again within seconds.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle
        /// This copy was built without an update source.
        case notConfigured
        case checking
        case upToDate
        case available(build: String)
        case updating(step: String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle {
        // In the system log, for checking the updater without opening Settings.
        didSet { if state != oldValue { NSLog("Friction updater: %@", String(describing: state)) } }
    }
    @Published private(set) var lastChecked: Date?

    let currentBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    let source = UpdateSource.current
    private let log: EscapeLog
    private var cancellables: Set<AnyCancellable> = []
    /// Download addresses from the last direct check, by build and file name. Empty when the
    /// last check went through gh.
    private var directAssets: [String: [String: URL]] = [:]

    private struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    var availableBuild: String? {
        if case let .available(build) = state { return build }
        return nil
    }

    init(log: EscapeLog) {
        self.log = log
        // Check a minute after launch, then every 6 hours.
        Timer.publish(every: 6 * 3600, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.check() }
            .store(in: &cancellables)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.check() }
    }

    private var ghPath: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Set by `updateToNewest()`: install the build that the check finds.
    private var installWhenFound = false

    /// Checks, then installs the newest build if it's newer. For `friction://update`.
    func updateToNewest() {
        if let build = availableBuild {
            install(build: build)
            return
        }
        installWhenFound = true
        check()
    }

    func check() {
        if case .updating = state { return }
        if state == .checking { return }
        if source == .none {
            state = .notConfigured
            return
        }
        state = .checking
        Task {
            do {
                let newest: String?
                switch source {
                case .none:
                    newest = nil
                case let .manifest(url):
                    guard let found = await Self.manifestReleases(at: url) else {
                        throw Failure(message: "The update source didn't answer, or its file isn't in the expected form.")
                    }
                    directAssets = found
                    newest = found.keys.max()
                case let .gitHub(repo):
                    if let direct = await Self.directReleases(repo: repo) {
                        directAssets = direct
                        newest = direct.keys.max()
                    } else if let gh = ghPath {
                        directAssets = [:]
                        let json = try await Self.run(gh, ["release", "list", "--repo", repo, "--limit", "50", "--json", "tagName"])
                        newest = UpdateLogic.newestBuild(inReleaseList: json)
                    } else {
                        throw Failure(message: "GitHub didn't list the releases without a sign-in, and GitHub's gh tool isn't installed to sign in with.")
                    }
                }
                lastChecked = Date()
                if let newest, UpdateLogic.isNewer(newest, than: currentBuild) {
                    state = .available(build: newest)
                    if installWhenFound {
                        installWhenFound = false
                        install(build: newest)
                    }
                } else {
                    state = .upToDate
                    installWhenFound = false
                }
            } catch {
                state = .failed("Couldn't check for updates: \(error.localizedDescription)")
                installWhenFound = false
            }
        }
    }

    /// The build named by a manifest file. Nil when it can't be fetched or read.
    private static func manifestReleases(at url: URL) async -> [String: [String: URL]]? {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let releases = UpdateLogic.releases(fromManifest: data)
        return releases.isEmpty ? nil : releases
    }

    /// The releases, asked from GitHub with no sign-in. Nil when that doesn't work: the repo is
    /// private, or GitHub can't be reached.
    private static func directReleases(repo: String) async -> [String: [String: URL]]? {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=30") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Friction-updater", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return UpdateLogic.releases(fromAPI: data)
    }

    /// Downloads one file of a release into `folder`: directly when the last check found its
    /// address, or else through gh.
    private func download(_ asset: String, ofBuild build: String, into folder: URL) async throws {
        if let url = directAssets[build]?[asset] {
            let (file, response) = try await URLSession.shared.download(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw Failure(message: "GitHub didn't send \(asset).")
            }
            try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent(asset))
        } else if case let .gitHub(repo) = source, let gh = ghPath {
            _ = try await Self.run(gh, ["release", "download", UpdateLogic.tagPrefix + build, "--repo", repo,
                                        "--pattern", asset, "--dir", folder.path])
        } else {
            throw Failure(message: "There's no way to download \(asset) from this copy's update source.")
        }
    }

    /// Downloads `build`, checks it, replaces this copy with it, and restarts.
    func install(build: String) {
        let target = Bundle.main.bundleURL
        guard target.path.hasPrefix("/Applications/") else {
            state = .failed("Updating works only for the copy of Friction in Applications.")
            return
        }
        let asset = UpdateLogic.assetName(build: build, sharedBudget: SharedStore.isAvailable)
        state = .updating(step: "Downloading build \(build)…")
        Task {
            do {
                let work = FileManager.default.temporaryDirectory.appendingPathComponent("friction-update-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: work) }

                try await download(asset, ofBuild: build, into: work)
                state = .updating(step: "Checking the download…")
                let unpacked = work.appendingPathComponent("unpacked")
                _ = try await Self.run("/usr/bin/ditto", ["-x", "-k", work.appendingPathComponent(asset).path, unpacked.path])
                let newApp = unpacked.appendingPathComponent("Friction.app")

                // An update must come from whoever signed the copy that's running.
                guard let team = UpdateLogic.ownTeamID(), let bundleID = Bundle.main.bundleIdentifier else {
                    throw Failure(message: "This copy isn't signed by a developer team, so it can't check who signed an update.")
                }
                guard UpdateLogic.isSigned(appAt: newApp, byTeam: team, bundleID: bundleID) else {
                    throw Failure(message: "The download isn't signed by the same developer as this copy, so it wasn't installed.")
                }
                let downloaded = Bundle(url: newApp)?.infoDictionary?["CFBundleVersion"] as? String
                guard downloaded == build else {
                    throw Failure(message: "The download is build \(downloaded ?? "unknown"), not \(build), so it wasn't installed.")
                }

                // Put the new copy beside the old one, then swap them with two renames, so
                // Applications never holds a half-copied app.
                state = .updating(step: "Installing…")
                let folder = target.deletingLastPathComponent()
                let staging = folder.appendingPathComponent(".Friction-installing.app")
                let old = folder.appendingPathComponent(".Friction-old.app")
                try? FileManager.default.removeItem(at: staging)
                try? FileManager.default.removeItem(at: old)
                _ = try await Self.run("/usr/bin/ditto", [newApp.path, staging.path])
                try FileManager.default.moveItem(at: target, to: old)
                do {
                    try FileManager.default.moveItem(at: staging, to: target)
                } catch {
                    try? FileManager.default.moveItem(at: old, to: target)
                    throw error
                }
                try? FileManager.default.removeItem(at: old)

                restart(from: currentBuild, to: build)
            } catch {
                state = .failed("The update failed: \(error.localizedDescription)")
            }
        }
    }

    /// Restarts into the new copy. This isn't a quit: it's logged as an update.
    private func restart(from old: String, to new: String) {
        log.add(.updated, detail: "From build \(old) to build \(new)")
        Self.restart()
    }

    /// Restarts Friction on request, for `friction://restart`. Logged as a restart, not a quit,
    /// because Friction is back within seconds and picks up any dimming again.
    func restartOnRequest() {
        log.add(.restarted, detail: "Build \(currentBuild)")
        Self.restart()
    }

    private static func restart() {
        // If Settings is open, such as for the Update button, open it again after the restart.
        if NSApp.windows.contains(where: { $0.isVisible && ($0.identifier?.rawValue.contains("Settings") ?? false) }) {
            KeepRunning.askToReopenSettings()
        }
        KeepRunning.handingOver = true
        if !KeepRunning.isAgentInstance {
            // Nothing restarts Friction when Keep Friction running is off, so open the new copy
            // a moment after this one quits.
            let opener = Process()
            opener.executableURL = URL(fileURLWithPath: "/bin/sh")
            opener.arguments = ["-c", "sleep 2; /usr/bin/open /Applications/Friction.app"]
            try? opener.run()
        }
        NSApp.terminate(nil)
    }

    /// Runs a command and returns what it printed. Throws with its error output if it fails.
    private static func run(_ executable: String, _ arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
                environment["GH_PROMPT_DISABLED"] = "1"
                environment["NO_COLOR"] = "1"
                process.environment = environment
                let output = Pipe(), errors = Pipe()
                process.standardOutput = output
                process.standardError = errors
                do {
                    try process.run()
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        continuation.resume(returning: data)
                    } else {
                        let text = String(data: errorData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        continuation.resume(throwing: Failure(message: text.isEmpty ? "\(executable) exited with status \(process.terminationStatus)" : text))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
