package import AppKit
package import FabricRuntime
internal import FabricCore
internal import os

/// Confirms what a pid is before anything signals it (backbone 3.3, PN 1.2.3, 1.3.3), from the kernel: the executable
/// the process runs (`proc_pidpath`) and the arguments it was started with (`KERN_PROCARGS2`), through
/// `ProcessKernel`.
///
/// A pid is this bundle's headless role only when its executable, symlinks resolved, is this bundle's
/// `Contents/MacOS/Fabric` and its arguments select the agent role by the rule `main.swift` applies
/// (`LaunchRole.parse`); the same executable selecting the app role is a UI role; another executable, arguments the
/// executable would refuse, or a process whose figures the kernel does not give (another user's) is `unconfirmed` and is
/// never signalled. A pid that `kill(pid, 0)` reports as gone is `notRunning`. This is the only way the package
/// recognises the headless role: it is no application LaunchServices knows (`AgentRole` never creates
/// `NSApplication`), so `NSRunningApplication` cannot resolve it. It also finds the running UI role for an activator
/// (PN 1.8.7 step 3: this bundle, policy `.regular`, a pid other than its own), which is an application.
///
/// ```swift
/// let probe = RunningProcessProbe()
/// if case .headlessRole = await probe.identify(pid: holder) { await probe.terminate(pid: holder) }
/// ```
package struct RunningProcessProbe: HolderProbe {
    /// This bundle's executable, symlinks resolved.
    private let executable: URL

    /// A probe for the executable of the running bundle, or for `executable` (tests, and the platform suite's
    /// scratch bundle). A process whose main bundle names no executable expects the path it was started from, so it
    /// confirms only processes of its own executable, never another.
    package init(executable: URL? = Bundle.main.executableURL) {
        let started = URL(filePath: ProcessInfo.processInfo.arguments.first ?? ProcessInfo.processInfo.processName)
        self.executable = (executable ?? started).resolvingSymlinksInPath()
    }

    /// What process `pid` is.
    package func identify(pid: Int32) async -> ProbedProcess {
        guard pid > 0, let path = ProcessKernel.executablePath(of: pid), let arguments = ProcessKernel.arguments(of: pid) else {
            return Self.liveness(of: pid)
        }
        return ProcessClassification.classify(executable: URL(filePath: path).resolvingSymlinksInPath(), arguments: arguments, expected: executable)
    }

    /// Sends `SIGTERM` to `pid`; the caller confirmed it is the headless role.
    package func terminate(pid: Int32) async {
        guard kill(pid, SIGTERM) == 0 else {
            Log.platform.error("SIGTERM to the headless role failed: errno \(errno, privacy: .public)")
            return
        }
        Log.platform.notice("sent SIGTERM to the headless role, pid \(pid, privacy: .public)")
    }

    /// The running UI role of this bundle other than this process (an activator's target, PN 1.8.7).
    package func runningInterface() -> InterfaceLookup {
        let own = ProcessInfo.processInfo.processIdentifier
        let candidates = NSWorkspace.shared.runningApplications.filter { application in
            application.processIdentifier != own && !application.isTerminated && application.activationPolicy == .regular
                && ProcessClassification.sameExecutable(application.executableURL.map { $0.resolvingSymlinksInPath() }, as: executable)
        }
        guard let interface = candidates.first else {
            return .none
        }
        return .running(interface)
    }

    /// `notRunning` when `kill(pid, 0)` finds no such process; otherwise the pid lives but is not a resolvable
    /// application of this bundle, so it is `unconfirmed`.
    private static func liveness(of pid: Int32) -> ProbedProcess {
        guard pid > 0 else {
            return .unconfirmed
        }
        if kill(pid, 0) == 0 {
            return .unconfirmed
        }
        return errno == ESRCH ? .notRunning : .unconfirmed
    }
}

/// The running UI role an activator yields to.
package enum InterfaceLookup: Sendable {
    /// This application.
    case running(NSRunningApplication)
    /// No UI role of this bundle runs besides this process.
    case none
}

/// What a process is, by its executable and the arguments it was started with.
package enum ProcessClassification {
    /// `headlessRole` for this bundle's executable whose arguments select the agent role (`LaunchRole.parse`),
    /// `uiRole` when they select the app role, `unconfirmed` for another or an unknown executable, or for arguments the
    /// executable refuses (it exits at once, `LaunchRole.select`).
    package static func classify(executable: URL?, arguments: [String], expected: URL) -> ProbedProcess {
        guard sameExecutable(executable, as: expected) else {
            return .unconfirmed
        }
        switch try? LaunchRole.parse(arguments) {
        case .agent: return .headlessRole
        case .app: return .uiRole
        case nil: return .unconfirmed
        }
    }

    /// Whether `executable` is `expected`, both with symlinks resolved.
    package static func sameExecutable(_ executable: URL?, as expected: URL) -> Bool {
        guard let executable else {
            return false
        }
        return executable.standardizedFileURL.path(percentEncoded: false) == expected.standardizedFileURL.path(percentEncoded: false)
    }
}
