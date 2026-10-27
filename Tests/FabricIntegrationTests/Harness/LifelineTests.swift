import Darwin
import Foundation
import Testing

import FabricTestHarness

/// Acceptance tests of the lifelines (ES 1.13.1): whatever happens to a test (it crashes, it is killed at any
/// moment, it is cancelled while its server starts), the processes the harness started go with it, and a
/// server's slot goes back only once the server is gone.
struct LifelineTests {
    /// A child test process starts a server, a nio peer and a proxy, reports every process they consist of (the
    /// server, its lifeline reader and the reader's `cat`, the peer, the proxy) and kills itself with `SIGKILL`;
    /// the parent then waits for every one of them to disappear.
    @Test func crashedTestLeavesNoServerOrPeer() async throws {
        // Arrange
        let expectedExit = ExitTest.Condition.signal(SIGKILL)

        // Act
        let result = await #expect(processExitsWith: expectedExit, observing: [\.standardOutputContent]) {
            let started = try await CrashingChild.startServerPeerAndProxy()
            CrashingChild.reportProcesses(of: started)
            withExtendedLifetime(started) {
                CrashingChild.killItselfNow()
            }
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let processes = CrashingChild.processes(in: output)
        try await eventually("every process of the crashed test to be gone", timeout: .seconds(30)) {
            (processes ?? []).allSatisfy { ProcessStatus.of($0) == .gone }
        }

        // Assert
        #expect((processes ?? []).count >= 5, "processes before the crash: \(String(describing: processes))")
        #expect((processes ?? []).allSatisfy { ProcessStatus.of($0) == .gone })
    }

    /// A tuwunel whose lifeline closes the moment it was launched, before it handles any signal, is gone: the
    /// lifeline's signal must not be one that a program started as a background job of a shell ignores. It ends
    /// by `SIGTERM` (before its handler is installed), by its own shutdown, or by `SIGKILL` when that shutdown
    /// outlasts the grace period on an overloaded machine.
    @Test func serverWhoseLifelineClosesAsItLaunchesIsGone() async throws {
        // Arrange
        let folder = try LeftoverProcesses.freshFolder("lifeline-launch")
        let configuration = folder.appending(path: "tuwunel.toml", directoryHint: .notDirectory)
        try CrashingChild.minimalConfiguration(database: folder.appending(path: "db", directoryHint: .isDirectory))
            .write(to: configuration, atomically: true, encoding: .utf8)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "tuwunel", executable: HarnessEnvironment.current.tuwunel,
                arguments: ["-c", configuration.path(percentEncoded: false)],
                logFile: folder.appending(path: "tuwunel.log", directoryHint: .notDirectory), input: .lifeline))

        // Act
        process.closeInput()
        let exit = await process.waitForExit(timeout: .seconds(20))
        let servers = LeftoverProcesses.servers(in: folder)
        LeftoverProcesses.discard(folder, when: servers.isEmpty)

        // Assert
        #expect(
            [.signaled(SIGTERM), .exited(0), .signaled(SIGKILL)].contains(exit), "exit: \(String(describing: exit))")
        #expect(servers.isEmpty)
    }

    /// A program that ignores `SIGTERM` and `SIGINT` is ended with `SIGKILL` once its lifeline closes.
    @Test func programIgnoringTerminationEndsWithSigkillOnceItsLifelineCloses() async throws {
        // Arrange
        let folder = try LeftoverProcesses.freshFolder("lifeline-stubborn")
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "stubborn", executable: URL(filePath: "/bin/sh"),
                arguments: ["-c", "trap '' TERM INT; echo ready; while :; do sleep 0.05; done"],
                logFile: folder.appending(path: "stubborn.log", directoryHint: .notDirectory), input: .lifeline,
                output: .lines))
        try await eventually("the program to ignore its signals") { process.output.lines == ["ready"] }

        // Act
        process.closeInput()
        let exit = await process.waitForExit(timeout: .seconds(20))
        LeftoverProcesses.discard(folder, when: exit != nil)

        // Assert
        #expect(exit == .signaled(SIGKILL))
    }

    /// A process started with the default input (no commands to read) runs under the lifeline as well, so it ends
    /// once its lifeline closes instead of running until someone kills it.
    @Test func processStartedWithTheDefaultInputEndsOnceItsLifelineCloses() async throws {
        // Arrange
        let folder = try LeftoverProcesses.freshFolder("lifeline-default")
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "ticker", executable: URL(filePath: "/bin/sh"),
                arguments: ["-c", "echo ready; while :; do sleep 0.05; done"],
                logFile: folder.appending(path: "ticker.log", directoryHint: .notDirectory), output: .lines))
        try await eventually("the program to run") { process.output.lines == ["ready"] }

        // Act
        process.closeInput()
        let exit = await process.waitForExit(timeout: .seconds(20))
        LeftoverProcesses.discard(folder, when: exit != nil)

        // Assert
        #expect(exit == .signaled(SIGTERM))
    }
}
