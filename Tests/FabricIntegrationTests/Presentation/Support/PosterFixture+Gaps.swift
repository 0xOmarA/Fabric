import FabricCore
import FabricNotify
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestServer
import FabricTestTime
import FabricWork

/// A limited live batch, its gap's notification work and the gap's fill, written the way DC's writers write them, for
/// PN-S7's kill around the fill (PN 1.7.7): the ledger decides the batch's events and the fill's page, and the poster
/// presents what it decided.
extension PosterFixture {
    /// Places `events` at the live end in a live sync segment whose timeline is limited, recording a gap before them.
    func limitedSync(_ room: RoomId, _ events: [PosterEvent]) async throws {
        try await write(try Self.liveSegment) { txn throws(StoreFailure) in
            let edges = SyncTimelineEdges(
                limited: .limited, prevBatch: try! PaginationToken("p_\(events.first?.id.rawValue ?? "none")"), requestedLimit: try! TimelineLimit(1_000),
                since: try! SyncToken("s0"), epoch: 1)
            let batch = try! ServerOrderedBatch(room: room, events: events.map(\.batch), arrival: .liveSync, edges: .sync(edges))
            let evidence = ContinuityEvidence.ofSync(edges, eventCount: events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
            switch try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) {
            case .applied: return
            case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
            }
        }
    }

    /// Places `events` (oldest first) into `gap` as the backward page that closes it.
    func closingPage(_ room: RoomId, gap: GapID, _ events: [PosterEvent]) async throws {
        try await write(.pagination(.random(), .notificationGapFill)) { txn throws(StoreFailure) in
            let batch = try! ServerOrderedBatch(room: room, events: events.map(\.batch), arrival: .pagination, edges: .page)
            let evidence = ContinuityEvidence.paginationResponse(end: nil, bound: .toBounded)
            switch try TimelineMerge.apply(batch, at: .gap(gap, .backward), evidence: evidence, in: &txn) {
            case .applied: return
            case .siteGone(let gone): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gone) gone"))
            }
        }
    }

    /// The room's main gaps, oldest first.
    func gaps(_ room: RoomId) async throws -> [GapID] {
        try await read { snapshot throws(StoreFailure) in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return []
            }
            return try snapshot.query(PosterGapsQuery.ofRoom, nid).map { try! GapID($0) }
        }
    }

    /// Drains `NotifyWorkJob`, as the runtime's job runner does: creates the gap-fill intents the ledger's work rows
    /// ask for. The fill's kind is registered over a server that answers nothing, since the test places the pages.
    func runWorkJob() async throws {
        var kinds = IntentKindRegistry()
        let exchange = PageExchange(
            sender: MemoryHomeserver(time: ManualTimeSource()).sender(time: time.timeSource), account: Self.account, writer: writer,
            settlement: FetchedEventSettlement(account: Self.me, payloads: NoStoredPayloads()), anomalies: RoomAnomalies(kinds: kinds), time: time.timeSource)
        try kinds.register(NotificationGapFillKind(exchange: exchange, readers: readers, work: LedgerGapFillWorkSource(), throttle: GapFillThrottle()))
        let job = NotifyWorkJob(kinds: kinds)
        while true {
            let planning = try await read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let plan) = planning else {
                return
            }
            let output = try await job.compute(plan)
            try await write(.job(NotifyWorkJob.name, .random())) { txn throws(StoreFailure) in
                _ = try job.commit(output, in: &txn)
            }
        }
    }

    /// The gap-fill assignment of `intent`, as the fill's intent reads it (reaching `notify.afterGapWorkBeforeFill`).
    func assignment(_ intent: IntentID) async throws -> GapFillAssignment {
        try await read { snapshot throws(StoreFailure) in try LedgerGapFillWorkSource().assignment(for: intent, in: snapshot) }
    }

    /// The ledger's gap work rows.
    func gapWork() async throws -> [LedgerGapWork] {
        try await read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
    }

    /// The ledger's candidates in `room`.
    func candidates(_ room: RoomId) async throws -> [LedgerCandidate] {
        try await read { snapshot throws(StoreFailure) in try LedgerInspection.candidates(of: room, in: snapshot) }
    }

    /// The interned ID of `event`; absent when it was never stored.
    func eventNid(_ event: EventId) async throws -> EventNid? {
        try await read { snapshot throws(StoreFailure) -> EventNid? in
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return nil
            }
            return reference.nid
        }
    }

    /// Runs regular passes until one adds, records and removes nothing, at most `limit` of them: the reconciler of a
    /// running owner, triggered once per pass instead of by its feed.
    func passesUntilQuiet(limit: Int = 4) async throws {
        for _ in 0..<limit {
            let outcome = try await reconciler.pass()
            guard !outcome.added.isEmpty || outcome.recorded > 0 || !(outcome.plan?.removals.isEmpty ?? true) else {
                return
            }
        }
        throw PosterPassFailure.passesDidNotSettle(limit)
    }
}

/// Why the poster's passes failed a test.
enum PosterPassFailure: Error, Equatable {
    /// Passes kept adding, recording or removing after this many.
    case passesDidNotSettle(Int)
}

/// Reads a room's main gaps.
enum PosterGapsQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The gap ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT g.gap_id FROM timeline_gap AS g JOIN timeline_sequence AS s ON s.sequence_id = g.sequence_id
        JOIN timeline_item AS ti ON ti.gap_id = g.gap_id WHERE s.room_nid = ?1 AND s.role = 1 ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
