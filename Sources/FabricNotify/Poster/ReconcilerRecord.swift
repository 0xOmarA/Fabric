internal import FabricCore
internal import FabricStore

/// The outcome of one pass, recorded in one write transaction at its end (PN 1.8.3 step 6): completed adds,
/// learned dismissals and rejections, with the ledger transitions the dismissal or rejection of a summary or alert
/// implies.
///
/// No commit precedes an add (the add follows the batch commit that decided it), so a pass costs one power-safe
/// commit whatever it added (PN 1.8.4). An add is recorded only while the row still holds the revision that was
/// added; a newer decision leaves it `pending` for the next pass, which adds the newer revision in place.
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
            guard let row = try txn.query(PresentedQuery.byIdentifier, add.revision.identifier.rawValue).first, row.revision == add.revision.revision
            else {
                continue
            }
            let parameters = Parameters(add.revision.identifier.rawValue, add.revision.revision, build.bytes)
            switch (add.record, row.state) {
            case (.pendingRow, .pending):
                try txn.execute(PresentedAdded.record, parameters, effect: .bookkeeping)
                recorded += 1
            case (.deliveredRow, .delivered):
                try txn.execute(PresentedRelisted.record, parameters, effect: .bookkeeping)
                recorded += 1
            case (.pendingRow, _), (.deliveredRow, _):
                continue
            }
        }
        return recorded
    }
}

/// One add the presenter completed, or one found already delivered.
struct CompletedAdd: Sendable, Equatable {
    /// The row and revision.
    let revision: PresentedRevision
    /// How it is recorded.
    let record: AddRecord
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
