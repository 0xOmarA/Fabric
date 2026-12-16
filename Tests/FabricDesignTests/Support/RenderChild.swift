import FabricTestScratch
import Foundation

/// Theme and reading direction are process-wide. Run those checks using this same test bundle,
/// before other tests can observe a different theme or AppKit can cache the layout direction.
enum RenderChild: String {
    case theme = "ThemeWindowRendersChild"
    case rightToLeft = "ShellRightToLeftChild"

    private static let key = "FABRIC_RENDER_CHILD"

    var isRunning: Bool {
        ProcessInfo.processInfo.environment[Self.key] == rawValue
    }

    func run() async throws -> RenderChildResult {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--test-bundle-path"), flag + 1 < arguments.count, let helper = arguments.first else {
            throw RenderChildFailure.unsupportedRunner(arguments)
        }
        let bundle = arguments[flag + 1]
        let folder = try TestScratch.newFolder(named: rawValue)
        let logURL = folder.appending(path: "test.log")
        FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = ["--test-bundle-path", bundle, "--filter", rawValue, bundle, "--testing-library", "swift-testing"]
        var environment = ProcessInfo.processInfo.environment
        environment[Self.key] = rawValue
        if self == .rightToLeft {
            process.arguments?.append(contentsOf: ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"])
        }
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
        return RenderChildResult(status: status, log: (try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
    }
}

struct RenderChildResult: Sendable {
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

/// The test helper must identify its bundle to run the child checks.
enum RenderChildFailure: Error {
    /// The process was not started by the Swift Testing helper with `--test-bundle-path`.
    case unsupportedRunner([String])
}
