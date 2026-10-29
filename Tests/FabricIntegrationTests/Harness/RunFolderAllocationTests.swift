import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

import FabricTestHarness

/// Tests of the numbered folders processes allocate in a shared run folder (ES 1.13.1).
@Suite(.scratchDirectory) struct RunFolderAllocationTests {
    /// A process that shares its run folder with another (an exit-test child and its parent) skips the numbers the
    /// other created, so it never starts a server in a folder another process left behind.
    @Test func numberedFolderSkipsOnesAnotherProcessCreated() async throws {
        // Arrange
        let run = try TestScratch.newFolder(named: "shared-run")
        try FileManager.default.createDirectory(at: run.appending(path: "lifeline/0"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: run.appending(path: "lifeline/1"), withIntermediateDirectories: true)
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_RUN_DIR": run.path(percentEncoded: false)]))

        // Act
        let first = try await pool.allocateDirectory(suite: "lifeline")
        let second = try await pool.allocateDirectory(suite: "lifeline")

        // Assert
        #expect(first.lastPathComponent == "2")
        #expect(second.lastPathComponent == "3")
    }
}
