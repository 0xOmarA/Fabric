package import FabricCore
internal import FabricCrypto
package import FabricStore

/// The stream position a request was planned from, which every unit of its response compares with the stored row
/// before writing anything (backbone 2.2 step 1, 2.6): a response is applied only while the position it answers is
/// still the stored one, so the position is never ahead of an effect (Law 1) and a stale response is dropped.
///
/// ```swift
/// try StreamPositionStore.check(planned, in: txn)           // every unit; throws positionMoved
/// try StreamPositionStore.advance(planned, to: next, ...)   // the final unit only
/// ```
package enum PlannedPosition: Sendable, Equatable {
    /// A skeleton that starts the stream of this continuity epoch: the stored row is absent (a new store) or
    /// awaiting its skeleton in the same epoch.
    case skeleton(epoch: ContinuityEpoch)
    /// An incremental request from this token in this epoch.
    case incremental(SyncToken, epoch: ContinuityEpoch)

    /// The epoch the request belongs to.
    package var epoch: ContinuityEpoch {
        switch self {
        case .skeleton(let epoch), .incremental(_, let epoch): epoch
        }
    }

    /// The request's `since`.
    package var since: SyncToken? {
        switch self {
        case .skeleton: nil
        case .incremental(let token, _): token
        }
    }

    /// The request's `SyncPositionDigest` (backbone 2.3): SHA-256 of `since`, or for a skeleton of "skeleton" and
    /// the epoch it starts, so a re-request from the same position continues the same catch-up episode and two
    /// continuity losses never share one (attack R3-INTEGRITY-07).
    package func digest() throws(CounterError) -> SyncPositionDigest {
        let preimage: [UInt8] =
            switch self {
            case .skeleton(let epoch): SyncPositionDigest.skeletonPreimage(continuityEpoch: epoch.value)
            case .incremental(let token, _): Array(token.rawValue.utf8)
            }
        return try SyncPositionDigest(bytes: SHA256Digest.hash(preimage))
    }
}

/// `sync_position.continuity_epoch`: incremented on every continuity loss (DC 6.8). A new store's first stream is
/// epoch 1.
package struct ContinuityEpoch: Sendable, Hashable, Comparable {
    /// The value.
    package let value: Int64

    /// The epoch of a new store's first stream.
    package static let first = ContinuityEpoch(value: 1)

    /// An epoch read from the store.
    package init(value: Int64) {
        self.value = value
    }

    /// Orders by value.
    package static func < (lhs: ContinuityEpoch, rhs: ContinuityEpoch) -> Bool { lhs.value < rhs.value }
}

/// Reads and writes `sync_position` for the acknowledging stream (DC 3.2, 6.3, 6.8).
package enum StreamPositionStore {
    /// Throws `positionMoved` unless the stored row is the position `planned` was planned from.
    package static func check(_ planned: PlannedPosition, in txn: borrowing WriteTransaction) throws(StoreFailure) {
        switch (planned, try txn.streamPosition()) {
        case (.skeleton(let epoch), .notStarted) where epoch == .first:
            return
        case (.skeleton(let epoch), .stored(let record)) where record.phase == .awaitingSkeleton && record.continuityEpoch == epoch.value:
            return
        case (.incremental(let token, let epoch), .stored(let record))
        where record.phase == .streaming(token) && record.continuityEpoch == epoch.value:
            return
        case (.skeleton, _), (.incremental, _):
            throw .positionMoved
        }
    }

    /// The final unit's write: the stream now continues from `next` in the planned epoch, with the live filter's
    /// digest and the machine receipt of the response that produced `next` recorded (`MachineReceipt`). The coverage
    /// that state parts kept for the old position is dropped (`PartsCoverageStore`).
    package static func advance(
        _ planned: PlannedPosition, to next: SyncToken, filterDigest: [UInt8], receipt: ReceiptStamp, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let boot: [UInt8]?
        let nanoseconds: Int64?
        switch receipt {
        case .machine(let stamp):
            boot = stamp.bootSession
            nanoseconds = stamp.nanoseconds
        case .unstamped:
            boot = nil
            nanoseconds = nil
        }
        try txn.execute(
            PositionAdvance.streaming, Parameters(StreamPhase.streaming, next.rawValue, planned.epoch.value, filterDigest, boot, nanoseconds),
            effect: .bookkeeping)
        try PartsCoverageStore.clear(in: &txn)
    }

    /// Step 1 of a continuity loss (DC 6.8): the stream waits for a new skeleton in the next epoch; the token is
    /// dropped, and with it the coverage that state parts kept for it (`PartsCoverageStore`). Returns the new epoch.
    /// A store without a row starts at the first epoch's successor so the new skeleton's episode differs from any
    /// earlier one.
    package static func resetStream(in txn: inout WriteTransaction) throws(StoreFailure) -> ContinuityEpoch {
        try PartsCoverageStore.clear(in: &txn)
        switch try txn.streamPosition() {
        case .notStarted:
            let next = ContinuityEpoch(value: ContinuityEpoch.first.value + 1)
            try txn.execute(PositionReset.awaitSkeleton, Parameters(StreamPhase.awaitingSkeleton, next.value, [UInt8]()), effect: .bookkeeping)
            return next
        case .stored(let record):
            let next = ContinuityEpoch(value: record.continuityEpoch == Int64.max ? record.continuityEpoch : record.continuityEpoch + 1)
            try txn.execute(
                PositionReset.awaitSkeleton, Parameters(StreamPhase.awaitingSkeleton, next.value, record.filterDigest), effect: .bookkeeping)
            return next
        }
    }
}

/// The planned position of a stored row.
extension StoredStreamPosition {
    /// The position the next request starts from.
    package var planned: PlannedPosition {
        switch self {
        case .notStarted: .skeleton(epoch: .first)
        case .stored(let record):
            switch record.phase {
            case .awaitingSkeleton: .skeleton(epoch: ContinuityEpoch(value: record.continuityEpoch))
            case .streaming(let token): .incremental(token, epoch: ContinuityEpoch(value: record.continuityEpoch))
            }
        }
    }

    /// The stored live filter digest, when a row exists.
    package var filterDigest: [UInt8]? {
        switch self {
        case .notStarted: nil
        case .stored(let record): record.filterDigest
        }
    }
}

/// The final unit's write of `sync_position`.
private enum PositionAdvance: StoreStatement {
    /// Streaming from a new token.
    case streaming

    /// Phase, token, epoch, digest and the receipt's boot session and nanoseconds.
    typealias Bindings = Parameters<StreamPhase, String, Int64, [UInt8], [UInt8]?, Int64?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest, received_boot, received_ns)
        VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT (id) DO UPDATE SET stream_phase = excluded.stream_phase, token = excluded.token,
          continuity_epoch = excluded.continuity_epoch, filter_digest = excluded.filter_digest,
          received_boot = excluded.received_boot, received_ns = excluded.received_ns
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per response.
    var heat: StatementHeat { .hot }
}

/// A continuity loss's write of `sync_position`.
private enum PositionReset: StoreStatement {
    /// Awaiting a skeleton in a new epoch.
    case awaitSkeleton

    /// Phase, epoch and digest.
    typealias Bindings = Parameters<StreamPhase, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest) VALUES (1, ?1, NULL, ?2, ?3)
        ON CONFLICT (id) DO UPDATE SET stream_phase = excluded.stream_phase, token = NULL,
          continuity_epoch = excluded.continuity_epoch, filter_digest = excluded.filter_digest,
          received_boot = NULL, received_ns = NULL
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
