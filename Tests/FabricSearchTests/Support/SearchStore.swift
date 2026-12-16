import CryptoKit
import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// An account store of DC's `datacore`, `work`, `sync` and `search` modules with `SearchIndex` registered, in a
/// folder of the test's scratch scope (the suite carries `.scratchDirectory`).
///
/// Events are stored the way DC's timeline writers store them (the received bytes, `timeline` marked at the
/// event), together with the effective content pointer the relations index would write in the same transaction
/// (`event_effective`, `relations` marked at the event): FabricSearch reads that table, and the relations index
/// lives in FabricSync, which this target does not link. Decrypted payloads come from `TestPlaintext`, and a
/// decryption marks `decryption` at the event as EI's does.
struct SearchStore {
    /// The account's own user.
    static let alice = TestIDs.user("@alice:fabric.test")
    /// Another user.
    static let bob = TestIDs.user("@bob:fabric.test")
    /// The homeserver clock reading every test uses: 2025-01-01T00:00:00Z.
    static let receiveLimit = ServerInstant(milliseconds: 1_735_689_600_000)

    /// The store's folder.
    let root: URL
    /// The store.
    let location: StoreLocation
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The registry, for the audit.
    let registry: ProjectionRegistry
    /// Decrypted payloads.
    let plaintext: TestPlaintext

