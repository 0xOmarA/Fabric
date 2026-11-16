import FabricCore
import FabricTestDoubles
import Foundation
import Testing

/// `CrashPointDriver`: typed rules into `FABRIC_CRASH_POINTS`, and a classified end of the child.
struct CrashPointDriverTests {
    /// The environment value parses back to the rules it was written from.
    @Test func environmentValueRoundTripsThroughTheRuleParser() throws {
        // Arrange
        let rules = [
            CrashPointRule.terminating("sync.afterParse"),
            CrashPointRule.terminating("sync.afterSegment", at: 2),
            CrashPointRule.failing("intent.afterLocalCommit"),
        ]

        // Act
        let value = CrashPointDriver.environmentValue(for: rules)
        let parsed = try CrashPoints.parse(value)

        // Assert
        #expect(value == "sync.afterParse=terminate,sync.afterSegment(2)=terminate,intent.afterLocalCommit=fail")
        #expect(parsed == rules)
    }

    /// A child that kills itself with `SIGKILL` is classified as killed at a crash point.
    @Test func childKilledBySigkillIsClassifiedAsKilledAtCrashPoint() async throws {
        // Arrange
        let launch = CrashLaunch(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", "echo started; kill -KILL $$"],
            rules: [.terminating("sync.afterParse")])

        // Act
        let result = try await CrashPointDriver.run(launch)

        // Assert
        #expect(result.outcome == .killedAtCrashPoint)
        #expect(result.standardOutput == "started\n")
    }

    /// The child sees the rules in its environment, and exits of every status are told apart. The child that dies of a
    /// signal other than `SIGKILL` dies of `SIGTERM`: SIGABRT, SIGSEGV, SIGBUS, SIGILL and SIGTRAP make macOS write a crash
    /// report for the shell on the owner's Mac (18 `bash-…ips` on 2026-11-16 from this test's SIGABRT).
    @Test func childExitsAreClassifiedByStatus() async throws {
        // Arrange
        let echoRules = CrashLaunch(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", "echo \"$FABRIC_CRASH_POINTS\""],
            rules: [.terminating("a.b", at: 1)])
        let refusal = CrashLaunch(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "exit 78"], rules: [])
        let failure = CrashLaunch(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "exit 3"], rules: [])
        let signalled = CrashLaunch(executable: URL(filePath: "/bin/sh"), arguments: ["-c", "kill -TERM $$"], rules: [])

        // Act
        let echoed = try await CrashPointDriver.run(echoRules)
        let refused = try await CrashPointDriver.run(refusal)
        let failed = try await CrashPointDriver.run(failure)
        let terminated = try await CrashPointDriver.run(signalled)

        // Assert
        #expect(echoed.outcome == .completed)
        #expect(echoed.standardOutput == "a.b(1)=terminate\n")
        #expect(refused.outcome == .refusedMalformedRules)
        #expect(failed.outcome == .exited(status: 3))
        #expect(terminated.outcome == .diedOfSignal(SIGTERM))
    }

    /// A program that does not exist is a launch failure naming it.
    @Test func missingProgramIsALaunchFailure() async {
        // Arrange
        let missing = URL(filePath: "/nonexistent/fabric-host")
        let launch = CrashLaunch(executable: missing, rules: [])

        // Act
        let failure = await #expect(throws: CrashDriverError.self) { try await CrashPointDriver.run(launch) }

        // Assert
        guard case .launchFailed(let program, let cause) = failure else {
            Issue.record("expected a launch failure, got \(String(describing: failure))")
            return
        }
        #expect(program == missing)
        #expect(cause == SystemFailure(domain: NSCocoaErrorDomain, code: CocoaError.fileNoSuchFile.rawValue))
    }

    /// Output that cannot be read back as text is reported as lost, not returned as an empty string.
    @Test func outputThatIsNotUTF8IsReportedAsUnreadable() async {
        // Arrange
        let launch = CrashLaunch(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", "printf '\\377\\376'"], rules: [])

        // Act
        let failure = await #expect(throws: CrashDriverError.self) { try await CrashPointDriver.run(launch) }

        // Assert
        guard case .outputUnreadable(let output, let cause) = failure else {
            Issue.record("expected unreadable output, got \(String(describing: failure))")
            return
        }
        #expect(output.lastPathComponent.hasPrefix("fabric-crash-"))
        #expect(cause == SystemFailure(domain: NSCocoaErrorDomain, code: CocoaError.fileReadCorruptFile.rawValue))
    }
}
