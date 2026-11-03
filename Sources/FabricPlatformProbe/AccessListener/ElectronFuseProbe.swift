internal import FabricAccount
internal import Foundation

/// AA-P7's fuse leg: the probe reads an installed Electron application's fuses with the measurement's own reader, so
/// the platform suite records what `ElectronFuses` decides for the real desktop client without starting it.
enum ElectronFuseProbe {
    /// The recorded state of the framework binary at `path`: `closed`, `runnableAsNode` or `unreadable`, with whether
    /// the file exists, so an absent framework is never mistaken for an unreadable wire.
    static func read(path: String) -> [String: String] {
        let url = URL(filePath: path)
        let exists = FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        let state =
            switch ElectronFuses.read(frameworkBinary: url) {
            case .closed: "closed"
            case .runnableAsNode: "runnableAsNode"
            case .unreadable: "unreadable"
            }
        return ["path": path, "exists": String(exists), "fuses": state]
    }
}
