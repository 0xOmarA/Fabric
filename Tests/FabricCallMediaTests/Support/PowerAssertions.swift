import FabricTestScratch
import Foundation

/// The power assertions macOS lists for this test process, read from `pmset -g assertions`: the operating
/// system's own record of `ProcessInfo.beginActivity`, so the release check does not trust the engine's word.
enum PowerAssertions {
    /// The assertion types (`PreventUserIdleSystemSleep`, ...) `pmset -g assertions` lists for this process
    /// under the name `reason`, sorted.
    static func held(named reason: String) throws -> [String] {
        let folder = try TestScratch.newFolder(named: "pmset")
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/pmset")
        process.arguments = ["-g", "assertions"]
        process.environment = ["TMPDIR": folder.path()]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let owner = "pid \(ProcessInfo.processInfo.processIdentifier)("
        let name = " named: \"\(reason)\""
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            .filter { $0.contains(owner) && $0.contains(name) }
            .compactMap { line in line.components(separatedBy: name).first?.split(separator: " ").last.map(String.init) }
            .sorted()
    }
}
