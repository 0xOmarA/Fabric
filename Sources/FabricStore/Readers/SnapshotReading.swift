/* Declared here, beside the type that conforms, not in FabricPresentation: a conformance of another module's type is
   an extension of it, and every declaration edit in the extending module then recompiles every file that uses the type. */

/// One reader hop: a body run on one snapshot of an account store, with the version it reflects (backbone 2.3,
/// 6.5; ES 1.8.3).
///
/// Every view-model update reads its whole page through exactly one call (PERF-07: never per row), off the main
/// actor, so the page, the rows beside it and the store version it is labelled with describe one snapshot. The
/// account's `ReaderPool` is the production reader; a test wraps it to count hops
/// (`viewModelUpdateUsesOneReaderTransaction`) or to hold a read back (`staleQueryResultIsDiscarded`).
///
/// ```swift
/// let page = try await reader.read { snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }
/// ```
nonisolated package protocol SnapshotReading: Sendable {
    /// Runs `body` on one snapshot and returns its value with the snapshot's version.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value>
}

/// The account's reader connections are the production snapshot source.
extension ReaderPool: SnapshotReading {}
