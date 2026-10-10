internal import FabricCore
internal import FabricStore

/// The outcome of one pass, recorded in one write transaction at its end (PN 1.8.3 step 6): completed adds,
/// learned dismissals and rejections, with the ledger transitions the dismissal or rejection of a summary or alert
/// implies.
///
/// No commit precedes an add (the add follows the batch commit that decided it), so a pass costs one power-safe
/// commit whatever it added (PN 1.8.4). An add is recorded as `delivered` only while the row still holds the revision
/// that was added. A newer decision (an update committed while the add ran) leaves the row `pending`, and the record
/// still notes the revision the OS was given as `added_revision`: the row then reads as an update of a listed
/// notification, which the next pass adds in place. Without that note a first present would still read as never
/// added, and the next pass, finding its identifier listed, would record the newer revision without adding it, so
/// the update (a placeholder's decrypted text, an edit) would never reach the OS (CR-W7-12).
struct ReconcilerRecord: Sendable {
    /// Adds the presenter completed.
    var adds: [CompletedAdd] = []
    /// Rows the user dismissed.
    var dismissals: [NotificationIdentifier] = []
    /// Rows rejected: permission withheld too long, a refused request, or an unreadable payload.
    var rejections: [PresentedRejection] = []

    /// Whether there is anything to record.
    var isEmpty: Bool {
        adds.isEmpty && dismissals.isEmpty && rejections.isEmpty
    }

    /// Writes the record through `ledger`'s operations in `txn`; returns how many adds were recorded at the revision
    /// added.
    func write(ledger: NotificationLedger, build: BuildStamp, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        if !dismissals.isEmpty {
            try ledger.recordDismissals(dismissals, in: &txn)
        }
        if !rejections.isEmpty {
            try ledger.recordRejections(rejections, in: &txn)
        }
        var recorded = 0
        for add in adds {
            guard let row = try txn.query(PresentedQuery.byIdentifier, add.revision.identifier.rawValue).first else {
                continue
            }
            let parameters = Parameters(add.revision.identifier.rawValue, add.revision.revision, build.bytes)
            switch (add.record, row.state, Self.standing(of: add.revision.revision, in: row)) {
            case (.pendingRow, .pending, .current):
                try txn.execute(PresentedAdded.record, parameters, effect: .bookkeeping)
                recorded += 1
            case (.pendingRow, .pending, .superseded):
                try txn.execute(PresentedAddedEarlier.record, parameters, effect: .bookkeeping)
            case (.deliveredRow, .delivered, .current):
                try txn.execute(PresentedRelisted.record, parameters, effect: .bookkeeping)
                recorded += 1
            case (.pendingRow, _, _), (.deliveredRow, _, _):
                continue
            }
        }
        return recorded
    }

    /// How an added revision stands against its row as the record finds it.
    private static func standing(of added: Int64, in row: PresentedRow) -> AddedStanding {
        if row.revision == added {
            return .current
        }
        guard row.revision > added, (row.added?.revision ?? 0) < added else {
            return .stale
        }
        return .superseded
    }
}

/// How a completed add stands against its row when the pass records it.
private enum AddedStanding {
    /// The row still holds the added revision.
    case current
    /// A newer decision changed the row after the add, and no later add was recorded: the OS shows the added
    /// revision, an older one than the row's.
    case superseded
    /// The add is older than what the row already records (or newer than the row, a broken invariant): nothing to
    /// note.
    case stale
}

/// One add the presenter completed, or one found already delivered.
struct CompletedAdd: Sendable, Equatable {
    /// The row and revision.
    let revision: PresentedRevision
    /// How it is recorded.
    let record: AddRecord
}

/// Records an add whose row a newer decision changed while the add ran (PN 1.8.3 step 6, CR-W7-12): the row stays
/// `pending` at its newer revision, and `added_revision` names the revision the OS was given, so the next pass adds
/// the newer one as an update in place.
enum PresentedAddedEarlier: StoreStatement {
    /// The add record names the added revision, only while the row is still `pending` at a newer revision and no
    /// later add was recorded.
    case record

    /// Identifier, added revision, build.
    typealias Bindings = Parameters<String, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE notify_presented SET added_revision = ?2, added_build = ?3
        WHERE identifier = ?1 AND state = 1 AND revision > ?2 AND (added_revision IS NULL OR added_revision < ?2)
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Records a delivered row's re-add by this build under `codeIdentityBoundList` (PN 1.8.5).
enum PresentedRelisted: StoreStatement {
    /// The row's add record names this build, only while it is still `delivered` at the same revision.
    case record

    /// Identifier, revision, build.
    typealias Bindings = Parameters<String, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE notify_presented SET added_revision = revision, added_build = ?3
        WHERE identifier = ?1 AND state = 2 AND revision = ?2
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
