import Foundation
import Testing

import FabricTestHarness

/// Tests of how a managed process's standard output reaches its line buffer.
struct ManagedProcessTests {
    /// Foundation releases a `Process`, and the pipe it was handed, once the child exits; the read end must
    /// outlive that release, or whatever the handler had not read yet is lost and the stream never ends. A
    /// background job that writes after its parent exited makes the lost bytes certain instead of a race.
    @Test func outputWrittenAfterTheChildExitedReachesTheLinesAndTheStreamEnds() async throws {
        // Arrange
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "managed-process")
        let go = directory.appending(path: "go")
        let spec = ProcessSpec(
            name: "late-writer", executable: URL(filePath: "/bin/sh"),
            arguments: [
                "-c", "echo early; (until [ -e \"$1\" ]; do sleep 0.01; done; echo late) & exit 0", "late-writer",
                go.path(),
            ],
            logFile: directory.appending(path: "late-writer.log"), output: .lines)
        let process = try ManagedProcess.launch(spec)
        let exit = await process.waitForExit(timeout: .seconds(10))

        // Act
        FileManager.default.createFile(atPath: go.path(), contents: nil)
        try await eventually("the end of the late writer's output") { process.output.isClosed }

        // Assert
        #expect(exit == .exited(0))
        #expect(process.output.lines == ["early", "late"])
    }
}
