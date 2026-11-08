import FabricCore

/// The files one rig member holds open, as the kernel would list them for a process: the lock files (`owner.lock`,
/// `app.lock`, `agent.lock`) its tasks took, which the production lock code records in the member's crash world
/// (`CrashScope.hold(_:)`, debug builds), and the SQLite connections its census counts (`sqlite.connections`).
///
/// `RigHost.abandon()` releases every lock file at the instant the member is abandoned, as a dead process's locks are
/// released. Its connections are not closed from outside: a connection belongs to its store's serial queue and may not
/// be closed from another thread, and SQLite's POSIX locks belong to the process anyway (the unix VFS shares them across
/// a process's connections), so closing would model nothing. The abandoned world instead fails every later commit
/// boundary (`store.beforeCommit`, `shared.<kind>.beforeCommit`), so no connection of the member writes again; the
/// connections close as the member's own run ends.
///
/// ```swift
/// try await agent.abandon()
/// #expect(agent.files.heldLocks == 0)
/// ```
struct MemberFiles: Sendable {
    /// The member's crash world, which records its lock files.
    let scope: CrashScope
    /// The member's census.
    let census: ResourceCensus

    /// The lock files the member holds now.
    var heldLocks: Int {
        scope.heldLocks
    }

    /// The SQLite connections the member's census counts as open now.
    var countedConnections: Int {
        census.counter(CensusName("sqlite.connections")).current
    }
}
