package import FabricCore
package import FabricStore

/// What `sync_position` holds (DC 3.2, 6.5, 6.8): the one row the acknowledging stream compares and swaps.
///
/// Readers and the sync engine read it through the same query; only the final segment of a sync batch writes
/// it (backbone 2.2, W6.1).
package enum StoredStreamPosition: Sendable, Hashable {
    /// The store has no position row yet: no skeleton sync has started.
    case notStarted
    /// The stored position.
    case stored(StreamPositionRecord)
}

/// The fields of the `sync_position` row.
package struct StreamPositionRecord: Sendable, Hashable {
    /// Whether the stream has a token.
    package let phase: StreamPhaseState
    /// Incremented on every continuity loss (DC 6.8).
    package let continuityEpoch: Int64
    /// SHA-256 of the delivery-relevant filter fields (DC 6.2).
    package let filterDigest: [UInt8]
    /// The machine receipt of the response that wrote the token (`MachineReceipt`, BB CR-W13-4): the start of the
    /// observation window of the next response from it, whichever process receives that one.
    package let receipt: ReceiptStamp
}

/// The phase of the stream with the token it carries once streaming.
package enum StreamPhaseState: Sendable, Hashable {
    /// The skeleton has not finished; no token is stored.
    case awaitingSkeleton
    /// Every request carries this token as `since`.
    case streaming(SyncToken)
}

/// The stream position read from a reader snapshot.
extension ReadTransaction {
    /// The stream position in this snapshot.
    package func streamPosition() throws(StoreFailure) -> StoredStreamPosition {
        StoredStreamPosition(rows: try query(StreamPositionQuery.current, NoBindings()))
    }
}

/// The stream position read inside the batch transaction that compares and swaps it.
extension WriteTransaction {
    /// The stream position as this transaction sees it (the compare of the batch's compare-and-swap).
    package func streamPosition() throws(StoreFailure) -> StoredStreamPosition {
        StoredStreamPosition(rows: try query(StreamPositionQuery.current, NoBindings()))
    }
}

extension StoredStreamPosition {
    /// The position the zero or one rows of `sync_position` describe.
    fileprivate init(rows: [StreamPositionRecord]) {
        self = rows.first.map(StoredStreamPosition.stored) ?? .notStarted
    }
}

/// Reads the `sync_position` row (hot: once per sync batch and per acknowledging request).
private enum StreamPositionQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = StreamPositionRecord

    /// The SQL.
    var sql: StaticString {
        "SELECT stream_phase, token, continuity_epoch, filter_digest, received_boot, received_ns FROM sync_position WHERE id = 1"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per sync batch.
    var heat: StatementHeat { .hot }
}

extension StreamPositionRecord: SQLRowDecodable {
    /// Decodes the row; a token that does not validate, or a phase that disagrees with the token's presence,
    /// is `corruptRow`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let phaseCode = try row.code(StreamPhase.self, 0)
        let token = try row.optionalText(1)
        phase = try StreamPhaseState(phaseCode, token: token, row: row)
        continuityEpoch = try row.int64(2)
        filterDigest = try row.blob(3)
        switch (try row.optionalBlob(4), try row.optionalInt64(5)) {
        case (.some(let boot), .some(let nanoseconds)): receipt = .machine(MachineReceipt(bootSession: boot, nanoseconds: nanoseconds))
        case (.none, .none): receipt = .unstamped
        case (.some, .none), (.none, .some): throw row.failure(4, .outOfRange)
        }
    }
}

extension StreamPhaseState {
    /// The phase from its code and the token column.
    fileprivate init(_ phase: StreamPhase, token: String?, row: borrowing RowCursor) throws(StoreFailure) {
        switch (phase, token) {
        case (.awaitingSkeleton, .none):
            self = .awaitingSkeleton
        case (.streaming, .some(let text)):
            do {
                self = .streaming(try SyncToken(text))
            } catch {
                throw row.failure(1, .outOfRange)
            }
        case (.awaitingSkeleton, .some), (.streaming, .none):
            throw row.failure(1, .outOfRange)
        }
    }
}