    /// The schema modules of the store.
    static func modules(extra: [any SchemaModule.Type] = []) throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore([DataCoreModule.self, WorkModule.self, SyncModule.self, SearchModule.self] + extra)
    }

    /// A fresh store in a new scratch folder, cloned from the process's template of these modules (`StoreTemplates`),
    /// off the cooperative pool.
    static func make(named name: String = "search", extra: [any SchemaModule.Type] = []) async throws -> SearchStore {
        let root = try TestScratch.newFolder(named: name)
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        _ = try await StoreTemplates.createAccountStore(location, modules: try modules(extra: extra), creator: .app)
        return try await open(root: root, extra: extra)
    }

    /// The store in `root`, opened again with `stages` as its only projections (the search file's store stage, without
    /// the blind index), every commit told to a feed nobody reads.
    static func open(root: URL, stages: [any Projection]) async throws -> SearchStore {
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let keys = FixedKeys()
        let registry = try ProjectionRegistry(stages)
        let lease = try await FileLeaseAcquirer(modules: try modules(), build: BuildIdentity.buildNumber).acquire(location, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: location, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed(), checkpoints: .standard)
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        return SearchStore(root: root, location: location, writer: writer, readers: readers, registry: registry, plaintext: TestPlaintext())
    }

    /// The store in `root`, opened again with a new writer and readers (a relaunch); `checkpoints` is the writer's
    /// background checkpointing (a crash world passes `.manual`, so nothing writes the files between its boundaries).
    static func open(
        root: URL, plaintext: TestPlaintext = TestPlaintext(), checkpoints: CheckpointPolicy = .standard, extra: [any SchemaModule.Type] = []
    ) async throws -> SearchStore {
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let keys = FixedKeys()
        let registry = try ProjectionRegistry([
            SearchIndex(ownUser: alice, plaintext: plaintext, clock: FixedSearchReceiveClock(receiveLimit))
        ])
        let lease = try await FileLeaseAcquirer(modules: try modules(extra: extra), build: BuildIdentity.buildNumber)
            .acquire(location, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: location, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed(), checkpoints: checkpoints)
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        return SearchStore(root: root, location: location, writer: writer, readers: readers, registry: registry, plaintext: plaintext)
    }

    /// The deferred jobs of FabricSearch, the back-fill taking `chunk` documents a chunk; the verification job samples
    /// from a fixed seed, so a verification run checks the same documents on every run.
    func jobs(
        sampler: any VerificationSampler = SeededVerificationSampler(seed: 14_8), chunk: SearchIndexChunk = .standard
    ) throws -> DeferredJobRegistry {
        var jobs = DeferredJobRegistry()
        try jobs.register(SearchIndexJob(plaintext: plaintext, clock: FixedSearchReceiveClock(Self.receiveLimit), chunk: chunk))
        try jobs.register(SearchVerificationJob(sampler: sampler))
        return jobs
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await writer.write(.commandImport(TraceID.random()), context: Self.context, body).value
    }

    /// Runs `body` on one reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Stores `events` in `room` in one transaction, each with its effective content pointer.
    func store(_ events: [TestEvent], in room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            for event in events {
                try Self.insert(event, room: room, roomNid: roomNid, in: &txn)
            }
        }
    }

    /// Stores each batch of `events` in its own transaction, `perTransaction` events at a time.
    func store(_ events: [TestEvent], in room: RoomId, perTransaction: Int) async throws {
        var start = 0
        while start < events.count {
            try await store(Array(events[start..<min(start + perTransaction, events.count)]), in: room)
            start += perTransaction
        }
    }

    /// Stores `event` in `room`, runs the projections inside the transaction and returns the virtual-machine steps
    /// they ran (Law 11: the work of the projection pass, bounded by the change, not by the room).
    func projectionSteps(storing event: TestEvent, in room: RoomId) async throws -> Int64 {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try Self.insert(event, room: room, roomNid: roomNid, in: &txn)
            try txn.runProjections(Set(ProjectionStage.allCases), restrictedTo: .everything)
            return txn.projectionSteps
        }
    }

    /// Gives `event` (stored encrypted) the decrypted payload `type`/`content`, as a late key does: the payload
    /// becomes readable, the content version changes, and `decryption` is marked at the event.
    func decrypt(_ event: TestEvent, in room: RoomId, type: String = "m.room.message", content: JSONValue) async throws {
        try await decrypt([event], in: room, type: type, contents: [content])
    }

    /// Records that no key will ever decrypt `event`, as EI does for a damaged message: its decryption state changes and
    /// the index sees it on the decryption mark the change writes; its effective content stays the event's own.
    func damage(_ event: TestEvent, in room: RoomId) async throws {
        let plaintext = self.plaintext
        try await write { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event.id) else {
                return
            }
            plaintext.setNeverReadable(reference.nid)
            let version = Self.version(event.raw, decryption: [])
            try txn.execute(
                TestTimelineSQL.writeEffectiveVersion, Parameters(reference.nid, version),
                effect: .changes([.decryption: [.event(room, event.id)]]))
        }
    }

    /// Decrypts several events in one transaction.
    func decrypt(_ events: [TestEvent], in room: RoomId, type: String = "m.room.message", contents: [JSONValue]) async throws {
        let plaintext = self.plaintext
        try await write { txn throws(StoreFailure) in
            for (event, content) in zip(events, contents) {
                guard case .interned(let reference) = try txn.lookup(event.id) else {
                    continue
                }
                plaintext.set(reference.nid, type: type, content: content)
                let version = Self.version(event.raw, decryption: content.encoded())
                try txn.execute(
                    TestTimelineSQL.writeEffectiveVersion, Parameters(reference.nid, version),
                    effect: .changes([.decryption: [.event(room, event.id)], .relations: [.event(room, event.id)]]))
            }
        }
    }

    /// Stores `edit` and makes it `original`'s winning edit, as the relations index would.
    func edit(_ original: TestEvent, with edit: TestEvent, in room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try Self.insert(edit, room: room, roomNid: roomNid, in: &txn)
            guard case .interned(let target) = try txn.lookup(original.id), case .interned(let editRef) = try txn.lookup(edit.id) else {
                return
            }
            try txn.execute(
                TestTimelineSQL.writeEffectiveEdit, Parameters(target.nid, editRef.nid, Self.version(original.raw + edit.raw, decryption: [])),
                effect: .changes([.relations: [.room(room), .event(room, original.id)]]))
        }
    }

    /// Replaces `event`'s bytes with its redacted form, as `RedactionCascade` does.
    func redact(_ event: TestEvent, in room: RoomId) async throws {
        let redacted = TestEvent(id: event.id, type: event.type, sender: event.sender, timestamp: event.timestamp, content: [:])
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let by = try txn.intern(TestIDs.event("redaction-\(event.id.rawValue.dropFirst())"), receivedIn: roomNid)
            guard case .interned(let target) = try txn.lookup(event.id) else {
                return
            }
            try txn.execute(
                TestTimelineSQL.redactEvent, Parameters(target.nid, redacted.raw, Int64(redacted.raw.count), by.nid),
                effect: .changes([.redactions: [.event(room, event.id)]]))
            try txn.execute(
                TestTimelineSQL.writeEffectiveVersion, Parameters(target.nid, Self.version(redacted.raw, decryption: [])),
                effect: .changes([.relations: [.event(room, event.id)]]))
        }
    }

    /// Deletes `event`'s rows as eviction does, marking `timeline` at the event in the same transaction.
    func evict(_ event: TestEvent, in room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            guard case .interned(let target) = try txn.lookup(event.id) else {
                return
            }
            try txn.execute(EventEviction.event, target.nid, effect: .changes([.timeline: [.room(room), .event(room, event.id)]]))
            try txn.execute(EventEviction.effective, target.nid, effect: .changes([.relations: [.event(room, event.id)]]))
        }
    }

    /// Deletes every event of `events` as eviction does, in one transaction, marking `timeline` at each event.
    func evict(_ events: [TestEvent], in room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            for event in events {
                guard case .interned(let target) = try txn.lookup(event.id) else {
                    continue
                }
                try txn.execute(EventEviction.event, target.nid, effect: .changes([.timeline: [.room(room), .event(room, event.id)]]))
                try txn.execute(EventEviction.effective, target.nid, effect: .changes([.relations: [.event(room, event.id)]]))
            }
        }
    }

    /// Makes `top` the first item of `room`'s main sequence.
    func setTop(_ top: TopItem, of room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TimelineWrite.clearItems, roomNid, effect: .changes([.timeline: [.room(room)]]))
            try txn.execute(TimelineWrite.clearGaps, roomNid, effect: .changes([.timeline: [.room(room)]]))
            try txn.execute(TimelineWrite.mainSequence, roomNid, effect: .changes([.timeline: [.room(room)]]))
            switch top {
            case .gap:
                try txn.execute(TimelineWrite.gap, roomNid, effect: .changes([.timeline: [.room(room)]]))
                try txn.execute(TimelineWrite.gapItem, roomNid, effect: .changes([.timeline: [.room(room)]]))
            case .roomStart:
                try txn.execute(TestTimelineSQL.insertBoundary, Parameters(roomNid, Int64(1)), effect: .changes([.timeline: [.room(room)]]))
            case .visibilityLimit:
                try txn.execute(TestTimelineSQL.insertBoundary, Parameters(roomNid, Int64(2)), effect: .changes([.timeline: [.room(room)]]))
            }
        }
    }

    /// Replaces `room`'s main sequence with `items`, oldest first, each at its own order key; the events must be stored
    /// already. Gap IDs are the room's integer times 1,000 plus the item's place, so rooms never share one.
    func setMain(_ items: [MainItem], of room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TimelineWrite.clearItems, roomNid, effect: .changes([.timeline: [.room(room)]]))
            try txn.execute(TimelineWrite.clearGaps, roomNid, effect: .changes([.timeline: [.room(room)]]))
            try txn.execute(TimelineWrite.mainSequence, roomNid, effect: .changes([.timeline: [.room(room)]]))
            for (place, item) in items.enumerated() {
                let key: [UInt8] = [UInt8(truncatingIfNeeded: place >> 8), UInt8(truncatingIfNeeded: place), 0x80]
                switch item {
                case .event(let event):
                    guard case .interned(let reference) = try txn.lookup(event.id) else {
                        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "setMain: store the event first"))
                    }
                    try txn.execute(MainItemWrite.event, Parameters(roomNid, key, reference.nid.value), effect: .changes([.timeline: [.room(room)]]))
                case .gap:
                    let gap = roomNid.value * 1_000 + Int64(place)
                    try txn.execute(TestTimelineSQL.insertMainGap, Parameters(gap, roomNid), effect: .changes([.timeline: [.room(room)]]))
                    try txn.execute(MainItemWrite.gapItem, Parameters(roomNid, key, gap), effect: .changes([.timeline: [.room(room)]]))
                case .roomStart:
                    try txn.execute(MainItemWrite.boundary, Parameters(roomNid, key, Int64(1)), effect: .changes([.timeline: [.room(room)]]))
                case .visibilityLimit:
                    try txn.execute(MainItemWrite.boundary, Parameters(roomNid, key, Int64(2)), effect: .changes([.timeline: [.room(room)]]))
                }
            }
        }
    }

    /// Marks `events` as arrived by a backward page (`first_arrival` 4), as scrolling or the history fetch places them;
    /// stored events arrive by live sync otherwise.
    func paged(_ events: [TestEvent]) async throws {
        try await write { txn throws(StoreFailure) in
            for event in events {
                guard case .interned(let reference) = try txn.lookup(event.id) else {
                    continue
                }
                try txn.execute(TestTimelineSQL.setArrival, Parameters(reference.nid, Int64(4)), effect: .bookkeeping)
            }
        }
    }

    /// Records the account's membership and the room's members, as the state writer does.
    func setRoom(
        _ room: RoomId, own: OwnMembership, name: String? = nil, alias: String? = nil, topic: String? = nil, members: [TestMember] = []
    ) async throws {
        try await write { txn throws(StoreFailure) in
            try Self.record(room, own: own, name: name, alias: alias, topic: topic, members: members, in: &txn)
        }
    }

    /// Records joined rooms with their names in one transaction, as `setRoom` records each.
    func setRooms(named rooms: [(room: RoomId, name: String)]) async throws {
        try await write { txn throws(StoreFailure) in
            for entry in rooms {
                try Self.record(entry.room, own: .joined, name: entry.name, alias: nil, topic: nil, members: [], in: &txn)
            }
        }
    }

    /// The writes of `setRoom`.
    private static func record(
        _ room: RoomId, own: OwnMembership, name: String?, alias: String?, topic: String?, members: [TestMember], in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let roomNid = try txn.intern(room)
        try txn.execute(TestTimelineSQL.writeMeta, Parameters(roomNid, own.rawValue), effect: .changes([.membership: [.room(room)]]))
        var stateEvents: [(type: String, key: String, content: JSONValue)] = []
        if let name {
            stateEvents.append(("m.room.name", "", ["name": .string(name)]))
        }
        if let alias {
            stateEvents.append(("m.room.canonical_alias", "", ["alias": .string(alias)]))
        }
        if let topic {
            stateEvents.append(("m.room.topic", "", ["topic": .string(topic)]))
        }
        for member in members {
            var content: JSONValue = ["membership": .string(member.membership)]
            if let displayName = member.displayName {
                content = ["membership": .string(member.membership), "displayname": .string(displayName)]
            }
            stateEvents.append(("m.room.member", member.user.rawValue, content))
            let userNid = try txn.intern(member.user)
            try txn.execute(
                TestTimelineSQL.writeMember, Parameters(roomNid, userNid, member.user.rawValue, member.code, member.displayName),
                effect: .changes([.membership: [.room(room)]]))
        }
        for (index, state) in stateEvents.enumerated() {
            let id = TestIDs.event("state-\(room.rawValue.dropFirst().prefix(8))-\(state.type)-\(index)-\(state.key.count)")
            let event = TestEvent(id: id, type: state.type, timestamp: 1, content: state.content)
            let reference = try txn.intern(event.id, receivedIn: roomNid)
            let sender = try txn.intern(event.sender)
            try txn.execute(
                TestTimelineSQL.writeStateEvent,
                Parameters(reference.nid, roomNid, sender, event.type, state.key, event.raw, Int64(event.raw.count)),
                effect: .changes([.roomState: [.room(room)]]))
            try txn.execute(
                TestTimelineSQL.writeCurrentState, Parameters(roomNid, event.type, state.key, reference.nid), effect: .changes([.roomState: [.room(room)]]))
        }
        try txn.execute(TestTimelineSQL.writeCount, roomNid, effect: .changes([.membership: [.room(room)]]))
    }

    /// The first page of `text` in `scope`.
    func search(_ text: String, scope: SearchScope = .account, sequence: UInt64 = 1) async throws -> SearchPage {
        let session = SearchSession(readers: readers, damage: RecordingDamage())
        guard case .page(let page) = try await session.firstPage(SearchQuery(text: UserText(text), scope: scope, sequence: sequence)) else {
            throw SearchStoreError.superseded
        }
        return page
    }

    /// Every hit of `text` in `scope`, page after page.
    func searchAll(_ text: String, scope: SearchScope = .account) async throws -> [SearchHit] {
        let session = SearchSession(readers: readers, damage: RecordingDamage())
        let query = SearchQuery(text: UserText(text), scope: scope, sequence: 1)
        guard case .page(var page) = try await session.firstPage(query) else {
            throw SearchStoreError.superseded
        }
        var hits = page.hits
        while case .more(let cursor) = page.continuation {
            guard case .page(let next) = try await session.nextPage(query, after: cursor) else {
                throw SearchStoreError.superseded
            }
            page = next
            hits += next.hits
        }
        return hits
    }

    /// The coverage of `room` as a room-scoped query reports it.
    func coverage(of room: RoomId) async throws -> SearchCoverage? {
        try await search("zzzz-no-such-term", scope: .rooms(SearchRooms(single: room))).coverage[room]
    }

    /// Drains every FabricSearch job until a pass commits nothing (a job settled early in a pass, such as the
    /// index job before a rebuild queued work for it, runs again in the next pass, as the runtime's next wakeup
    /// would run it); returns every pass's chunks. Throws `drainDidNotSettle` after `passLimit` passes that all
    /// committed work, so a job that keeps re-creating its own work fails the test instead of hanging it. The back-fill
    /// takes `chunk` documents a chunk.
    ///
    /// The drain runs on a manual clock nobody advances and without jitter: a chunk that fails starts a backoff that
    /// never ends inside this drain, so the failed job settles for the rest of it, whatever the machine's speed.
    func drain(passLimit: Int = 1_000, chunk: SearchIndexChunk = .standard) async throws -> [JobName] {
        let drain = JobDrain(writer: writer, readers: readers, jobs: try jobs(chunk: chunk), role: .app, time: ManualTimeSource().timeSource, jitter: .none)
        var chunks: [JobName] = []
        for _ in 0..<passLimit {
            let pass = try await drain.drainAvailable()
            guard !pass.chunks.isEmpty else {
                return chunks
            }
            chunks += pass.chunks
        }
        throw SearchStoreError.drainDidNotSettle
    }

    /// The audit of `rooms`: stored rows against the digest of a rebuild.
    func audit(_ rooms: [RoomId]) async throws -> ProjectionAuditReport {
        try await ProjectionAudit(registry: registry, readers: readers).audit(rooms.map(DirtyScope.room))
    }

    /// Releases the writer.
    func close() async {
        await writer.release()
    }

    /// The instant every commit of `context` is stamped with: one never-advanced manual clock's continuous reading,
    /// never the system clock (docs/TESTING.md rule 2), as `CommitInstants` stamps the notify fixtures' commits. A test
    /// that orders commits by instant names later ones with `commitInstant.advanced(by:)`.
    static let commitInstant = ManualTimeSource().continuous.continuousInstant

    /// A commit context for tests.
    static var context: CommitContext {
        CommitContext(attention: .none, now: commitInstant, receivedAt: commitInstant)
    }

    /// A content version: SHA-256 of the stored bytes and the decryption bytes.
    static func version(_ raw: [UInt8], decryption: [UInt8]) -> [UInt8] {
        Array(SHA256.hash(data: Data(raw + [0] + decryption)))
    }

    /// Inserts one event and its effective content pointer.
    private static func insert(_ event: TestEvent, room: RoomId, roomNid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        let reference = try txn.intern(event.id, receivedIn: roomNid)
        let sender = try txn.intern(event.sender)
        try txn.execute(
            TestTimelineSQL.insertEventIfAbsent,
            Parameters(reference.nid, roomNid, sender, event.type, event.timestamp, event.malformed ? 3 : 1, event.raw, Int64(event.raw.count)),
            effect: .changes([.timeline: [.room(room), .event(room, event.id)]]))
        try txn.execute(
            TestTimelineSQL.writeEffectiveVersion, Parameters(reference.nid, version(event.raw, decryption: [])),
            effect: .changes([.relations: [.event(room, event.id)]]))
    }
}

