/// How the app confirms which process holds an account's lock before it escalates a yield (backbone 3.3,
/// PN 1.3.3): declared here, implemented by FabricPlatform's `RunningProcessProbe` from the kernel's record of the
/// process (its executable and the arguments it was started with), since the launchd-spawned headless role is no
/// application LaunchServices knows.
///
/// Only a pid confirmed as this bundle's headless role is ever signalled: the UI role, another executable or a
/// pid that is gone is never sent `SIGTERM`, and no timeout ever takes ownership from a live holder that cannot
/// be confirmed (C11).
///
/// ```swift
/// if case .headlessRole = await probe.identify(pid: holder.pid) { await probe.terminate(pid: holder.pid) }
/// ```
package protocol HolderProbe: Sendable {
    /// What process `pid` is.
    func identify(pid: Int32) async -> ProbedProcess
    /// Sends `SIGTERM` to `pid` (called only after `identify` answered `headlessRole`).
    func terminate(pid: Int32) async
}

/// What a probed pid is.
package enum ProbedProcess: Sendable, Equatable {
    /// This bundle's executable started with the agent argument (`LaunchRole.agentArgument`): the headless agent role.
    case headlessRole
    /// This bundle's executable started without a role argument: a UI role.
    case uiRole
    /// Another executable, or one the probe cannot resolve: never signalled.
    case unconfirmed
    /// No such process.
    case notRunning
}

/// A probe that confirms no process: escalation never signals anything. Used by roles that never escalate (the
/// agent, and host roles whose holders are test processes the harness stops itself).
package struct NoHolderProbe: HolderProbe {
    /// The probe.
    package init() {}

    /// Always `unconfirmed`.
    package func identify(pid: Int32) async -> ProbedProcess {
        .unconfirmed
    }

    /// Does nothing.
    package func terminate(pid: Int32) async {}
}
