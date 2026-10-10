package import FabricCore
internal import FabricJSON
package import FabricStore
internal import os

/// One `notify_presented` row: what the operating system should show for one identifier (PN 1.8.2).
package struct PresentedRow: Sendable, Equatable, SQLRowDecodable {
    /// The identifier.
    package let identifier: NotificationIdentifier
    /// Its lane.
    package let lane: PresentLane
    /// Its state.
    package let state: PresentedState
    /// `notify_state.next_decision_seq` at the latest decision.
    package let decisionSeq: Int64
    /// Incremented by every present or update decision.
    package let revision: Int64
    /// The revision the OS was last given, and the build that gave it.
    package let added: PresentedAdd?
    /// The sealed request while the OS should show it.
    package let payload: SealedBlob?
    /// Why it was rejected.
    package let reason: RejectReason?

    /// Decodes the columns of `PresentedQuery`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            identifier = try NotificationIdentifier(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        lane = try row.code(PresentLane.self, 1)
        state = try row.code(PresentedState.self, 2)
        decisionSeq = try row.int64(3)
        revision = try row.int64(4)
        switch (try row.optionalInt64(5), try row.optionalBlob(6)) {
        case (let revision?, let build?): added = PresentedAdd(revision: revision, build: build)
        case (nil, nil): added = nil
        default: throw row.failure(5, .outOfRange)
        }
        payload = try row.optionalBlob(7).map(SealedBlob.init(bytes:))
        reason = try row.optionalInt64(8).map { code throws(StoreFailure) in
            guard let reason = RejectReason(rawValue: code) else {
                throw row.failure(8, .unknownCode(code))
            }
            return reason
        }
    }
}

/// The record of the reconciler's last add of a row.
package struct PresentedAdd: Sendable, Equatable {
    /// The revision added.
    package let revision: Int64
    /// The `FabricBuildID` of the process that added it.
    package let build: [UInt8]

    /// A record from its parts.
    package init(revision: Int64, build: [UInt8]) {
        self.revision = revision
        self.build = build
    }
}

/// Reads presented rows.
enum PresentedQuery: StoreQuery {
    /// By identifier.
    case byIdentifier

    /// The identifier.
    typealias Bindings = String
    /// The row.
    typealias Row = PresentedRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT identifier, lane, state, decision_seq, revision, added_revision, added_build, payload, reason
        FROM notify_presented WHERE identifier = ?1
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per decision.
    var heat: StatementHeat { .hot }
}

/// Reads every row the OS should show (`pending` or `delivered`), ring lane first, then by decision.
enum PresentedLiveQuery: StoreQuery {
    /// Every live row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = PresentedRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT identifier, lane, state, decision_seq, revision, added_revision, added_build, payload, reason
        FROM notify_presented WHERE state IN (1, 2) ORDER BY lane DESC, decision_seq
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Writes presented rows.
enum PresentedWrite: StoreStatement {
    /// A new `pending` row at revision 1.
    case insert
    /// A new payload, revision and decision for a live row, state `pending`.
    case revise

    /// Identifier, lane, decision seq, revision, payload.
    typealias Bindings = Parameters<String, PresentLane, Int64, Int64, SealedBlob>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert:
            """
            INSERT INTO notify_presented (identifier, lane, state, decision_seq, revision, added_revision, added_build, payload, reason)
            VALUES (?1, ?2, 1, ?3, ?4, NULL, NULL, ?5, NULL)
            """
        case .revise:
            """
            UPDATE notify_presented SET state = 1, decision_seq = ?3, revision = ?4, payload = ?5
            WHERE identifier = ?1 AND lane = ?2 AND state IN (1, 2)
            """
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per decision.
    var heat: StatementHeat { .hot }
}

/// Ends presented rows.
enum PresentedEnd: StoreStatement {
    /// Withdraws a live row.
    case withdraw
    /// Records a dismissal of a delivered row.
    case dismiss

    /// Identifier, decision seq.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .withdraw:
            "UPDATE notify_presented SET state = 3, payload = NULL, decision_seq = ?2 WHERE identifier = ?1 AND state IN (1, 2)"
        case .dismiss:
            "UPDATE notify_presented SET state = 4, payload = NULL, decision_seq = ?2 WHERE identifier = ?1 AND (state = 2 OR (state = 1 AND added_revision IS NOT NULL))"
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Runs per decision.
    var heat: StatementHeat { .hot }
}

/// Records a rejection (the reconciler's record step, PN 1.8.3 step 6).
enum PresentedReject: StoreStatement {
    /// A pending row becomes `rejected`.
    case pending

