package import FabricStore

/// The arrival journal's own projection (agent access 8.2), at the last stage, after the notification ledger has
/// recorded the commit's placements, gaps and settle rows through `ArrivalJournal`: it appends an `account_data` row for
/// each account-data document the commit wrote, and, while the account has no grant, deletes the journal and its epoch
/// in the first commit that sees it so.
///
/// The journal is a log of arrivals, not a function of primary data: `rebuild` writes nothing and both digests are of
/// nothing, so the projection audit never "repairs" it.
///
/// ```swift
/// let registry = try ProjectionRegistry([relations, summary, counts, ledger, ArrivalProjection(journal: journal)])
/// ```
package struct ArrivalProjection: Projection {
    /// `ArrivalJournal`.
    package static let name = ProjectionName("ArrivalJournal")
    /// After the ledger.
    package static let stage = ProjectionStage.deferredMarks
    /// Account data (its rows) and the timeline (so a commit of an account whose grant went deletes the journal).
    package static let inputs: Set<InputKind> = [.accountData, .timeline]
    /// The journal.
    package static let output = InputKind.arrivalJournal

    /// The journal it writes.
    private let journal: ArrivalJournal

    /// The projection of `journal`.
    package init(journal: ArrivalJournal) {
        self.journal = journal
    }

    /// Appends the commit's account-data rows, or deletes the journal while the account has no grant.
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch journal.recording.current {
        case .off:
            try journal.stop(in: &txn)
        case .recording:
            guard !dirty.scopes(of: .accountData).isEmpty else {
                return
            }
            for document in try txn.query(ArrivalAccountDataQuery.writtenNow, NoBindings()) {
                try journal.recordAccountData(type: document.type, room: document.room, in: &txn)
            }
        }
    }

    /// Nothing: the journal is not recomputed from primary data.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// The digest of nothing.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }

    /// The digest of nothing.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}

/// The account-data documents this commit wrote.
private enum ArrivalAccountDataQuery: StoreQuery {
    /// Those whose `updated_commit` is this commit's.
    case writtenNow

    /// No parameters.
    typealias Bindings = NoBindings
    /// One document.
    typealias Row = ArrivalAccountData

    /// The SQL; `account_data` holds one row per document type and room, a few dozen in all.
    var sql: StaticString {
        "SELECT room_nid, type FROM account_data WHERE updated_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1) ORDER BY scope, room_nid, type"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One account-data document.
private struct ArrivalAccountData: Sendable, SQLRowDecodable {
    /// Its room; absent for a global document (stored with the `-1` placeholder, DC 3.5).
    let room: RoomNid?
    /// Its type.
    let type: String

    /// Decodes `room_nid, type`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let raw = try row.int64(0)
        do {
            room = raw > 0 ? try RoomNid(raw) : nil
        } catch {
            throw row.failure(0, .outOfRange)
        }
        type = try row.text(1)
    }
}
