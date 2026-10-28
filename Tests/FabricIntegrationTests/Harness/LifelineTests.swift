import Darwin
import Foundation
import Testing

import FabricTestHarness

/// Acceptance tests of the lifelines (ES 1.13.1): whatever happens to a test (it crashes, its lifeline closes
/// while a server launches, a program it started ignores termination), the processes the harness started go with it.
struct LifelineTests {
    /// A child test process starts a server (from the template this process built, so the child builds none), a nio
    /// peer and a proxy, reports every process they consist of (the server, its lifeline reader and the reader's
    /// `cat`, the peer, the proxy) and kills itself with `SIGKILL`; every one of them then exits, which this process
    /// observes as kernel exit events. This is the lifeline's one real-kill test.
    @Test func crashedTestLeavesNoServerOrPeer() async throws {
        // Arrange
        let template = try await TuwunelInstance.prepareTemplate(for: CrashingChild.variant(database: .freshTemplate))
        let templatePath = template.path(percentEncoded: false)

        // Act
        let result = await #expect(processExitsWith: .signal(SIGKILL), observing: [\.standardOutputContent, \.standardErrorContent]) {
            [templatePath = templatePath as String] in
            do {
                let started = try await CrashingChild.startServerPeerAndProxy(template: URL(filePath: templatePath, directoryHint: .isDirectory))
                CrashingChild.reportProcesses(of: started)
                withExtendedLifetime(started) {
                    CrashingChild.killItselfNow()
                }
            } catch {
                CrashingChild.report(failure: error)
                CrashingChild.killItselfNow()
            }
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let processes = CrashingChild.processes(in: output) ?? []
        let exited = await ProcessExitWatch.exits(of: processes)

        // Assert
        let childErrors = String(decoding: (result?.standardErrorContent ?? []).suffix(2000), as: UTF8.self)
        #expect(CrashingChild.phases(in: output).isEmpty, "the child failed to start: \(CrashingChild.phases(in: output))")
        #expect(processes.count >= 5, "processes before the crash: \(processes); the child's standard error ends: \(childErrors)")
        #expect(exited == Set(processes))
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
        let exit = await process.exited()
        let servers = LeftoverProcesses.servers(in: folder)
        LeftoverProcesses.discard(folder, when: servers.isEmpty)

        // Assert
        #expect(
            [.signaled(SIGTERM), .exited(0), .signaled(SIGKILL)].contains(exit), "exit: \(String(describing: exit))")
        #expect(servers.isEmpty)
    }

    /// A program that ignores `SIGTERM` and `SIGINT` is ended with `SIGKILL` once its lifeline closes. The program runs
    /// with no grace, so the wrapper escalates at once instead of after the production grace; the default spec's grace
    /// is checked where the wrapper is rendered (`ProcessIOTests`).
    @Test func programIgnoringTerminationEndsWithSigkillOnceItsLifelineCloses() async throws {
        // Arrange
        let folder = try LeftoverProcesses.freshFolder("lifeline-stubborn")
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "stubborn", executable: URL(filePath: "/bin/sh"),
                arguments: ["-c", "trap '' TERM INT; echo ready; exec sleep 86400"],
                logFile: folder.appending(path: "stubborn.log", directoryHint: .notDirectory), input: .lifeline,
                output: .lines, lifelineGrace: .immediate))
        let ready = await process.output.firstLine { $0 == "ready" }

        // Act
        process.closeInput()
        let exit = await process.exited()
        LeftoverProcesses.discard(folder, when: true)

        // Assert
        #expect(ready == .found("ready"))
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
                arguments: ["-c", "echo ready; exec sleep 86400"],
                logFile: folder.appending(path: "ticker.log", directoryHint: .notDirectory), output: .lines))
        let ready = await process.output.firstLine { $0 == "ready" }

        // Act
        process.closeInput()
        let exit = await process.exited()
        LeftoverProcesses.discard(folder, when: true)

        // Assert
        #expect(ready == .found("ready"))
        #expect(exit == .signaled(SIGTERM))
    }
}
