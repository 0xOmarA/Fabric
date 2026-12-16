import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// An account store with DC's summary-side projections registered (relations, summary, room-list order,
/// space graph), and the writes their inputs come from: state through the real `RoomStateIngest`, timeline
/// events stored and placed at the live end as the batch applier does (marking `timeline` at each event and
/// settling redactions), decryption results, outgoing items, room account data, `m.direct` entries and
/// server hints.
///
/// Every helper commits one fenced transaction, so the projections run exactly as in production; reads go
/// through `RoomSummaryRead`, `RoomListPages` and `SpaceChildren` on a reader snapshot.
struct SummaryFixture {
    /// The account.
    static let me = UserID.make("@me:example.org")
    /// Another user.
    static let alice = UserID.make("@alice:example.org")
    /// Another user.
    static let bob = UserID.make("@bob:example.org")
    /// The words previews insert.
    static let words = ProjectionVocabulary(
        spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")

    /// The store.
    let schema: SchemaFixture
    /// The writer, with the projections registered.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The registry, for the audit.
    let registry: ProjectionRegistry
    /// The decrypted payloads the plaintext source serves.
    let plaintexts: TestPlaintexts
    /// The same payloads as the summary projection reads them, counting its reads.
    let summaryReads: CountingPlaintexts
    /// The latest-event scan limits of the summary projection and of the scan job.
    let limits: LatestEventLimits
    /// The next order-key major per room.
    private let keys = OrderMajors()

    /// A fresh store for `me` whose summary scans for the latest event within `limits` (DC 10.3's in production; a
    /// test lowers them so that a handful of items reach the bound).
    static func make(limits: LatestEventLimits = .standard) async throws -> SummaryFixture {
        let schema = try await SchemaFixture.cloned()
        let plaintexts = TestPlaintexts()
        let summaryReads = CountingPlaintexts(forwardingTo: plaintexts)
        let registry = try ProjectionRegistry([
            RelationsIndex(ownUser: me, plaintext: plaintexts),
            RoomSummary(ownUser: me, plaintext: summaryReads, previewWords: words, limits: limits), RoomListOrder(), SpaceGraph(),
        ])
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber)
            .acquire(schema.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: registry, sealing: schema.keys, feed: ChangeFeed())
        return SummaryFixture(
            schema: schema, writer: writer, readers: try schema.readers(), registry: registry, plaintexts: plaintexts, summaryReads: summaryReads,
            limits: limits)
    }

    /// Joins `room` with `state` as a complete snapshot (a sync `rooms.join` section).
    func join(_ room: RoomId, state: [Decoded<TimelineEvent>]) async throws {
        try await apply(try RoomEvents.join(RoomEvents.fullSnapshot(state), in: room))
    }

