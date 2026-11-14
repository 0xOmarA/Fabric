import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Only test support asks the system for a darwin role: xnu's private `PRIO_DARWIN_ROLE`, which the public SDK leaves
/// out, gives a test process the frontmost application's role so its main thread's class takes effect
/// (FabricTestBeeps' `FabricTestMainThread.h`). Nothing in the app may name it. The walk finds with `grep` every line
/// under `Sources` outside FabricTestBeeps that names it, as the constant, as FabricTestBeeps' own name for it, or as
/// its value in a `setpriority` call, comments included, and reports each by file and line.
@Suite(.scratchDirectory)
struct DarwinRoleGuardTests {
    /// The test-support target that alone may name the role.
    static let testSupport = "Sources/FabricTestBeeps/"
    /// What a line naming the role contains, as `grep -E` reads it.
    static let naming = #"PRIO_DARWIN_ROLE|FabricDarwinRole|setpriority[[:space:]]*\([[:space:]]*6[[:space:]]*,"#

    /// Every line under `root/Sources` outside the test-support target that names the role, as `path:line`.
    static func namings(under root: URL) async throws -> [String] {
        let result = try await Tooling.run(URL(filePath: "/usr/bin/grep"), arguments: ["-rnE", naming, "Sources"], currentDirectory: root)
        guard result.status <= 1 else {
            throw ToolingError.scratchSetupFailed("grep: \(result.standardError)")
        }
        return result.standardOutput.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, !parts[0].hasPrefix(testSupport) else {
                return nil
            }
            return "\(parts[0]):\(parts[1])"
        }
    }

    /// No source outside FabricTestBeeps names the role, and FabricTestBeeps still does, so the walk reads the sources
    /// it means to.
    @Test func noSourceOutsideTestSupportNamesTheDarwinRole() async throws {
        // Arrange
        let root = Tooling.repositoryRoot
        let support = try String(contentsOf: root.appending(path: "Sources/FabricTestBeeps/FabricTestMainThread.m"), encoding: .utf8)

        // Act
        let found = try await Self.namings(under: root)

        // Assert
        #expect(found == [], "\(found.joined(separator: "\n"))")
        #expect(support.contains("setpriority(FabricDarwinRole, 0, FabricDarwinRoleFocalUI)"))
    }

    /// Each spelling of the role in an app source, in code or in a comment, is reported by file and line; the same in
    /// the test-support target is not.
    @Test func plantedNamingsOfTheRoleAreReportedByFileAndLine() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "roles")
        let planted = root.appending(path: "Sources/FabricUI/Planted", directoryHint: .isDirectory)
        let support = root.appending(path: "Sources/FabricTestBeeps", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try """
            let role = PRIO_DARWIN_ROLE
            let quiet = 0
            _ = setpriority( 6 , 0, 1)
            // FabricDarwinRole, named in a comment
            _ = setpriority(16, 0, 1)
            """.write(to: planted.appending(path: "Roles.swift"), atomically: true, encoding: .utf8)
        try "setpriority(FabricDarwinRole, 0, 1); // PRIO_DARWIN_ROLE\n".write(
            to: support.appending(path: "Role.m"), atomically: true, encoding: .utf8)

        // Act
        let found = try await Self.namings(under: root)

        // Assert
        #expect(found.sorted() == [
            "Sources/FabricUI/Planted/Roles.swift:1", "Sources/FabricUI/Planted/Roles.swift:3", "Sources/FabricUI/Planted/Roles.swift:4",
        ], "\(found)")
    }
}
