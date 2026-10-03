import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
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
    /// The next order-key major per room.
    private let keys = OrderMajors()

    /// A fresh store for `me`.
    static func make() async throws -> SummaryFixture {
        let schema = try SchemaFixture.fresh()
        let plaintexts = TestPlaintexts()
        let registry = try ProjectionRegistry([
            RelationsIndex(ownUser: me, plaintext: plaintexts), RoomSummary(ownUser: me, plaintext: plaintexts, previewWords: words),
            RoomListOrder(), SpaceGraph(),
        ])
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber)
            .acquire(schema.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: registry, sealing: schema.keys, feed: ChangeFeed())
        return SummaryFixture(schema: schema, writer: writer, readers: try schema.readers(), registry: registry, plaintexts: plaintexts)
    }

    /// Joins `room` with `state` as a complete snapshot (a sync `rooms.join` section).
    func join(_ room: RoomId, state: [Decoded<TimelineEvent>]) async throws {
        try await apply(try RoomEvents.join(RoomEvents.fullSnapshot(state), in: room))
    }

    /// Applies `events` to `room` as a `state_after` delta of a joined room.
    func state(_ room: RoomId, _ events: [Decoded<TimelineEvent>]) async throws {
        try await apply(try RoomEvents.join(RoomEvents.after(events), in: room))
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
        let majors = keys.reserve(events.count, in: room)
        for decryption in decrypting {
            plaintexts.set(decryption.event, decryption.payload)
        }
        return try await writer.write(origin.commitOrigin(room), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(SummaryTestSequence.main, roomNid, effect: .bookkeeping)
            for (event, major) in zip(events, majors) {
                let reference = try txn.intern(event.id, receivedIn: roomNid)
                let sender = try txn.intern(event.sender)
                let marks = StatementEffect.changes([.timeline: [.room(room), .event(room, event.id)]])
                try txn.execute(
                    SummaryTestEvent.insert,
                    Parameters(reference.nid, roomNid, sender, event.type, event.stateKey, event.timestamp, event.raw, Int64(event.raw.count)),
                    effect: marks)
                try txn.execute(SummaryTestItem.event, Parameters(roomNid, TestOrderKey.bytes(major: major), reference.nid), effect: marks)
            }
            _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
                stored: events.map(\.id), room: room, rules: KnownRoomVersion.v11.rules, in: &txn)
            for decryption in decrypting {
                try txn.execute(SummaryTestTouch.meta, NoBindings(), effect: .changes([.decryption: [.event(room, decryption.event)]]))
            }
        }.record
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
                SummaryTestOutgoing.insert, Parameters(transaction, roomNid, kind, sealed.bytes, phase),
                effect: .changes([.outgoing: [.room(room)]]))
        }
    }

    /// Replaces the room's `m.tag` account data with `content`.
    func setTags(_ room: RoomId, content: String) async throws {
        try await write(.accountData, room: room) { txn, nid throws(StoreFailure) in
            try txn.execute(SummaryTestAccountData.upsert, Parameters(nid, "m.tag", Array(content.utf8)), effect: .bookkeeping)
        }
    }

    /// Adds a valid `m.direct` entry listing `room` for `user`.
    func setDirect(_ room: RoomId, user: UserId) async throws {
        try await write(.accountData, room: room) { txn, _ throws(StoreFailure) in
            try txn.execute(SummaryTestDirect.insert, Parameters(user.rawValue, room.rawValue), effect: .bookkeeping)
        }
    }

    /// Records the server's `m.heroes` and member counts for `room`.
    func setHint(_ room: RoomId, heroes: String, joined: Int64?, invited: Int64?) async throws {
        try await write(.membership, room: room) { txn, nid throws(StoreFailure) in
            try txn.execute(SummaryTestHint.upsert, Parameters(nid, Array(heroes.utf8), joined, invited), effect: .bookkeeping)
        }
    }

    /// Replaces the stored bytes of a state key's event with bytes that are not JSON (store damage).
    func damageState(_ room: RoomId, type: String, stateKey: String = "") async throws {
        try await write(.roomState, room: room) { txn, nid throws(StoreFailure) in
            try txn.execute(SummaryTestDamage.stateEvent, Parameters(nid, type, stateKey), effect: .bookkeeping)
        }
    }

    /// Marks `kind` at `scope` without changing a row, as a writer of that input does.
    func touch(_ kind: InputKind, scope: DirtyScope) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try txn.execute(SummaryTestTouch.meta, NoBindings(), effect: .changes([kind: [scope]]))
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

    /// Drains every `latestEventScan` mark; returns the chunks committed.
    func drainScans() async throws -> Int {
        var jobs = DeferredJobRegistry()
        try jobs.register(LatestEventScanJob(ownUser: Self.me, plaintext: plaintexts, previewWords: Self.words))
        return try await JobDrain(writer: writer, readers: readers, jobs: jobs, role: .app).drainAvailable().chunks.count
    }

    /// The audit of `rooms` for this package's projections (summary, list order, space graph): every stored row
    /// against the digest of a rebuild. The relations index is left out because state written by
    /// `RoomStateIngest` carries no event scopes, which that projection's incremental path needs.
    func audit(_ rooms: [RoomId]) async throws -> [ProjectionMismatch] {
        let names: Set<ProjectionName> = [RoomSummary.name, RoomListOrder.name, SpaceGraph.name]
        return try await ProjectionAudit(registry: registry, readers: readers).audit(rooms.map(DirtyScope.room)).mismatches
            .filter { names.contains($0.projection) }
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Applies one room delta inside its savepoint, as the batch applier does.
    private func apply(_ delta: RoomDelta) async throws {
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Runs `body` with the room's integer and marks `kind` at the room.
    private func write(
        _ kind: InputKind, room: RoomId, _ body: @Sendable (inout WriteTransaction, RoomNid) throws(StoreFailure) -> Void
    ) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try body(&txn, nid)
            try txn.execute(SummaryTestTouch.meta, NoBindings(), effect: .changes([kind: [.room(room)]]))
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