    /// Joins every room of `joins` with its state as a complete snapshot, all in one commit (one sync response's
    /// `rooms.join` section naming them all), each room in its own savepoint as the batch applier does.
    func join(_ joins: [RoomJoin]) async throws {
        let deltas = try joins.map { join in try RoomEvents.join(RoomEvents.fullSnapshot(join.state), in: join.room) }
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            for delta in deltas {
                _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    try ingest.apply(delta, from: .stream(.incremental(.unobserved)), readBack: nil, in: &txn)
                }
            }
        }
    }

    /// Applies `events` to `room` as a `state_after` delta of a joined room.
    func state(_ room: RoomId, _ events: [Decoded<TimelineEvent>]) async throws {
        try await apply(try RoomEvents.join(RoomEvents.after(events), in: room))
    }

    /// Applies `events` to `room` as a `state_after` delta of a room the user left (a sync `rooms.leave` section).
    func leave(_ room: RoomId, _ events: [Decoded<TimelineEvent>]) async throws {
        try await apply(try RoomEvents.delta(.leave, RoomEvents.after(events), in: room))
    }

    /// Applies a `rooms.leave` delta of `room` whose `state_after` names no state and whose timeline holds `timeline`,
    /// with the own membership the engine read back from the server before the transaction (`readBack`), as when a
    /// server lists the room as left before its current state shows the event.
    func leave(_ room: RoomId, timeline: [Decoded<TimelineEvent>], readBack: OwnMembership) async throws {
        try await apply(try RoomEvents.delta(.leave, RoomEvents.after([]), timeline: timeline, in: room), readBack: readBack)
    }

    /// Records an invite to `room` with stripped events given as JSON texts.
    func invite(_ room: RoomId, stripped: [String]) async throws {
        let events = try stripped.map { text in
            Decoded<StrippedStateEvent>.decode(from: try JSONDocument.parse(Array(text.utf8)).root)
        }
        try await apply(try RoomEvents.delta(.invite(StrippedRoomState(events: events)), RoomEvents.after([]), in: room))
    }

    /// Stores `events` and places them at the live end of `room`'s main sequence in one commit, recording
    /// the `decrypting` payloads of earlier events in the same commit.
    @discardableResult
    func deliver(
        _ events: [TestEvent], in room: RoomId, origin: SummaryDelivery = .sync, decrypting: [TestDecryption] = []
    ) async throws -> CommitRecord {
        try await deliver(segment: [SegmentRoom(room: room, events: events)], origin: origin, commitRoom: room, decrypting: decrypting)
    }

    /// Stores and places the events of every room of `segment` at their live ends in one sync commit, as one
    /// segment of a catch-up applies many rooms.
    @discardableResult
    func deliver(segment: [SegmentRoom]) async throws -> CommitRecord {
        guard let first = segment.first?.room else {
            throw Fixture.failure("an empty segment")
        }
        return try await deliver(segment: segment, origin: .sync, commitRoom: first, decrypting: [])
    }

    /// Stores and places the events of every entry of `segment` in one sync commit, each entry inside its room's
    /// savepoint with the room's per-event and per-room projections run there, as the room ingest applies the rooms of
    /// a segment and the parts of an oversized room (`RoomIngest`); an entry naming a room again is its next part.
    /// Returns the work counted at the end of the body, before the commit's own run over what is left.
    func deliverIsolated(segment: [SegmentRoom]) async throws -> SegmentCost {
        guard let first = segment.first?.room else {
            throw Fixture.failure("an empty segment")
        }
        let planned = segment.map { part in PlannedRoom(part: part, majors: keys.reserve(part.events.count, in: part.room)) }
        return try await writer.write(SummaryDelivery.sync.commitOrigin(first), context: SchemaFixture.context) { txn throws(StoreFailure) in
            for plan in planned {
                try txn.isolated(.room(plan.part.room)) { inner throws(StoreFailure) in
                    try Self.place(plan, in: &inner)
                    try inner.runProjections([.perEvent, .perRoom], restrictedTo: .room(plan.part.room))
                }
            }
            return SegmentCost(projectionSteps: txn.projectionSteps, bookkeepingVisits: txn.bookkeepingVisits)
        }.value
    }

    /// Stores and places `segment` in one commit of `origin` (named after `commitRoom`), recording the
    /// `decrypting` payloads of earlier events in the same commit.
    private func deliver(
        segment: [SegmentRoom], origin: SummaryDelivery, commitRoom: RoomId, decrypting: [TestDecryption]
    ) async throws -> CommitRecord {
        let planned = segment.map { part in PlannedRoom(part: part, majors: keys.reserve(part.events.count, in: part.room)) }
        for decryption in decrypting {
            plaintexts.set(decryption.event, decryption.payload)
        }
        return try await writer.write(origin.commitOrigin(commitRoom), context: SchemaFixture.context) { txn throws(StoreFailure) in
            for plan in planned {
                try Self.place(plan, in: &txn)
            }
            for decryption in decrypting {
                try txn.execute(
                    TestSummarySQL.touchMeta, NoBindings(), effect: .changes([.decryption: [.event(commitRoom, decryption.event)]]))
            }
        }.record
    }

    /// Stores and places one room's events at its planned majors and settles their redactions.
    private static func place(_ plan: PlannedRoom, in txn: inout WriteTransaction) throws(StoreFailure) {
        let room = plan.part.room
        let roomNid = try txn.intern(room)
        try txn.execute(TestSummarySQL.mainSequence, roomNid, effect: .bookkeeping)
        for (event, major) in zip(plan.part.events, plan.majors) {
            let reference = try txn.intern(event.id, receivedIn: roomNid)
            let sender = try txn.intern(event.sender)
            let marks = StatementEffect.changes([.timeline: [.room(room), .event(room, event.id)]])
            try txn.execute(
                TestSummarySQL.insertEvent,
                Parameters(reference.nid, roomNid, sender, event.type, event.stateKey, event.timestamp, event.raw, Int64(event.raw.count)),
                effect: marks)
            try txn.execute(TestSummarySQL.item, Parameters(roomNid, TestOrderKey.bytes(major: major), reference.nid), effect: marks)
        }
        _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
            stored: plan.part.events.map(\.id), room: room, rules: KnownRoomVersion.v11.rules, in: &txn)
    }

    /// Merges `events` at `room`'s live end through the production timeline merge (`TimelineMerge`, whose
    /// `TimelineSlots.store` writes each event row with `EventRowInsert`) as a limited sync timeline whose
    /// `prev_batch` is `prevBatch`, and returns the gap the merge leaves before them. Unlike `deliver`, nothing
    /// here is a test copy of a production statement, so a test of how the timeline writer treats a stored row
    /// goes through this.
    func syncLimited(_ events: [Decoded<TimelineEvent>], in room: RoomId, prevBatch: String) async throws -> GapID {
        let edges = SyncTimelineEdges(
            limited: .limited, prevBatch: try PaginationToken(prevBatch), requestedLimit: try TimelineLimit(events.count), since: nil, epoch: 1)
        let batch = try ServerOrderedBatch(room: room, events: try events.map(Self.batchEvent), arrival: .liveSync, edges: .sync(edges))
        let report = try await merge(batch, at: .liveEnd, origin: try SummaryDelivery.sync.commitOrigin(room)) { txn throws(StoreFailure) in
            ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
        }
        guard let gap = report.gapsPlaced.first?.gap else {
            throw Fixture.failure("a limited sync timeline placed no gap: \(report)")
        }
        return gap
    }

    /// Merges `events` (oldest first) into `gap` of `room` through the production timeline merge as a backward
    /// `/messages` page that reached the room's start (no `end`, no `to`).
    func paginate(_ events: [Decoded<TimelineEvent>], into gap: GapID, in room: RoomId) async throws {
        let batch = try ServerOrderedBatch(room: room, events: try events.map(Self.batchEvent), arrival: .pagination, edges: .page)
        _ = try await merge(batch, at: .gap(gap, .backward), origin: try SummaryDelivery.pagination.commitOrigin(room)) { _ throws(StoreFailure) in
            .paginationResponse(end: nil, bound: .unbounded)
        }
    }

    /// Records `content` as the decrypted payload of `event` and marks `decryption` at it.
    func decrypt(_ event: EventId, in room: RoomId, type: String, content: JSONValue) async throws {
        let decryption = TestDecryption(event: event, type: type, content: content)
        plaintexts.set(decryption.event, decryption.payload)
        try await touch(.decryption, scope: .event(room, event))
    }

    /// Records an outgoing item of the user, sealed as the send pipeline seals it.
    func queue(_ transaction: String, kind: OutgoingKind, content: JSONValue, phase: Int64, in room: RoomId) async throws {
        let id = try TransactionId(transaction)
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let sealed = try txn.seal(content.encoded(), column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(id))
            try txn.execute(
                TestSummarySQL.insertOutgoing, Parameters(transaction, roomNid, kind, sealed.bytes, phase),
                effect: .changes([.outgoing: [.room(room)]]))
        }
    }

    /// Replaces the room's `m.tag` account data with `content`.
    func setTags(_ room: RoomId, content: String) async throws {
        try await write(.accountData, room: room) { txn, nid throws(StoreFailure) in
            try txn.execute(TestSummarySQL.upsertAccountData, Parameters(nid, "m.tag", Array(content.utf8)), effect: .bookkeeping)
        }
    }

    /// Writes one global account-data document of `type` as a sync head segment does, through
    /// `GlobalAccountData.write`, which also writes the decoded tables and marks what the document affects.
    func setGlobalAccountData(_ type: String, content: String) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
    }

    /// Adds a valid `m.direct` entry listing `room` for `user`.
    func setDirect(_ room: RoomId, user: UserId) async throws {
        try await write(.accountData, room: room) { txn, _ throws(StoreFailure) in
            try txn.execute(TestSummarySQL.insertDirect, Parameters(user.rawValue, room.rawValue), effect: .bookkeeping)
        }
    }

    /// Records the server's `m.heroes` and member counts for `room`.
    func setHint(_ room: RoomId, heroes: String, joined: Int64?, invited: Int64?) async throws {
        try await write(.membership, room: room) { txn, nid throws(StoreFailure) in
            try txn.execute(TestSummarySQL.upsertHint, Parameters(nid, Array(heroes.utf8), joined, invited), effect: .bookkeeping)
        }
    }

    /// Replaces the stored bytes of a state key's event with bytes that are not JSON (store damage).
    func damageState(_ room: RoomId, type: String, stateKey: String = "") async throws {
        try await write(.roomState, room: room) { txn, nid throws(StoreFailure) in
            try txn.execute(TestSummarySQL.damageStateEvent, Parameters(nid, type, stateKey), effect: .bookkeeping)
        }
    }

    /// Marks `kind` at `scope` without changing a row, as a writer of that input does.
    func touch(_ kind: InputKind, scope: DirtyScope) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try txn.execute(TestSummarySQL.touchMeta, NoBindings(), effect: .changes([kind: [scope]]))
        }
    }

    /// The summary of `room`, nil when it has none.
    func summary(_ room: RoomId) async throws -> RoomSummaryRecord? {
        let lookup = try await readers.read { snapshot throws(StoreFailure) in try RoomSummaryRead.summary(of: room, in: snapshot) }.value
        guard case .summarised(let record) = lookup else {
            return nil
        }
        return record
    }

    /// Every room-list row, in list order.
    func list() async throws -> [RoomListRow] {
        let pages = RoomListPages(reader: RepositoryReader(readers: readers, area: .roomList, migrations: .empty))
        return try await pages.firstPage(limit: try PageLimit(500)).value.items
    }

    /// Drains every `latestEventScan` mark with the fixture's limits; returns the chunks committed. The drain's clock
    /// is a manual one nothing advances: only a failed chunk would wait on it, for a backoff.
    func drainScans() async throws -> Int {
        var jobs = DeferredJobRegistry()
        try jobs.register(LatestEventScanJob(ownUser: Self.me, plaintext: plaintexts, previewWords: Self.words, limits: limits))
        let drain = JobDrain(writer: writer, readers: readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource)
        return try await drain.drainAvailable().chunks.count
    }

    /// The audit of `rooms` for every registered projection (relations, summary, list order, space graph): every
    /// stored row against the digest of a rebuild.
    func audit(_ rooms: [RoomId]) async throws -> [ProjectionMismatch] {
        try await ProjectionAudit(registry: registry, readers: readers).audit(rooms.map(DirtyScope.room)).mismatches
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Applies one room delta inside its savepoint, as the batch applier does, with the own membership read back
    /// before it when the engine read one.
    private func apply(_ delta: RoomDelta, readBack: OwnMembership? = nil) async throws {
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), readBack: readBack, in: &txn)
            }
        }
    }

    /// Applies `batch` at `site` in one commit inside the room's savepoint, as the batch applier and the
    /// pagination writer do, with the evidence `evidence` computes from the transaction.
    private func merge(
        _ batch: ServerOrderedBatch, at site: MergeSite, origin: CommitOrigin,
        evidence: @escaping @Sendable (borrowing WriteTransaction) throws(StoreFailure) -> ContinuityEvidence
    ) async throws -> MergeReport {
        try await writer.write(origin, context: SchemaFixture.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(batch.room)) { txn throws(StoreFailure) in
                switch try TimelineMerge.apply(batch, at: site, evidence: try evidence(txn), in: &txn) {
                case .applied(let report): report
                case .siteGone(let gap): throw Fixture.failure("merge site \(gap) gone")
                }
            }
        }.value
    }

    /// The batch form of a decoded event with its received bytes; an event that did not decode is a test setup
    /// failure.
    private static func batchEvent(_ event: Decoded<TimelineEvent>) throws(StoreFailure) -> BatchEvent {
        guard case .valid(let decoded, let raw) = event else {
            throw Fixture.failure("test event did not decode: \(event.raw)")
        }
        return BatchEvent(decoded, raw: raw.bytes)
    }

    /// Runs `body` with the room's integer and marks `kind` at the room.
    private func write(
        _ kind: InputKind, room: RoomId, _ body: @Sendable (inout WriteTransaction, RoomNid) throws(StoreFailure) -> Void
    ) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try body(&txn, nid)
            try txn.execute(TestSummarySQL.touchMeta, NoBindings(), effect: .changes([kind: [.room(room)]]))
        }
    }
}

