import FabricTestScratch
import Foundation

/// The child process of the theme renders (`ThemeWindowRendersChild`): this test bundle started again through the same
/// Swift Testing helper, told by its environment that it is the child.
///
/// The running theme is a property of the process, not of a window: every drawing reads `RunningTheme.shared` when it
/// resolves a theme colour (`FabricTheme.current`). The theme renders switch it to Harbour and Meadow to prove a chosen
/// theme redraws every open window in place, so in the process of any other design suite they would make that suite's
/// pictures green or blue whenever they ran beside it or before it: two runs of the design bundle in one process drew
/// 254 pictures differently (2026-11-23). In a process of their own they reach no other picture, whatever the runner
/// groups or orders.
enum ThemeChild {
    /// The environment value that marks the child.
    nonisolated static let variable = "FABRIC_THEME_RENDER_CHILD"

    /// Whether this process is the child.
    nonisolated static var isChild: Bool {
        ProcessInfo.processInfo.environment[variable] == "1"
    }

    /// Runs the child's theme renders until the child exits, its renders written where this process writes its own
    /// (the same environment); its exit status and what it printed, kept in a scratch folder as `theme-child.log`. The
    /// exit is awaited through the process's termination handler, which is set before the child starts.
    static func run() async throws -> ThemeChildEnd {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--test-bundle-path"), flag + 1 < arguments.count, let helper = arguments.first else {
            throw ThemeChildFailure.unsupportedRunner(arguments)
        }
        let bundle = arguments[flag + 1]
        let folder = try TestScratch.newFolder(named: "theme-child")
        let logURL = folder.appending(path: "theme-child.log")
        FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = ["--test-bundle-path", bundle, "--filter", "ThemeWindowRendersChild", bundle, "--testing-library", "swift-testing"]
        var environment = ProcessInfo.processInfo.environment
        environment[variable] = "1"
        environment["FABRIC_PENDING_WAITS"] = nil
        process.environment = environment
        process.standardOutput = log
        process.standardError = log
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { ended in
                continuation.resume(returning: ended.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        try log.close()
        return ThemeChildEnd(status: status, log: (try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
    }
}

/// How the theme child ended.
struct ThemeChildEnd: Sendable {
    /// Its exit status: 0 when every test of the child passed.
    let status: Int32
    /// What it printed.
    let log: String

    /// The child's issue lines and the tests it ran, for a failure's message.
    var summary: String {
        log.split(separator: "\n").filter { $0.contains("recorded an issue") || $0.contains("Test run with") || $0.contains("passed after") }
            .joined(separator: "\n")
    }
}

/// Why the theme child could not start.
enum ThemeChildFailure: Error {
    /// The process was not started by the Swift Testing helper with `--test-bundle-path`.
    case unsupportedRunner([String])
}