    /// Identifier, decision seq, reason.
    typealias Bindings = Parameters<String, Int64, RejectReason>

    /// The SQL.
    var sql: StaticString {
        "UPDATE notify_presented SET state = 5, payload = NULL, decision_seq = ?2, reason = ?3 WHERE identifier = ?1 AND state = 1"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Records a completed add (the reconciler's record step, PN 1.8.3 step 6).
enum PresentedAdded: StoreStatement {
    /// The row becomes `delivered` at the added revision, only while the revision is unchanged.
    case record

    /// Identifier, revision, build.
    typealias Bindings = Parameters<String, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE notify_presented SET state = 2, added_revision = revision, added_build = ?3
        WHERE identifier = ?1 AND state = 1 AND revision = ?2
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// The ledger's decisions on presented rows within one transaction (PN 1.8.2), each taking the next
/// `decision_seq`; `finish` stores the counter.
///
/// A present that finds a row is a broken invariant: the row is left unchanged (so a subject the user removed is
/// never presented again, attack R1-IC-05), the decision is logged at `fault`, and the transaction continues. An
/// update applies only to a `pending` or `delivered` row; a withdraw only to a live row.
struct PresentedDecisions {
    /// The next `decision_seq` to hand out.
    private(set) var next: Int64
    /// Whether any decision took a number.
    private var decided = false

    /// Decisions starting at `next`.
    init(next: Int64) {
        self.next = next
    }

    /// Presents `request` in `lane`; returns the row's revision, or `nil` when the identifier was already used.
    @discardableResult
    mutating func present(_ request: PresentationRequest, lane: PresentLane, in txn: inout WriteTransaction) throws(StoreFailure) -> Int64? {
        let identifier = request.identifier.rawValue
        guard try txn.query(PresentedQuery.byIdentifier, identifier).isEmpty else {
            Log.notifications.fault("present found an existing row for an identifier; left unchanged")
            return nil
        }
        let payload = try seal(request, in: txn)
        try txn.execute(PresentedWrite.insert, Parameters(identifier, lane, take(), Int64(1), payload), effect: Self.effect)
        return 1
    }

    /// Updates a live row with `request`; returns the new revision, or `nil` when the row is not live (dismissed,
    /// withdrawn, rejected or absent rows are never updated).
    ///
    /// An update of a row the OS was given is silent and passive: the user already had the present's alert. A row no
    /// revision of which was ever added (still `pending`, no add recorded) has alerted nobody yet, so its update keeps
    /// the sound and interruption of the revision it replaces: its first add is then this revision, and a sender name
    /// or an edit that commits before the reconciler's pass cannot silence a highlight (PN 1.7.8). When the OS was given
    /// the earlier revision without a record (a cut pass), the reconciler finds it listed and adds this one quietly
    /// (`LiveScan`), so nothing sounds twice.
    @discardableResult
    mutating func update(_ request: PresentationRequest, in txn: inout WriteTransaction) throws(StoreFailure) -> Int64? {
        guard let row = try txn.query(PresentedQuery.byIdentifier, request.identifier.rawValue).first, row.state == .pending || row.state == .delivered
        else {
            return nil
        }
        let revised: PresentationRequest
        if case .pending = row.state, row.added == nil, let replaced = try PresentedPayload.request(of: row, in: txn) {
            revised = request.with(sound: replaced.sound, interruption: replaced.interruption)
        } else {
            revised = request.silentUpdate
        }
        return try revise(revised, of: row, in: &txn)
    }

    /// A ring re-alert: the same request with the ring sound and `.active`, only while the row is `delivered`.
    @discardableResult
    mutating func reAlert(_ request: PresentationRequest, in txn: inout WriteTransaction) throws(StoreFailure) -> Int64? {
        guard let row = try txn.query(PresentedQuery.byIdentifier, request.identifier.rawValue).first, row.state == .delivered else {
            return nil
        }
        return try revise(request.with(sound: .ring, interruption: .active), of: row, in: &txn)
    }

    /// Withdraws a live row; returns whether it was live.
    @discardableResult
    mutating func withdraw(_ identifier: NotificationIdentifier, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard let row = try txn.query(PresentedQuery.byIdentifier, identifier.rawValue).first, row.state == .pending || row.state == .delivered else {
            return false
        }
        try txn.execute(PresentedEnd.withdraw, Parameters(identifier.rawValue, take()), effect: Self.effect)
        return true
    }

    /// Records the dismissal of a row the OS was given: a delivered row, or a pending update or re-alert of one
    /// (PN 1.8.3: an update of an identifier the OS no longer lists is a dismissal, never re-added); returns whether
    /// it applied.
    mutating func dismiss(_ identifier: NotificationIdentifier, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard let row = try txn.query(PresentedQuery.byIdentifier, identifier.rawValue).first,
            row.state == .delivered || (row.state == .pending && row.added != nil)
        else {
            return false
        }
        try txn.execute(PresentedEnd.dismiss, Parameters(identifier.rawValue, take()), effect: Self.effect)
        return true
    }

    /// Records the rejection of a pending row; returns whether it was pending.
    mutating func reject(_ identifier: NotificationIdentifier, reason: RejectReason, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard let row = try txn.query(PresentedQuery.byIdentifier, identifier.rawValue).first, row.state == .pending else {
            return false
        }
        try txn.execute(PresentedReject.pending, Parameters(identifier.rawValue, take(), reason), effect: Self.effect)
        return true
    }

    /// Records the reconciler's add of `revision` by `build`; returns whether the row was still at that revision.
    mutating func recordAdded(_ identifier: NotificationIdentifier, revision: Int64, build: [UInt8], in txn: inout WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        guard let row = try txn.query(PresentedQuery.byIdentifier, identifier.rawValue).first, row.state == .pending, row.revision == revision else {
            return false
        }
        try txn.execute(PresentedAdded.record, Parameters(identifier.rawValue, revision, build), effect: .bookkeeping)
        return true
    }

    /// Stores the counter when a decision took a number.
    func finish(in txn: inout WriteTransaction) throws(StoreFailure) {
        guard decided else {
            return
        }
        try txn.execute(DecisionSeqWrite.set, next, effect: Self.effect)
    }

    /// Revises the payload of `row`, which the caller read in this transaction and found live.
    private mutating func revise(_ request: PresentationRequest, of row: PresentedRow, in txn: inout WriteTransaction) throws(StoreFailure) -> Int64 {
        let revision = row.revision &+ 1
        let payload = try seal(request, in: txn)
        try txn.execute(PresentedWrite.revise, Parameters(request.identifier.rawValue, row.lane, take(), revision, payload), effect: Self.effect)
        return revision
    }

    /// Takes the next decision number.
    private mutating func take() -> Int64 {
        decided = true
        defer { next &+= 1 }
        return next
    }

    /// Seals a request for its row.
    private func seal(_ request: PresentationRequest, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SealedBlob {
        try txn.seal(request.jsonValue().encoded(), column: PresentedPayload.column, rowKey: Array(request.identifier.rawValue.utf8))
    }

    /// The effect of every presented-row write.
    private static let effect = StatementEffect.changes([.notificationLedger: [.account]])
}

/// The sealed payload column and its decoding.
package enum PresentedPayload {
    /// `notify.notify_presented.payload`.
    package static let column = SealedColumn(module: .notify, table: "notify_presented", column: "payload")

    /// Opens and decodes a row's payload in a snapshot; a payload that does not read back is `corruptRow`.
    package static func request(of row: PresentedRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PresentationRequest? {
        guard let payload = row.payload else {
            return nil
        }
        return try decode(try snapshot.unseal(payload, column: column, rowKey: Array(row.identifier.rawValue.utf8)))
    }

    /// Opens and decodes a row's payload inside a write transaction.
    static func request(of row: PresentedRow, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PresentationRequest? {
        guard let payload = row.payload else {
            return nil
        }
        return try decode(try txn.unseal(payload, column: column, rowKey: Array(row.identifier.rawValue.utf8)))
    }

    /// Decodes payload bytes.
    private static func decode(_ bytes: [UInt8]) throws(StoreFailure) -> PresentationRequest {
        do {
            return try PresentationRequest(json: try JSONDocument.parse(bytes).root)
        } catch {
            throw .corruptRow(RowLocation(module: .notify, column: "notify_presented.payload", defect: .undecodableJSON))
        }
    }
}
