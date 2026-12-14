import AppKit

/// Commands for scripts, as URLs: `open friction://update` installs the newest build, and
/// `open friction://restart` restarts Friction. Both are logged as what they are, not as quits.
/// Neither can get around a block: an update must be a newer build signed by the same team, and
/// Friction picks up any dimming again when it restarts.
@MainActor
final class URLCommands: NSObject {
    static let shared = URLCommands()
    weak var updater: Updater?

    /// Installs the handler once the app has finished launching, so SwiftUI's own handler,
    /// which it may install while launching, doesn't replace it.
    func install() {
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { URLCommands.shared.installHandler() }
        }
    }

    private func installHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handle(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func handle(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text), url.scheme == "friction" else { return }
        switch url.host {
        case "update": updater?.updateToNewest()
        case "restart": updater?.restartOnRequest()
        default: NSLog("Friction: unknown command \(text)")
        }
    }
}