/// The first item of a room's main sequence.
enum TopItem: Sendable {
    /// A gap: older history may exist.
    case gap
    /// The room-start boundary.
    case roomStart
    /// The visibility-limit boundary.
    case visibilityLimit
}

/// One item of a room's main sequence, for `SearchStore.setMain`.
enum MainItem: Sendable {
    /// A stored event.
    case event(TestEvent)
    /// A gap.
    case gap
    /// The room-start boundary.
    case roomStart
    /// The visibility-limit boundary.
    case visibilityLimit
}

/// One member a test records.
struct TestMember: Sendable {
    /// The user.
    let user: UserId
    /// `join`, `invite` or `leave`.
    let membership: String
    /// The display name, if any.
    let displayName: String?

    /// The `Membership` code.
    var code: Int64 {
        switch membership {
        case "join": 1
        case "invite": 2
        default: 4
        }
    }
}

/// Why a fixture call failed.
enum SearchStoreError: Error {
    /// A query the fixture ran alone was superseded.
    case superseded
    /// The jobs still committed work after the drain's pass limit.
    case drainDidNotSettle
}

/// Decrypted payloads a test sets, keyed by event.
final class TestPlaintext: SearchPlaintextSource {
    /// The payloads.
    private let payloads = Mutex<[EventNid: SearchPlaintext]>([:])

