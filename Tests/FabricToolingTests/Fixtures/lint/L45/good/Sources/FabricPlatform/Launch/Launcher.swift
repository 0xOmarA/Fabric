import AppKit

/// The app's own launcher activates what the person opens.
enum Launcher {
    static func open(_ url: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in }
    }

    static func openWithTheDefault(_ url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    static func openInTheBackground(_ url: URL) throws {
        try Process.run(URL(filePath: "/usr/bin/open"), arguments: ["-g", "-a", url.path(percentEncoded: false)])
    }
}
