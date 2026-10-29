import Darwin
import Foundation
import Testing

import FabricCore
import FabricTestHarness

/// Tests of the process controller: freezing, killing and arming crash points.
struct ProcessControllerTests {
    /// `cat` reading commands under a numbered run folder: it prints each line it is sent, so it only ever prints
    /// on demand.
    private static func echo(name: String) async throws -> ProcessSpec {
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "process-controller")
        return ProcessSpec(
            name: name, executable: URL(filePath: "/bin/cat"), logFile: directory.appending(path: "\(name).log"),
            input: .commands, output: .lines)
    }

    /// `stop` returns once the kernel reports the process stopped; a line sent while it is stopped stays in its input
    /// and comes back after `resume`; `kill` ends it with `SIGKILL` and it is gone from the process table.
    @Test func stoppedProcessKeepsItsInputUntilResumedAndKillEndsItWithSigkill() async throws {
        // Arrange
        let controller = try ProcessController.launch(try await Self.echo(name: "echo"))
        try controller.process.send(line: "before")
        let before = await controller.process.output.firstLine { $0 == "before" }

        // Act
        try await controller.stop()
        let statusWhenStopped = ProcessStatus.of(controller.process.processIdentifier)
        try controller.process.send(line: "while stopped")
        try await controller.resume()
        let afterResume = await controller.process.output.firstLine(from: 1) { _ in true }
        let exit = await controller.kill()

        // Assert
        #expect(before == .found("before"))
        #expect(statusWhenStopped == .stopped)
        #expect(afterResume == .found("while stopped"))
        #expect(exit == .signaled(SIGKILL))
        #expect(ProcessStatus.of(controller.process.processIdentifier) == .gone)
    }

    /// A process frozen and let run several times in a row (as `QuietStop` does until the host holds no lock) is
    /// reported stopped after every stop and running after every resume, and keeps every line sent while frozen.
    @Test func repeatedFreezesAreEachAwaitedUntilTheKernelReportsThem() async throws {
        // Arrange
        let controller = try ProcessController.launch(try await Self.echo(name: "refreeze"))
        var statuses: [ProcessStatus] = []

        // Act
        for round in 0..<5 {
            try await controller.stop()
            statuses.append(ProcessStatus.of(controller.process.processIdentifier))
            try controller.process.send(line: "round \(round)")
            try await controller.resume()
            statuses.append(ProcessStatus.of(controller.process.processIdentifier))
        }
        let last = await controller.process.output.firstLine(from: 4) { _ in true }
        await controller.kill()

        // Assert
        #expect(statuses == Array(repeating: [ProcessStatus.stopped, .running], count: 5).flatMap { $0 })
        #expect(last == .found("round 4"))
    }

    /// Armed crash points reach the child's environment in the text `CrashPoints.parse` reads back.
    @Test func armedCrashPointsReachTheChildEnvironmentAndParseBackToTheSameRules() async throws {
        // Arrange
        let rules = [
            CrashPointRule(name: "sync.afterSegment", index: .exactly(2), action: .terminate),
            CrashPointRule(name: "sync.afterParse", index: .any, action: .fail),
        ]
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "process-controller")
        let spec = ProcessSpec(
            name: "env", executable: URL(filePath: "/usr/bin/env"), logFile: directory.appending(path: "env.log"),
            output: .lines)

        // Act
        let controller = try ProcessController.launch(spec, crashPoints: rules)
        let found = await controller.process.output.firstLine { $0.hasPrefix("FABRIC_CRASH_POINTS=") }
        guard case .found(let line) = found else {
            Issue.record("env printed no FABRIC_CRASH_POINTS line: \(found)")
            return
        }
        let parsed = try CrashPoints.parse(String(line.dropFirst("FABRIC_CRASH_POINTS=".count)))

        // Assert
        #expect(line == "FABRIC_CRASH_POINTS=sync.afterSegment(2)=terminate,sync.afterParse=fail")
        #expect(parsed == rules)
    }

    /// A child that exits with a status instead of dying from SIGKILL (a typo in a rule makes it refuse to
    /// run) is reported with its exit, not accepted as a crash.
    @Test func waitForCrashFailsWhenTheChildExitsWithAStatus() async throws {
        // Arrange
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "process-controller")
        let spec = ProcessSpec(
            name: "exits", executable: URL(filePath: "/usr/bin/false"), logFile: directory.appending(path: "exits.log"))
        let controller = try ProcessController.launch(spec)

        // Act
        let failure = await #expect(throws: HarnessFailure.self) {
            try await controller.waitForCrash()
        }

        // Assert
        guard case .processExited(let name, let exit, _) = failure else {
            Issue.record("expected processExited, got \(String(describing: failure))")
            return
        }
        #expect(name == "exits")
        #expect(exit == .exited(1))
    }
}
