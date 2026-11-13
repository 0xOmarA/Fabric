import AppKit
import FabricCore
import FabricPlatform
import FabricRuntime
import Foundation
import Testing

/// Holder confirmation before escalation (backbone 3.3, PN 1.3.3): only this bundle's executable started with the agent
/// argument is the headless role, the same executable started without one is a UI role, anything else is unconfirmed
/// and a pid that is gone is not running, all read from the kernel, since the headless role is no application
/// LaunchServices knows; `terminate` sends `SIGTERM`.
struct RunningProcessProbeTests {
    /// The classification table of executable and arguments, by the rule `main.swift` chooses its role with.
    @Test func classificationRequiresThisExecutableAndTheAgentArgument() {
        // Arrange
        let fabric = URL(filePath: "/Applications/Fabric.app/Contents/MacOS/Fabric")
        let other = URL(filePath: "/Applications/Other.app/Contents/MacOS/Other")
        let path = fabric.path(percentEncoded: false)
        let cases: [(URL?, [String])] = [
            (fabric, [path, LaunchRole.agentArgument]), (fabric, [path]), (fabric, [path, "-NSDocumentRevisionsDebugMode", "YES"]),
            (fabric, [path, "--role=agent"]), (other, [path, LaunchRole.agentArgument]), (nil, [path, LaunchRole.agentArgument]),
        ]

        // Act
        let classified = cases.map { ProcessClassification.classify(executable: $0.0, arguments: $0.1, expected: fabric) }

        // Assert
        #expect(classified == [.headlessRole, .uiRole, .uiRole, .unconfirmed, .unconfirmed, .unconfirmed])
    }

    /// A process LaunchServices does not know, as the headless role is, is recognised from the kernel: started with the
    /// agent argument it is the headless role, and the same executable without it is a UI role.
    @Test func aProcessLaunchServicesDoesNotKnowIsRecognisedByItsExecutableAndArguments() async throws {
        // Arrange
        let probe = RunningProcessProbe(executable: ProbeChild.shell)
        let agent = try ProbeChild.startWaiting(arguments: [LaunchRole.agentArgument])
        let interface = try ProbeChild.startWaiting(arguments: [])
        defer {
            agent.process.terminate()
            interface.process.terminate()
        }
        let unknown = NSRunningApplication(processIdentifier: agent.process.processIdentifier) == nil

        // Act
        let agentRole = await probe.identify(pid: agent.process.processIdentifier)
        let interfaceRole = await probe.identify(pid: interface.process.processIdentifier)

        // Assert
        #expect(unknown)
        #expect(agentRole == .headlessRole)
        #expect(interfaceRole == .uiRole)
    }

    /// The kernel's answer for a process is its executable's path and the arguments it was started with.
    @Test func theKernelGivesAProcesssExecutableAndArguments() throws {
        // Arrange
        let child = try ProbeChild.startWaiting(arguments: [LaunchRole.agentArgument])
        defer { child.process.terminate() }

        // Act
        let path = ProcessKernel.executablePath(of: child.process.processIdentifier)
        let arguments = ProcessKernel.arguments(of: child.process.processIdentifier)

        // Assert
        #expect(path == ProbeChild.shell.path(percentEncoded: false))
        #expect(arguments == [ProbeChild.shell.path(percentEncoded: false), "-c", ProbeChild.waiting, LaunchRole.agentArgument])
    }

    /// A live process of another executable is unconfirmed, and after it exits it is not running.
    @Test func liveForeignProcessIsUnconfirmedAndAnExitedOneIsNotRunning() async throws {
        // Arrange
        let probe = RunningProcessProbe(executable: URL(filePath: "/Applications/Fabric.app/Contents/MacOS/Fabric"))
        let child = try ProbeChild.start()

        // Act
        let alive = await probe.identify(pid: child.processIdentifier)
        child.terminate()
        child.waitUntilExit()
        let gone = await probe.identify(pid: child.processIdentifier)

        // Assert
        #expect(alive == .unconfirmed)
        #expect(gone == .notRunning)
    }

    /// `terminate` ends the process with `SIGTERM`.
    @Test func terminateSendsSigterm() async throws {
        // Arrange
        let probe = RunningProcessProbe(executable: URL(filePath: "/Applications/Fabric.app/Contents/MacOS/Fabric"))
        let child = try ProbeChild.start()

        // Act
        await probe.terminate(pid: child.processIdentifier)
        child.waitUntilExit()

        // Assert
        #expect(child.terminationReason == .uncaughtSignal)
        #expect(child.terminationStatus == SIGTERM)
    }
}

/// Child processes that are no application.
enum ProbeChild {
    /// The shell the waiting children run.
    static let shell = URL(filePath: "/bin/bash")
    /// What a waiting child runs: it reads a line from a pipe nobody writes, so it waits without a process of its own.
    static let waiting = "read line"

    /// Starts `/bin/sleep 60`.
    static func start() throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        return process
    }

    /// Starts `/bin/bash -c "read line"` followed by `arguments`, waiting on a pipe kept open with it.
    static func startWaiting(arguments: [String]) throws -> WaitingChild {
        let process = Process()
        let input = Pipe()
        process.executableURL = shell
        process.arguments = ["-c", waiting] + arguments
        process.standardInput = input
        try process.run()
        return WaitingChild(process: process, input: input)
    }
}

/// A waiting child and the pipe it reads.
struct WaitingChild {
    /// The child.
    let process: Process
    /// Its standard input, open until the test ends.
    let input: Pipe
}
