/// Whether a connection makes the syncs its file's durability declares (backbone 2.4, F3), or none.
///
/// Every connection of the app and the agent makes them: their compositions open stores with `.app` and `.agent`
/// profiles, which declare their syncs, and name no other value. Only `FabricHost`, the system suites' test host, opens
/// its stores with `skippedByTheTestHost`, when its rig launches it with `--store-syncs skipped`: a real `F_FULLFSYNC`
/// per commit in every one of the suites' hosts queued behind every other process's flushes on one Mac (the system suite
/// ran in 173 s without them against 368 s with them), while what a test host shows does not depend on a flush: a killed
/// process loses nothing the kernel holds, and power loss is cut at every durable instant in process, on the test VFS's
/// sync ledger (`PowerLossMatrixTests`). The rig keeps the declared syncs for the hosts whose subject is what survives a
/// kill. A test fails when anything outside FabricStore and the test host's kit names `skippedByTheTestHost`
/// (`StoreSyncsReachTests`).
package enum StoreSyncs: Sendable, Hashable {
    /// The syncs the file's durability declares.
    case declared
    /// No sync at all: `synchronous = OFF`, `fullfsync = 0`, `checkpoint_fullfsync = 0`, and every commit at
    /// `synchronous = OFF`. The test host's only.
    case skippedByTheTestHost

    /// The `synchronous`, `fullfsync` and `checkpoint_fullfsync` statements of a connection to a file of `durability`.
    func durabilityPragmas(of durability: StoreDurability) -> String {
        switch (self, durability) {
        case (.skippedByTheTestHost, _): "PRAGMA synchronous = OFF; PRAGMA fullfsync = 0; PRAGMA checkpoint_fullfsync = 0;"
        case (.declared, .powerSafe): "PRAGMA synchronous = FULL; PRAGMA fullfsync = 1; PRAGMA checkpoint_fullfsync = 1;"
        case (.declared, .crashSafe): "PRAGMA synchronous = NORMAL; PRAGMA fullfsync = 0; PRAGMA checkpoint_fullfsync = 1;"
        }
    }
}
