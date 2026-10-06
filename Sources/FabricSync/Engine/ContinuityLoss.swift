internal import FabricCore
package import FabricE2EE
package import FabricStore
internal import os

/// The continuity-loss procedure of DC 6.8, one fenced transaction: the stream waits for a skeleton in a new
/// epoch, every room's live end is sealed and its coverage marked stale, every tracked device list becomes dirty,
/// and nothing is deleted.
///
/// Triggers: the server rejects the position three times in a row (6.3), the live filter's digest changed (6.2),
/// EI reports a rolled-back or copied store (15), or a migration declares `requiresStreamReset`. The next request
/// is `skeleton(.afterContinuityLoss)` with receipts, whose `SyncPositionDigest` derives from the new epoch, so its
/// catch-up episode is new even if an older skeleton's episode was never closed (attack R3-INTEGRITY-07). Every
/// room's `room_epoch` moves on, so in-flight room work is discarded at its commit (backbone 6.3).
///
/// ```swift
/// let epoch = try ContinuityLoss(crypto: ingest).apply(.positionRejected, in: &txn)
/// ```
package struct ContinuityLoss: Sendable {
    /// EI's ingest, which dirties every tracked device list.
    private let crypto: CryptoIngest

    /// The procedure over `crypto`.
    package init(crypto: CryptoIngest) {
        self.crypto = crypto
    }

    /// Runs the procedure inside `txn`; returns the new continuity epoch.
    package func apply(_ cause: ContinuityLossCause, in txn: inout WriteTransaction) throws(StoreFailure) -> ContinuityEpoch {
        let epoch = try StreamPositionStore.resetStream(in: &txn)
        let commit = try PendingCommit.read(in: txn)
        try txn.execute(
            ContinuityRoomReset.everyRoom,
            Parameters(UnknownReasonCode.code(of: .staleAfterContinuityLoss), StaleReason.continuityLost, commit),
            effect: .changes([.health: [.account]]))
        try crypto.continuityLost(in: &txn)
        Log.sync.notice(
            "streamReset: continuity lost (\(cause.logName, privacy: .public)); the next request is a skeleton of epoch \(epoch.value, privacy: .public)"
        )
        return epoch
    }
}

/// Why continuity with the stream was lost (DC 6.8).
package enum ContinuityLossCause: Sendable, Equatable {
    /// The server rejected the stored position (`M_UNKNOWN_POS`, or `M_INVALID_PARAM`/`M_UNKNOWN` on a request with
    /// `since`) three times in a row.
    case positionRejected
    /// The live filter's delivery-relevant digest differs from the stored one.
    case filterChanged
    /// EI found the store rolled back or copied (`StoreIdentityVerdict.rolledBack`, DC 15).
    case storeRolledBack
    /// A schema migration declared `requiresStreamReset`.
    case migrationRequiresReset

    /// The case name for logs.
    package var logName: String {
        switch self {
        case .positionRejected: "positionRejected"
        case .filterChanged: "filterChanged"
        case .storeRolledBack: "storeRolledBack"
        case .migrationRequiresReset: "migrationRequiresReset"
        }
    }
}

/// Step 2 of DC 6.8 over every room at once.
private enum ContinuityRoomReset: StoreStatement {
    /// Every room.
    case everyRoom

    /// The partial reason code, the stale reason and the commit.
    typealias Bindings = Parameters<Int64, StaleReason, CommitSeq>

    /// The SQL: sealed live end, partial members, stale state, a new room epoch.
    var sql: StaticString {
        """
        UPDATE room_meta SET live_state = 1, live_epoch = NULL,
          member_coverage = 1, member_partial_reason = ?1, member_coverage_commit = ?3,
          state_coverage = 3, state_stale_reason = ?2, state_coverage_commit = ?3,
          room_epoch = room_epoch + 1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
