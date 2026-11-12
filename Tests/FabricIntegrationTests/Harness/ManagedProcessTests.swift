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

    /// A host's environment is the test process's with the spec's variables over it, so a quiet run's
    /// `FABRIC_SIGNPOSTS=off` reaches every `FabricHost` the harness launches, and a test that proves signposts can turn
    /// them back on for its own host.
    @Test func hostEnvironmentInheritsTheSignpostSwitchAndTheSpecWins() {
        // Arrange
        let parent = ["FABRIC_SIGNPOSTS": "off", "HOME": "/Users/someone"]
        let plain = ProcessSpec(name: "host", executable: URL(filePath: "/bin/true"), logFile: URL(filePath: "/dev/null"))
        let signposting = ProcessSpec(
            name: "host", executable: URL(filePath: "/bin/true"), environment: ["FABRIC_SIGNPOSTS": "on"],
            logFile: URL(filePath: "/dev/null"))

        // Act
        let inherited = plain.childEnvironment(inheriting: parent)
        let overridden = signposting.childEnvironment(inheriting: parent)

        // Assert
        #expect(inherited == parent)
        #expect(overridden == ["FABRIC_SIGNPOSTS": "on", "HOME": "/Users/someone"])
    }

    /// A launched process sees the test process's own `FABRIC_SIGNPOSTS` (`off` under the machine queue, unset under a
    /// bare run), as a host started this way reads it for its signposters.
    @Test func launchedProcessSeesTheTestProcessSignpostSwitch() async throws {
        // Arrange
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "managed-process")
        let expected = ProcessInfo.processInfo.environment["FABRIC_SIGNPOSTS"].map { "set:\($0)" } ?? "unset"
        let spec = ProcessSpec(
            name: "switch-reader", executable: URL(filePath: "/bin/sh"),
            arguments: ["-c", #"if [ "${FABRIC_SIGNPOSTS+x}" = x ]; then echo "set:$FABRIC_SIGNPOSTS"; else echo unset; fi"#],
            logFile: directory.appending(path: "switch-reader.log"), input: .commands, output: .lines)
        let process = try ManagedProcess.launch(spec)

        // Act
        let exit = await process.exited()
        var streamed: [String] = []
        for await line in process.lines {
            streamed.append(line)
        }

        // Assert
        #expect(exit == .exited(0))
        #expect(streamed == [expected])
    }
}
