import FabricCore
import Foundation

/// A host's own unified-log records (backbone 7.1: every Fabric process logs under the bundle identifier), read with
/// `/usr/bin/log show`: the observation of what only the host itself sees, such as a write its fenced writer refused.
///
/// No event carries a write the fenced writer refused (the lease's `yielding(fenced)` state says only that the lease
/// ended fenced), so that write of BB-A3 is observed here; this is a weaker oracle than an event, and the tests that
/// use it say so.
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
