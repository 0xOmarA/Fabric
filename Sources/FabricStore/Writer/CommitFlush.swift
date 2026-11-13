/// How one commit of a `FencedWriter` reaches the disk (backbone 2.4; F4).
///
/// The account store is power-safe: a commit syncs its write-ahead log with `F_FULLFSYNC` before the write returns. A
/// commit whose loss on power loss its owner recovers by itself may skip that sync: the reconciler's record of a pass,
/// whose adds a lost record leaves in the delivered list (PN 1.8.4). Its commit then holds the writer for its writes
/// alone, never for a sync that a loaded disk stretches (attack X2: p95 92 ms, BB-A23).
///
/// ```swift
/// try writer.write(.job(job, trace), context: context, flush: .deferred) { txn throws(StoreFailure) in ... }
/// ```
package enum CommitFlush: Sendable, Hashable {
    /// As the file's durability promises: on the power-safe account store the commit's log is synced in full before
    /// the write returns, so it survives power loss.
    case durable
    /// No sync of the commit's own (`synchronous = NORMAL` for its transaction): it survives a process crash or kill
    /// once the write returns, and power loss once a later durable commit synced the log or a checkpoint copied it. A
    /// power cut before then loses it whole, with whatever else no sync covered, never a part of it and never an
    /// earlier commit. SQLite still syncs the header of a log it restarts after a checkpoint copied every frame, so the
    /// first commit after such a checkpoint (at most one per 4,000 frames, DC 2.1) syncs that header once.
    case deferred

    /// The `PRAGMA synchronous` statement that gives a commit this flush on a file of `durability` over a connection
    /// making `syncs`: none at all when it skips them (`StoreSyncs`, the test host only).
    func synchronousPragma(of durability: StoreDurability, syncs: StoreSyncs) -> String {
        switch (syncs, self, durability) {
        case (.skippedByTheTestHost, _, _): "PRAGMA synchronous = OFF"
        case (.declared, .durable, .powerSafe): "PRAGMA synchronous = FULL"
        case (.declared, .durable, .crashSafe), (.declared, .deferred, _): "PRAGMA synchronous = NORMAL"
        }
    }
}
