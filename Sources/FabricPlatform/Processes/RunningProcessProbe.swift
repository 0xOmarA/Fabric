package import AppKit
package import FabricRuntime
internal import FabricCore
internal import os

/// Confirms what a pid is before anything signals it (backbone 3.3, PN 1.2.3, 1.3.3), over
/// `NSRunningApplication(processIdentifier:)`, which resolves the launchd-spawned headless role with this bundle's
/// executable URL and activation policy `.prohibited`, and the UI role with `.regular` (F-PN27, W0-12).
///
/// A pid is this bundle's headless role only when its executable, symlinks resolved, is this bundle's
/// `Contents/MacOS/Fabric` and its policy is `.prohibited`; the same executable with `.regular` or `.accessory` is a
/// UI role; anything else, including a pid `NSRunningApplication` cannot resolve, is `unconfirmed` and is never
/// signalled. A pid that `kill(pid, 0)` reports as gone is `notRunning`. It also finds the running UI role for an
/// activator (PN 1.8.7 step 3: this bundle, policy `.regular`, a pid other than its own).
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
        guard let application = NSRunningApplication(processIdentifier: pid), !application.isTerminated else {
            return Self.liveness(of: pid)
        }
        return ProcessClassification.classify(
            executable: application.executableURL.map { $0.resolvingSymlinksInPath() }, policy: application.activationPolicy,
            expected: executable)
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
            application.processIdentifier != own && !application.isTerminated
                && ProcessClassification.classify(
                    executable: application.executableURL.map { $0.resolvingSymlinksInPath() }, policy: application.activationPolicy,
                    expected: executable) == .uiRole && application.activationPolicy == .regular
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

/// What a resolved application is, by its executable and activation policy (F-PN27).
package enum ProcessClassification {
    /// `headlessRole` for this bundle's executable with policy `.prohibited`, `uiRole` with `.regular` or
    /// `.accessory`, `unconfirmed` for another or an unknown executable, or a policy a later macOS adds.
    package static func classify(executable: URL?, policy: NSApplication.ActivationPolicy, expected: URL) -> ProbedProcess {
        guard let executable, executable.standardizedFileURL.path(percentEncoded: false) == expected.standardizedFileURL.path(percentEncoded: false) else {
            return .unconfirmed
        }
        switch policy {
        case .prohibited: return .headlessRole
        case .regular, .accessory: return .uiRole
        @unknown default: return .unconfirmed
        }
    }
}
