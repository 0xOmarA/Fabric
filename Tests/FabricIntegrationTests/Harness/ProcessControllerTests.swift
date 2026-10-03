import Darwin
import Foundation
import Testing

import FabricCore
import FabricTestHarness

/// Tests of the process controller: freezing, killing and arming crash points.
struct ProcessControllerTests {
    /// A shell loop that prints a numbered line every 50 ms, started under a numbered run folder.
    private static func ticker(name: String) async throws -> ProcessSpec {
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "process-controller")
        return ProcessSpec(
            name: name, executable: URL(filePath: "/bin/sh"),
            arguments: ["-c", "i=0; while true; do echo tick $i; i=$((i+1)); sleep 0.05; done"],
            logFile: directory.appending(path: "\(name).log"), output: .lines)
    }

    /// While stopped the process prints nothing; after `resume` it prints again; `kill` ends it with SIGKILL.
    @Test func stoppedProcessPrintsNothingUntilResumedAndKillEndsItWithSigkill() async throws {
        // Arrange
        let controller = try ProcessController.launch(try await Self.ticker(name: "ticker"))
        try await eventually("the first lines") { controller.process.output.lines.count >= 3 }

        // Act
        try await controller.stop()
        let linesWhenStopped = controller.process.output.lines.count
        try await Task.sleep(for: .milliseconds(400))
        let linesAfterWaiting = controller.process.output.lines.count
        try await controller.resume()
        try await eventually("new lines after the resume") { controller.process.output.lines.count > linesAfterWaiting }
        let exit = try await controller.kill()

        // Assert
        #expect(linesAfterWaiting == linesWhenStopped)
        #expect(exit == .signaled(SIGKILL))
        #expect(ProcessStatus.of(controller.process.processIdentifier) == .gone)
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
        _ = await controller.process.waitForExit(timeout: .seconds(10))
        let line = try await eventuallyFinds("the crash-point variable in env's output") {
            () async throws -> String? in controller.process.output.lines.first { $0.hasPrefix("FABRIC_CRASH_POINTS=") }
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
            try await controller.waitForCrash(timeout: .seconds(10))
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
