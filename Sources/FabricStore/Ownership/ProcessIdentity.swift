internal import Foundation

/// Who a run of Fabric is to the other runs on the machine (backbone 3.1, 3.3): the pid and the instance it writes into
/// a lock holder record, into the `ownership` row of a store it bumps or creates, and into the signals it posts.
///
/// A role process is `current`: its own pid and the instance drawn once for it. A composition that runs several roles
/// in one process (the test host rig) gives each member an identity of its own, so a holder record, a status line or
/// a signal names the member and not the shared process. The identity is injected where it is written
/// (`FileLeaseAcquirer`, `AccountStoreFile`, the host's signals), never read from `ProcessInfo` there.
///
/// ```swift
/// let acquirer = FileLeaseAcquirer(modules: modules, process: environment.process, census: environment.resources)
/// let member = ProcessIdentity(pid: 90_001, instance: .drawn())
/// ```
package struct ProcessIdentity: Sendable, Hashable {
    /// The pid other runs probe and signal: the kernel's for a process, a stand-in a rig resolves for a member.
    package let pid: Int32
    /// The run's instance, which tells two runs with the same pid apart.
    package let instance: ProcessInstanceID

    /// An identity from its parts.
    package init(pid: Int32, instance: ProcessInstanceID) {
        self.pid = pid
        self.instance = instance
    }

    /// This process: its kernel pid and the instance drawn once for it.
    package static let current = ProcessIdentity(pid: ProcessInfo.processInfo.processIdentifier, instance: .current)
}
