import Foundation
import Testing

import FabricTestHarness

/// Tests of how a managed process's standard output reaches its line buffer.
struct ManagedProcessTests {
    /// Foundation releases a `Process`, and the pipe it was handed, once the child exits; the read end must
    /// outlive that release, or whatever the handler had not read yet is lost and the stream never ends. A
    /// background job that writes only once the harness closed the input at the exit makes the lost bytes certain
    /// instead of a race: it keeps a copy of the input and prints `late` at its end of file.
    @Test func outputWrittenAfterTheChildExitedReachesTheLinesAndTheStreamEnds() async throws {
        // Arrange
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "managed-process")
        let spec = ProcessSpec(
            name: "late-writer", executable: URL(filePath: "/bin/sh"),
            arguments: ["-c", "exec 3<&0; echo early; (cat <&3 >/dev/null; echo late) & exit 0"],
            logFile: directory.appending(path: "late-writer.log"), input: .commands, output: .lines)
        let process = try ManagedProcess.launch(spec)

        // Act
        let exit = await process.exited()
        var streamed: [String] = []
        for await line in process.lines {
            streamed.append(line)
        }

        // Assert
        #expect(exit == .exited(0))
        #expect(streamed == ["early", "late"])
        #expect(process.output.isClosed)
    }
}
