import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Where the platform checks put the folders of their artefacts: under the run folder `scripts/test.sh` collects
/// from, and otherwise in the scope of the running test, never loose in the test process's own scratch folder.
@Suite(.scratchDirectory) struct RunFolderTests {
    /// Started by the runner, an artefact folder is `<run>/<label>`, where the runner script reads it.
    @Test func runFolderUnderTheRunnerIsNamedInsideTheRunFolder() throws {
        // Arrange
        let run = URL(filePath: "/run/20261006-000000-1", directoryHint: .isDirectory)

        // Act
        let folder = try Repository.runFolder(named: "platform-facts", runner: run)

        // Assert
        #expect(folder.path(percentEncoded: false) == "/run/20261006-000000-1/platform-facts/")
    }

    /// On its own, each artefact folder is a new, existing folder inside the test's scope, so two checks never
    /// share one and the scope deletes both.
    @Test func runFolderWithoutTheRunnerIsANewFolderInTheTestScope() throws {
        // Arrange
        let scope = try TestScratch.folder().path(percentEncoded: false)

        // Act
        let first = try Repository.runFolder(named: "driver", runner: nil)
        let second = try Repository.runFolder(named: "driver", runner: nil)
        let firstIsFolder = try first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory

        // Assert
        #expect(first.path(percentEncoded: false).hasPrefix(scope))
        #expect(second.path(percentEncoded: false).hasPrefix(scope))
        #expect(first != second)
        #expect(firstIsFolder == true)
    }
}
