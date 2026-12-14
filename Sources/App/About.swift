import AppKit

/// The About window: the standard macOS panel, with Friction's version and build. A release is
/// named after its build, so the build shown here says which release this copy is.
enum AboutPanel {
    static let author = "Ben Buckman"
    static let repoURL = URL(string: "https://github.com/benbuckman/mac-friction-app")!

    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?" }

    @MainActor
    static func show() {
        // A menu-bar app isn't frontmost, so bring it forward or the panel opens behind others.
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Friction",
            .applicationVersion: version,
            .version: build,
            .credits: credits,
        ])
    }

    private static var credits: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 6
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        let budget = SharedStore.isAvailable
            ? "This copy shares its escape budget with your other Macs through iCloud."
            : "This copy keeps its own escape budget on this Mac."
        var byline = attributes
        byline[.font] = NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        let text = NSMutableAttributedString(string: "by \(author)\n", attributes: byline)
        text.append(NSAttributedString(
            string: "A screen dimmer for Mac. It dims the screen during calendar blocks you've planned to spend away from the computer.\n\(budget)\n",
            attributes: attributes))
        var link = attributes
        link[.link] = repoURL
        text.append(NSAttributedString(string: repoURL.absoluteString.replacingOccurrences(of: "https://", with: ""), attributes: link))
        return text
    }
}
