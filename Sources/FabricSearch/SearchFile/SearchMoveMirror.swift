package import FabricStore

/// The store's mirror of the move (`SearchStateKey.moved`, `docs/research/search-spec-proposal.md#the-search-engine-contract`): the salt of the
/// search file whose move finished, written in a store transaction once every `move_conversation` row is done and the
/// file's `checkpointedMoveBatch` reaches the last row's `done` batch, so a power cut can never leave the store saying
/// "moved" of a file that lost a batch. A new file (`SearchFileGenerations.startNew`) clears it; a key change carries
/// it to the new salt (`promote`).
///
/// ```swift
/// let moved = try SearchMoveMirror.moved(in: snapshot) == identity.salt
/// try await writer.write(...) { txn throws(StoreFailure) in try SearchMoveMirror.recordMoved(identity.salt, in: &txn) }
/// ```
package enum SearchMoveMirror {
    /// The salt whose file's move finished, if any.
    package static func moved(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchFileSalt? {
        try snapshot.query(SearchFileStateBlob.value, SearchStateKey.moved.rawValue).first.flatMap { SearchFileSalt(bytes: $0) }
    }

    /// Records that the move of the file of `salt` finished, when `salt` is still the current file's; returns whether
    /// it did. A file replaced since the move ended (a new salt) is not recorded as moved.
    @discardableResult
    package static func recordMoved(_ salt: SearchFileSalt, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard try txn.query(SearchFileStateBlob.value, SearchStateKey.salt.rawValue).first == salt.bytes else {
            return false
        }
        // An open search can still show a partial index. Refresh it even if no more messages arrive.
        try txn.execute(
            SearchFileStateBlobWrite.value, Parameters(SearchStateKey.moved.rawValue, salt.bytes), effect: .changes([.searchCoverage: [.account]]))
        return true
    }
}
