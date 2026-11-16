import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Every test read of a store by the system's `sqlite3` goes through FabricTestHarness's `StoreToolRead`, which waits
/// for a lock the app holds for a moment and reports one held longer: a read-only `sqlite3` without the wait gave up at
/// once beside a running agent ("database is locked (5)", `BundledAgentTests/agentRunsDataJobInChunksToItsEnd`,
/// 2026-11-16). The walk finds with `grep`, in every Swift file under `Tests` and `Sources` but `StoreToolRead.swift`,
/// each line that outside a comment names the tool's read-only flag, `-readonly`, the way a call passes it.
@Suite(.scratchDirectory)
struct StoreToolReadGuardTests {
    /// The one file that may pass the flag.
    static let reader = "Sources/FabricTestHarness/Support/StoreToolRead.swift"
    /// The flag as a call passes it: in an argument list (`"-readonly"`) or in a command line (`sqlite3 -readonly`).
    static let flag = #""-readonly"|sqlite3 +-readonly"#

    /// Every line under `root` that passes the flag outside the reader, as `path:line`.
    static func readersOutsideTheHelper(under root: URL) async throws -> [String] {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/grep"), arguments: ["-rnE", "--include=*.swift", flag, "Tests", "Sources"], currentDirectory: root)
        guard result.status <= 1 else {
            throw ToolingError.scratchSetupFailed("grep: \(result.standardError)")
        }
        let pattern = try Regex(flag)
        return result.standardOutput.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, String(parts[0]) != reader, String(parts[0]) != "Tests/FabricToolingTests/StoreToolReadGuardTests.swift"
            else {
                return nil
            }
            let code = parts[2].components(separatedBy: "///").first?.components(separatedBy: "// ").first ?? ""
            return code.contains(pattern) ? "\(parts[0]):\(parts[1])" : nil
        }
    }

    /// No test reads a store with `sqlite3 -readonly` but through `StoreToolRead`.
    @Test func everyReadOnlyStoreReadGoesThroughTheHelper() async throws {
        // Arrange
        let root = Tooling.repositoryRoot

        // Act
        let found = try await Self.readersOutsideTheHelper(under: root)

        // Assert
        #expect(found.isEmpty, "read sqlite3 -readonly through StoreToolRead, which waits for the app's lock: \(found)")
    }

    /// The walk finds an argument list and a command line that pass the flag, and leaves a comment that names it.
    @Test func theWalkFindsTheFlagInCallsAndNotInComments() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "planted")
        let folder = root.appending(path: "Tests/PlantedTests", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let planted = """
            let a = try ToolRun.require("/usr/bin/sqlite3", ["-readonly", store, query])
            let b = shell("sqlite3 -readonly \\(store) 'SELECT 1'")
            /// read with `sqlite3 -readonly` through StoreToolRead
            let c = try StoreToolRead.values(of: query, in: store)

            """
        try planted.write(to: folder.appending(path: "Planted.swift"), atomically: true, encoding: .utf8)

        // Act
        let found = try await Self.readersOutsideTheHelper(under: root)

        // Assert
        #expect(found == ["Tests/PlantedTests/Planted.swift:1", "Tests/PlantedTests/Planted.swift:2"])
    }
}
