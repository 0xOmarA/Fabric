import FabricCore
import FabricStore
import FabricSync

/// An account store with DC's modules and its writer, for timeline tests.
struct TimelineFixture {
    /// The store.
    let schema: SchemaFixture
    /// Its writer.
    let writer: FencedWriter

    /// A fresh store acquired by the app role.
    static func make() async throws -> TimelineFixture {
        let schema = try await SchemaFixture.cloned()
        return TimelineFixture(schema: schema, writer: try await schema.writer())
    }

    /// Runs `body` in one fenced write.
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await SchemaFixture.write(writer, body)
    }

    /// Creates the `room_meta` row of a room whose live end is sealed (a room seen for the first time).
    static func createRoom(_ room: RoomId, _ txn: inout WriteTransaction) throws(StoreFailure) {
        let roomNid = try txn.intern(room)
        try txn.execute(RoomMetaInsert.sealed, roomNid, effect: .bookkeeping)
    }

    /// Applies a merge and returns its report; a `siteGone` outcome is a test setup failure.
    static func apply(
        _ batch: ServerOrderedBatch, at site: MergeSite, evidence: ContinuityEvidence, _ txn: inout WriteTransaction
    ) throws(StoreFailure) -> MergeReport {
        switch try TimelineMerge.apply(batch, at: site, evidence: evidence, in: &txn) {
        case .applied(let report): report
        case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
        }
    }

    /// Applies a sync response at the live end with the evidence the sync pipeline computes.
    static func applySync(_ response: SyncResponse, _ txn: inout WriteTransaction) throws(StoreFailure) -> MergeReport {
        let evidence = ContinuityEvidence.ofSync(
            response.edges, eventCount: response.batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: response.batch.room, in: txn))
        return try apply(response.batch, at: .liveEnd, evidence: evidence, &txn)
    }

    /// Applies a page into a gap.
    static func applyPage(
        _ response: PageResponse, into gap: GapID, _ direction: PaginationDirection, _ txn: inout WriteTransaction
    ) throws(StoreFailure) -> MergeReport {
        try apply(response.batch, at: .gap(gap, direction), evidence: response.evidence, &txn)
    }

    /// Applies a context response as an island.
    static func applyContext(_ response: ContextResponse, _ txn: inout WriteTransaction) throws(StoreFailure) -> MergeReport {
        try apply(response.batch, at: .island(focus: response.focus), evidence: .none, &txn)
    }
}

/// Inserts a `room_meta` row.
enum RoomMetaInsert: StoreStatement {
    /// A joined room, sealed, with partial members and summary-type state.
    case sealed

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_meta (room_nid, own_membership, membership_epoch, room_epoch, live_state, live_epoch, state_coverage,
                               state_stale_reason, state_coverage_commit, member_coverage, member_coverage_commit,
                               member_partial_reason, bootstrap, last_stream_commit, live_gap_seq)
        VALUES (?1, 1, 1, 1, 1, NULL, 1, NULL, 0, 1, 0, 1, 1, 0, 0)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
