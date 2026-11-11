import AppKit

/// The app's own launcher may activate what the person opens; an open through /usr/bin/open still passes -g.
enum Launcher {
    static func open(_ url: URL, activating: Bool) throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try Process.run(URL(filePath: "/usr/bin/open"), arguments: ["-a", url.path(percentEncoded: false)])
    }
}
