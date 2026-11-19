package import FabricStore

/// Where the live index writes and reads the search file: the file on a connection of its own (`SharedDatabase`, as
/// the writer's tests open it) or attached as `search` to a store connection of the writer's own
/// (`SearchFileConnection`, `SearchFileHandle.writerConnection()`, the app). The writer's statements name the file's
/// tables without a schema, which resolve to the attached file because no store module declares any of their names;
/// the two statements that would otherwise reach the store's own file, the log's truncation and the release of free
/// pages, are the storage's own.
package protocol SearchFileStorage: Actor {
    /// Runs `body` in one write transaction of the file.
    func write<Value: Sendable>(
        _ body: @Sendable (inout DatabaseTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Value
    /// Runs `body` in one read snapshot of the file.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing DatabaseTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Value
    /// Attempts a passive pass of the search log so the move can finish even when writes have stopped.
    func checkpointMove() async
    /// Empties the file's log into the file and truncates it (sign-out: nothing of a cleared file stays in the log).
    func truncateLog() throws(StoreFailure)
    /// Gives every free page back to the file system (sign-out: no freed page of a cleared file stays inside it).
    func releaseFreePages() throws(StoreFailure)
}

/// The search file on a connection of its own, as the writer's tests open it.
extension SharedDatabase: SearchFileStorage {
    /// Tests that use a standalone file supply the checkpoint mark themselves.
    package func checkpointMove() async {}

    /// `PRAGMA incremental_vacuum` on the file's own connection, in a transaction of its own.
    package func releaseFreePages() throws(StoreFailure) {
        try write { txn throws(StoreFailure) in try txn.execute(FreePagesRelease.all, NoBindings()) }
    }
}