    /// No payloads.
    init() {}

    /// Sets the payload of `event`.
    func set(_ event: EventNid, type: String, content: JSONValue) {
        payloads.withLock { $0[event] = .decrypted(type: type, content: RawJSON(bytes: content.encoded())) }
    }

    /// Says that no key will ever decrypt `event` (EI's damaged or reused-index message).
    func setNeverReadable(_ event: EventNid) {
        payloads.withLock { $0[event] = .neverReadable }
    }

    /// The payload, or waiting.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchPlaintext {
        payloads.withLock { $0[event] ?? .waiting }
    }

    /// The payload, or waiting.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchPlaintext {
        payloads.withLock { $0[event] ?? .waiting }
    }
}

/// Records damage reports.
final class RecordingDamage: SearchDamageSink {
    /// The reported targets, in order.
    private let reports = Mutex<[SearchRebuildTarget]>([])

    /// No reports yet.
    init() {}

    /// The reported targets, in order.
    var targets: [SearchRebuildTarget] { reports.withLock { $0 } }

    /// Records a report.
    func damaged(_ target: SearchRebuildTarget) async {
        reports.withLock { $0.append(target) }
    }
}

/// Records damage reports and requests each target's rebuild in a write of `store`, as the account runtime's sink
/// does, so the next drain runs the rebuild.
final class RequestingDamage: SearchDamageSink {
    /// The store the requests are written to.
    private let store: SearchStore
    /// The reported targets, in order.
    private let reports = Mutex<[SearchRebuildTarget]>([])

