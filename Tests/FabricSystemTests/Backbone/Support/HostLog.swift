import FabricCore
import Foundation

/// A host's own unified-log records (backbone 7.1: every Fabric process logs under the bundle identifier), read with
/// `/usr/bin/log show`: the observation of what only the host itself sees, such as a write its fenced writer refused.
///
/// The runtime does not publish a lease's end reason as an ownership state yet (`OwnershipState.yielding` is only
/// logged), so the fence of BB-A3 is observed here; this is a weaker oracle than an event, and the tests that use it
/// say so.
enum HostLog {
    /// The messages of process `pid` in the last `window` whose text contains `fragment`.
    static func messages(of pid: Int32, containing fragment: String, window: Duration = .seconds(900)) throws -> [String] {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/log")
        process.arguments = [
            "show", "--style", "compact", "--last", "\(window.components.seconds)s", "--predicate",
            "processID == \(pid) AND subsystem == \"\(BuildIdentity.bundleIdentifier)\"",
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.contains(fragment) }
    }
}
