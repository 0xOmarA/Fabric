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
/// let exit = try await host.waitForCrash()
/// ```
package struct ProcessController: Sendable {
    /// The controlled process.
    package let process: ManagedProcess

    /// Controls an already started process.
    package init(process: ManagedProcess) {
        self.process = process
    }

    /// Starts `spec` with `crashPoints` armed in its environment. Crash points act only in debug builds, so a release
    /// build refuses a launch that asks for any rather than start a child that would ignore them.
    package static func launch(
        _ spec: ProcessSpec, crashPoints: [CrashPointRule] = []
    ) throws(HarnessFailure) -> ProcessController {
        var armed = spec
        if !crashPoints.isEmpty {
            #if DEBUG
                armed.environment[CrashPoints.environmentVariable] = crashPoints.map(\.environmentText).joined(separator: ",")
            #else
                throw .launchFailed(name: spec.name, reason: "crash points act only in a debug build")
            #endif
        }
        return ProcessController(process: try ManagedProcess.launch(armed))
    }

    /// Ends the process with `SIGKILL` and waits until the kernel reports it gone.
    @discardableResult
    package func kill() async -> ProcessExit {
        process.send(.kill)
        return await process.exited()
    }

    /// Freezes the process with `SIGSTOP` and returns once the kernel reports it stopped.
    ///
    /// The kernel's report is awaited, not polled: a thread of its own blocks in `waitid` for the stop, without
    /// reaping anything. A process that exits instead fails with its exit and log tail.
    package func stop() async throws(HarnessFailure) {
        process.send(.stop)
        try await awaitChild(.stopped)
    }

    /// Lets a process that `stop()` froze run again and returns once the kernel reports it continued.
    package func resume() async throws(HarnessFailure) {
        process.send(.resume)
        try await awaitChild(.continued)
    }

    /// Waits for a crash point to kill the process and returns how it ended; fails when the process ends any
    /// other way (a typo in a rule makes the child exit with a status instead, which this reports).
    @discardableResult
    package func waitForCrash() async throws(HarnessFailure) -> ProcessExit {
        let exit = try await process.waitForExit()
        guard exit == .signaled(SIGKILL) else {
            throw .processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 50))
        }
        return exit
    }

    /// Returns once the process reached `change`; throws its exit when it ended instead.
    private func awaitChild(_ change: ChildStateChange) async throws(HarnessFailure) {
        let pid = process.processIdentifier
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<ChildStateOutcome, Never>) in
            Thread.detachNewThread {
                continuation.resume(returning: KernelCalls.blockUntil(change, of: pid))
            }
        }
        guard outcome == .reached(change) else {
            let exit = await process.exited()
            throw .processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 50))
        }
    }
}

/// The text form of a rule in `FABRIC_CRASH_POINTS`, the inverse of `CrashPoints.parse`.
extension CrashPointRule {
    /// `name`, `name(k)` and `name=fail` (or `=terminate`, `=trap`) forms joined as the environment variable expects.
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
            case .trap: "trap"
            }
        return "\(name)\(index)=\(action)"
    }
}

/// What the kernel's process table says about a process.
package enum ProcessStatus: Sendable, Equatable {
    /// Running or sleeping.
    case running
    /// Stopped by a signal.
    case stopped
    /// Not in the process table, or a zombie waiting to be reaped.
    case gone

    /// The status of `pid` right now, read with `proc_pidinfo` through FabricCore's `ProcessKernel` (no tool is spawned).
    package static func of(_ pid: Int32) -> ProcessStatus {
        guard let record = ProcessKernel.record(of: pid) else {
            return .gone
        }
        return switch record.state {
        case .stopped: .stopped
        case .exited: .gone
        case .live: .running
        }
    }
}
