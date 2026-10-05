import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `Tooling.run` keeps what a child writes to its temporary folder inside the test's scratch scope, so a nested
/// `swift package` leaves no lock file or `TemporaryDirectory.*` folder in the per-user temporary folder.
@Suite(.scratchDirectory)
struct ToolingSupportTests {
    /// A child that is not told a temporary folder gets one inside the test's scratch scope, where the scope
    /// deletes it when the test ends, and not the test process's own folder.
    @Test func childTemporaryFolderIsInsideTheTestScratchScope() throws {
        // Arrange
        let scope = try TestScratch.folder().path(percentEncoded: false)

        // Act
        let result = try Tooling.run(URL(filePath: "/bin/sh"), arguments: ["-c", "printf %s \"$TMPDIR\""])
        let folder = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFolder = try URL(filePath: folder).resourceValues(forKeys: [.isDirectoryKey]).isDirectory

        // Assert
        #expect(result.status == 0)
        #expect(folder.hasPrefix(scope))
        #expect(isFolder == true)
    }

    /// A caller that names `TMPDIR` itself (a run of the runner script under test) keeps its own value.
    @Test func callerChosenTemporaryFolderOverridesTheScopeFolder() throws {
        // Arrange
        let chosen = try TestScratch.newFolder(named: "chosen").path(percentEncoded: false)

        // Act
        let result = try Tooling.run(
            URL(filePath: "/bin/sh"), arguments: ["-c", "printf %s \"$TMPDIR\""], environment: ["TMPDIR": chosen])

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput == chosen)
    }
}