    /// A sink writing to `store`.
    init(store: SearchStore) {
        self.store = store
    }

    /// The reported targets, in order.
    var targets: [SearchRebuildTarget] { reports.withLock { $0 } }

    /// Records the report and writes the rebuild request; a failed write leaves no request, which the tests see.
    func damaged(_ target: SearchRebuildTarget) async {
        reports.withLock { $0.append(target) }
        _ = try? await store.write { txn throws(StoreFailure) in
            try SearchVerificationJob.requestRebuild(of: target, in: &txn)
        }
    }
}

/// A verification sampler drawing from a fixed seed, so every run of a test samples the same documents.
final class SeededVerificationSampler: VerificationSampler {
    /// The generator, advanced by every draw.
    private let generator: Mutex<SplitMix64>

    /// A sampler starting at `seed`.
    init(seed: UInt64) {
        generator = Mutex(SplitMix64(seed: seed))
    }

    /// The next seeded value in `range`.
    func position(in range: ClosedRange<Int64>) -> Int64 {
        generator.withLock { Int64.random(in: range, using: &$0) }
    }
}

/// A sealing key source holding one fixed key.
final class FixedKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey?

    /// SHA-256 of a constant.
    init() {
        key = try? SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric search tests".utf8)))))
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        key.map(SealingKeyRead.available) ?? .unavailable(.locked)
    }
}
