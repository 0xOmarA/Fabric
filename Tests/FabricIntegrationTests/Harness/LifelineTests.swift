import Darwin
import Foundation
import Testing

import FabricTestHarness

/// Acceptance tests of the lifelines (ES 1.13.1): whatever happens to a test (it crashes, it is killed at any
/// moment, it is cancelled while its server starts), the processes the harness started go with it, and a
/// server's slot goes back only once the server is gone.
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
        let result = await #expect(processExitsWith: .signal(SIGKILL), observing: [\.standardOutputContent]) {
            [templatePath = templatePath as String] in
            let started = try await CrashingChild.startServerPeerAndProxy(template: URL(filePath: templatePath, directoryHint: .isDirectory))
            CrashingChild.reportProcesses(of: started)
            withExtendedLifetime(started) {
                CrashingChild.killItselfNow()
            }
        }
        let processes = CrashingChild.processes(in: String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)) ?? []
        let exited = await ProcessExitWatch.exits(of: processes)

        // Assert
        #expect(processes.count >= 5, "processes before the crash: \(processes)")
        #expect(exited == Set(processes))
    }

    /// A child test process that `SIGKILL` ends at some moment while it launches a server and, once that listens,
    /// a nio peer and a proxy leaves no process behind, whatever it was doing: right after a launch (before the
    /// program handles any signal), while the program starts, once all of it runs, and at random moments.
    @Test(arguments: LifelineTests.killMoments)
    func killedTestLeavesNoProcessWhateverItWasDoing(at moment: KillMoment) async throws {
        // Arrange
        let folder = try LeftoverProcesses.freshFolder("lifeline-killed")
        let folderPath = folder.path(percentEncoded: false)

        // Act
        let result = await #expect(processExitsWith: .signal(SIGKILL), observing: [\.standardOutputContent]) {
            [folderPath = folderPath as String, moment = moment as KillMoment] in
            let folder = URL(filePath: folderPath, directoryHint: .isDirectory)
            do {
                let launched = try await CrashingChild.launchServerAndPeers(in: folder, killingAt: moment)
                await CrashingChild.waitForTheKill(holding: launched)
            } catch {
                CrashingChild.report(failure: error)
                CrashingChild.killItselfNow()
            }
        }
        let phases = CrashingChild.phases(in: String(decoding: result?.standardOutputContent ?? [], as: UTF8.self))
        try await eventually("every process of the killed test to be gone", timeout: .seconds(30)) {
            LeftoverProcesses.holding(folder).isEmpty
        }
        let leftovers = LeftoverProcesses.holding(folder)
        LeftoverProcesses.discard(folder, when: leftovers.isEmpty)

        // Assert
        #expect(phases.allSatisfy { !$0.hasPrefix(CrashingChild.failedPhase) }, "phases: \(phases)")
        #expect(leftovers.isEmpty, "killed at \(moment.testDescription) in phases \(phases)")
    }

    /// A start whose task is cancelled while the server starts (from the moment it launched to the moment it
    /// answers) stops the half-started server before it gives the slot back, and leaves no process behind. Each
    /// moment is tried several times in a row, since a server that escapes does so in a race with the stop.
    @Test(arguments: [0, 5, 20, 80, 320])
    func startCancelledWhileTheServerStartsLeavesNoServer(cancelAfterMilliseconds milliseconds: Int) async throws {
        // Arrange
        let variant = InstanceVariant(suite: "lifeline-cancel-\(UUID().uuidString.prefix(8).lowercased())")
        try await TuwunelInstance.prepareTemplate(for: variant)
        let folder = try HarnessEnvironment.current.runDirectory().appending(path: variant.suite)
        let attempts = 8
        let pool = HarnessPool(environment: HarnessEnvironment(variables: ["FABRIC_MAX_SERVERS": "\(attempts)"]))

        // Act
        var serversOnceTheSlotWasBack: [Int32] = []
        for _ in 0..<attempts {
            let slot = await pool.acquire()
            let start = Task { try await TuwunelInstance.start(variant, using: slot) }
            try await Task.sleep(for: .milliseconds(milliseconds))
            start.cancel()
            await (try? await start.value)?.stop()
            serversOnceTheSlotWasBack += LeftoverProcesses.servers(in: folder)
        }
        let heldSlots = await pool.heldSlots
        try await eventually("every process of the cancelled starts to be gone", timeout: .seconds(30)) {
            LeftoverProcesses.holding(folder).isEmpty
        }
        let leftovers = LeftoverProcesses.holding(folder)
        LeftoverProcesses.discard(folder, when: leftovers.isEmpty)

        // Assert
        #expect(serversOnceTheSlotWasBack.isEmpty)
        #expect(heldSlots == 0)
        #expect(leftovers.isEmpty)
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
                arguments: ["-c", "echo ready; while :; do sleep 0.05; done"],
                logFile: folder.appending(path: "ticker.log", directoryHint: .notDirectory), output: .lines))
        try await eventually("the program to run") { process.output.lines == ["ready"] }

        // Act
        process.closeInput()
        let exit = await process.exited()
        LeftoverProcesses.discard(folder, when: true)

        // Assert
        #expect(exit == .signaled(SIGTERM))
    }

    /// Kill moments of `killedTestLeavesNoProcessWhateverItWasDoing`: right after each launch and while the
    /// programs start, and four random ones per run over the time a loaded machine takes to launch everything.
    static let killMoments =
        [0, 1, 3, 10, 30, 100, 300].map { KillMoment(anchor: .serverLaunch, milliseconds: $0) }
        + [0, 10, 100, 1000].map { KillMoment(anchor: .peersLaunch, milliseconds: $0) }
        + (0..<4).map { _ in KillMoment(anchor: .childStart, milliseconds: Int.random(in: 0..<5000)) }
}