/// A decrypted payload a test commit records for an event already in the store.
struct TestDecryption: Sendable {
    /// The encrypted event.
    let event: EventId
    /// The decrypted event type.
    let type: String
    /// The decrypted content.
    let content: JSONValue

    /// The payload the plaintext source serves for the event.
    var payload: DecryptedRelationContent {
        DecryptedRelationContent(type: type, content: RawJSON(bytes: content.encoded()), version: [1])
    }
}

/// One room of a multi-room join: the room and its complete state.
struct RoomJoin: Sendable {
    /// The room.
    let room: RoomId
    /// Its state events.
    let state: [Decoded<TimelineEvent>]
}

/// One room's events of a delivered segment.
struct SegmentRoom: Sendable {
    /// The room.
    let room: RoomId
    /// Its events, oldest first.
    let events: [TestEvent]
}

/// The work of one isolated segment commit, counted at the end of its body.
struct SegmentCost: Sendable, Equatable {
    /// `WriteTransaction.projectionSteps`: the SQLite steps of the projections' statements.
    let projectionSteps: Int64
    /// `WriteTransaction.bookkeepingVisits`: the entries the commit pipeline's bookkeeping handled one at a time.
    let bookkeepingVisits: Int64
}

/// A segment room with the order-key majors its events take.
private struct PlannedRoom: Sendable {
    /// The room and its events.
    let part: SegmentRoom
    /// One major per event.
    let majors: [Int64]
}

/// How a test commit delivers events.
enum SummaryDelivery: Sendable {
    /// A sync segment: placed at the live end, bumping the room.
    case sync
    /// A back-pagination page: placed, never bumping.
    case pagination

    /// The commit origin.
    func commitOrigin(_ room: RoomId) throws -> CommitOrigin {
        switch self {
        case .sync:
            .syncBatch(
                TraceID.random(), .incremental(.unobserved), .final(index: 0),
                position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        case .pagination:
            .pagination(TraceID.random(), .visibleGap(room))
        }
    }
}

/// The next order-key major of each room's main sequence.
private final class OrderMajors: Sendable {
    /// The next major per room.
    private let next = Mutex<[RoomId: Int64]>([:])

    /// `count` consecutive majors for `room`.
    func reserve(_ count: Int, in room: RoomId) -> [Int64] {
        next.withLock { majors in
            let start = majors[room] ?? 1
            majors[room] = start + Int64(count)
            return (0..<Int64(count)).map { start + $0 }
        }
    }
}
