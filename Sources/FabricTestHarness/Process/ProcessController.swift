package import FabricCore
internal import Foundation

/// Starts a process that a test will crash, freeze and resume, and does the killing.
///
/// Crash tests need three things the plain `ManagedProcess` does not name: arming `CrashPoint`s of the child
/// through `FABRIC_CRASH_POINTS` before it runs, ending it with `SIGKILL` with no chance to clean up, and
/// freezing it with `SIGSTOP` while it holds its locks (BB-A2, PN-S3). The controller owns those verbs and
/// waits for the effect, so tests read as "kill, then observe".
///
/// ```swift
/// let host = try ProcessController.launch(spec, crashPoints: [CrashPointRule(name: "sync.afterSegment",
///     index: .exactly(2), action: .terminate)])
/// let exit = try await host.waitForCrash(timeout: .seconds(30))
/// ```
package struct ProcessController: Sendable {
    /// The controlled process.
    package let process: ManagedProcess

    /// Controls an already started process.
    package init(process: ManagedProcess) {
        self.process = process
    }

    /// Starts `spec` with `crashPoints` armed in its environment.
    package static func launch(
        _ spec: ProcessSpec, crashPoints: [CrashPointRule] = []
    ) throws(HarnessFailure) -> ProcessController {
        var armed = spec
        if !crashPoints.isEmpty {
            armed.environment[CrashPoints.environmentVariable] = crashPoints.map(\.environmentText).joined(separator: ",")
        }
        return ProcessController(process: try ManagedProcess.launch(armed))
    }

    /// Ends the process with `SIGKILL` and waits until the kernel reports it gone.
    @discardableResult
    package func kill(timeout: Duration = .seconds(10)) async throws(HarnessFailure) -> ProcessExit {
        process.send(.kill)
        guard let exit = await process.waitForExit(timeout: timeout) else {
            throw .timedOut(what: "\(process.name) to die after SIGKILL")
        }
        return exit
    }

    /// Freezes the process with `SIGSTOP` and waits until the kernel reports it stopped.
    package func stop(timeout: Duration = .seconds(10)) async throws(HarnessFailure) {
        process.send(.stop)
        try await eventually("\(process.name) to stop", timeout: timeout) {
            ProcessStatus.of(process.processIdentifier) == .stopped
        }
    }

    /// Lets a stopped process run again and waits until it is no longer stopped.
    package func resume(timeout: Duration = .seconds(10)) async throws(HarnessFailure) {
        process.send(.resume)
        try await eventually("\(process.name) to resume", timeout: timeout) {
            ProcessStatus.of(process.processIdentifier) != .stopped
        }
    }

    /// Waits for a crash point to kill the process and returns how it ended; fails when the process ends any
    /// other way (a typo in a rule makes the child exit with a status instead, which this reports).
    @discardableResult
    package func waitForCrash(timeout: Duration = .seconds(30)) async throws(HarnessFailure) -> ProcessExit {
        guard let exit = await process.waitForExit(timeout: timeout) else {
            throw .timedOut(what: "\(process.name) to reach its crash point")
        }
        guard exit == .signaled(SIGKILL) else {
            throw .processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 50))
        }
        return exit
    }
}

/// The text form of a rule in `FABRIC_CRASH_POINTS`, the inverse of `CrashPoints.parse`.
extension CrashPointRule {
    /// `name`, `name(k)` and `name=fail` forms joined as the environment variable expects.
    package var environmentText: String {
        let index =
            switch self.index {
            case .any: ""
            case .exactly(let occurrence): "(\(occurrence))"
            }
        let action =
            switch self.action {
            case .terminate: "terminate"
            case .fail: "fail"
            }
        return "\(name)\(index)=\(action)"
    }
}

/// What `ps` says about a process.
package enum ProcessStatus: Sendable, Equatable {
    /// Running or sleeping.
    case running
    /// Stopped by a signal.
    case stopped
    /// Not in the process table.
    case gone

    /// The status of `pid` right now.
    package static func of(_ pid: Int32) -> ProcessStatus {
        guard let output = try? CommandRunner.run("/bin/ps", ["-o", "stat=", "-p", String(pid)]) else {
            return .gone
        }
        return switch output.text.trimmingCharacters(in: .whitespacesAndNewlines).first {
        case .none: .gone
        case "T": .stopped
        case "Z": .gone
        default: .running
        }
    }
}
