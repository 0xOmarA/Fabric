import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Synchronization
import Testing

/// `sync.carryHeld` (DC 9.10; PLAN W12.4 build note d): what a retired guest store held is published from the user's
/// new store into the rooms it holds as joined, once, and only after the guest's owner can no longer commit to it.
@Suite(.serialized, .scratchDirectory)
struct CarryHeldJobTests {
    /// The room both stores hold as joined.
    static let shared = try! RoomId("!shared:example.org")
    /// A room only the guest's store holds.
    static let guestOnly = try! RoomId("!guestonly:example.org")

    /// The guest's held read receipt, marked-unread flag and direct chat in the shared room reach the new store as the
    /// member's own commands would (a read position at the held event, one publishing intent per marker, one `m.direct`
    /// edit), the room the new store does not hold gets nothing, and the source is recorded so the job drains.
    @Test func heldValuesReachTheJoinedRoomsOfTheNewStoreOnce() async throws {
        // Arrange
        let guest = try await HeldGuestStore.make(rooms: [Self.shared, Self.guestOnly])
        let member = try await CarryTarget.make(joined: Self.shared)
        let sources = ScriptedHeldSources(source: guest.key, readers: guest.harness.fixture.readers, ownerMayCommit: false)
        let job = CarryHeldJob(account: UnreadFixture.me, kinds: member.kinds, sources: sources)

        // Act
        let outcome = try await member.runChunk(job)
        let drained = try await member.isDrained(job)
        let position = try await member.fixture.position(Self.shared, scope: .main)
        let heldKey = try await member.fixture.orderKey(of: "$read0")
        let intents = try await member.intentKinds()
        let pendingDirect = try await member.pendingDirectEdits()

        // Assert
        #expect(outcome == .progressed(processed: 3))
        #expect(drained)
        #expect(Self.key(of: position) == heldKey)
        #expect(intents == ["sync.publishMarker", "sync.publishMarker", "sync.sharedDocumentEdit"])
        #expect(pendingDirect == 1)
    }

    /// While the guest's previous owner may still commit (its `owner.lock` is held), the chunk fails as transient and
    /// writes nothing; once the lock is free the same chunk carries the values.
    @Test func carryingWaitsUntilTheGuestsOwnerCanNoLongerCommit() async throws {
        // Arrange
        let guest = try await HeldGuestStore.make(rooms: [Self.shared])
        let member = try await CarryTarget.make(joined: Self.shared)
        let sources = ScriptedHeldSources(source: guest.key, readers: guest.harness.fixture.readers, ownerMayCommit: true)
        let job = CarryHeldJob(account: UnreadFixture.me, kinds: member.kinds, sources: sources)

        // Act
        let waiting = try await member.computeFailure(job)
        let intentsWhileWaiting = try await member.intentKinds()
        sources.releaseOwner()
        let outcome = try await member.runChunk(job)

        // Assert
        #expect(waiting == .classified(.storageTransient))
        #expect(intentsWhileWaiting.isEmpty)
        #expect(outcome == .progressed(processed: 3))
    }

    /// The key of an effective read position.
    private static func key(of position: ReadPositionResult) -> OrderKey? {
        guard case .at(let effective) = position else {
            return nil
        }
        return effective.key
    }
}

/// A guest's store: its rooms joined with Alice's two messages (`$first<n>`, `$read<n>` in the n-th room), its markers
/// held locally (a read receipt at `$read<n>` and the room marked unread, through the production marker import), and
/// each room held as a direct chat with Alice.
struct HeldGuestStore {
    /// The store and its marker import.
    let harness: MarkerHarness

    /// The store's account key.
    var key: AccountKey { harness.fixture.schema.store.account }

    /// A guest store holding `rooms`.
    static func make(rooms: [RoomId]) async throws -> HeldGuestStore {
        let harness = try await MarkerHarness.make(room: rooms[0], others: Array(rooms.dropFirst()), publication: .heldLocally)
        for (index, room) in rooms.enumerated() {
            try await harness.fixture.sync(room, [.message("$first\(index)"), .message("$read\(index)")], edges: try UnreadEdges.first())
            let read = try EventId("$read\(index)")
            try await harness.submitAndImport(
                MarkReadCommand(room: room, event: read, thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))
            try await harness.submitAndImport(SetMarkedUnreadCommand(room: room, flag: .yes))
            try await harness.fixture.write { txn throws(StoreFailure) in
                let nid = try txn.intern(room)
                let inviter = try txn.intern(UnreadFixture.alice)
                try txn.execute(TestHeldDirect.hold, Parameters(nid, inviter), effect: .bookkeeping)
            }
        }
        return HeldGuestStore(harness: harness)
    }
}

/// The member's new store: `joined` joined with the first room's two messages after its first sync, with the kinds the
/// carry's intents use registered.
struct CarryTarget {
    /// The store.
    let fixture: UnreadFixture
    /// The registered kinds.
    let kinds: IntentKindRegistry

    /// A new store holding `joined`.
    static func make(joined: RoomId) async throws -> CarryTarget {
        let fixture = try await UnreadFixture.make()
        try await fixture.join(joined)
        try await fixture.sync(joined, [.message("$first0"), .message("$read0")], edges: try UnreadEdges.first())
        try await fixture.write { txn throws(StoreFailure) in
            try txn.execute(TestLifecycle.initialized, NoBindings(), effect: .bookkeeping)
        }
        let server = ScriptedMarkerServer()
        let editor = SharedDocumentEditor(account: UnreadFixture.me, accountKey: fixture.schema.store.account, sender: server)
        var kinds = IntentKindRegistry()
        try kinds.register(PublishMarkerKind(account: UnreadFixture.me, accountKey: fixture.schema.store.account, sender: server))
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        return CarryTarget(fixture: fixture, kinds: kinds)
    }

    /// Prepares, computes and commits one chunk.
    func runChunk(_ job: CarryHeldJob) async throws -> JobOutcome {
        guard case .chunk(let source) = try await fixture.read({ txn throws(StoreFailure) in try job.prepareChunk(txn) }) else {
            throw CarryTargetError.noChunk
        }
        let values = try await job.compute(source)
        return try await fixture.write { txn throws(StoreFailure) in try job.commit(values, in: &txn) }
    }

    /// The failure computing the next chunk ends with.
    func computeFailure(_ job: CarryHeldJob) async throws -> JobFailure? {
        guard case .chunk(let source) = try await fixture.read({ txn throws(StoreFailure) in try job.prepareChunk(txn) }) else {
            throw CarryTargetError.noChunk
        }
        do throws(JobFailure) {
            _ = try await job.compute(source)
            return nil
        } catch {
            return error
        }
    }

    /// Whether the job plans no further chunk.
    func isDrained(_ job: CarryHeldJob) async throws -> Bool {
        guard case .drained = try await fixture.read({ txn throws(StoreFailure) in try job.prepareChunk(txn) }) else {
            return false
        }
        return true
    }

    /// The kinds of every intent, in creation order.
    func intentKinds() async throws -> [String] {
        try await fixture.read { txn throws(StoreFailure) in try txn.query(CarryProbe.intentKinds, NoBindings()) }
    }

    /// The pending `m.direct` edits.
    func pendingDirectEdits() async throws -> Int {
        try await fixture.read { txn throws(StoreFailure) in try txn.query(CarryProbe.pendingEdits, NoBindings()).count }
    }
}

/// Why a carry target gave up.
enum CarryTargetError: Error {
    /// The job planned no chunk.
    case noChunk
}

/// Held-value sources over one guest store whose owner lock the test holds or frees.
final class ScriptedHeldSources: HeldValueSources {
    /// The one source.
    let sources: [AccountKey]
    /// Its readers.
    private let readers: ReaderPool
    /// Whether its owner may still commit.
    private let ownerMayCommit: Mutex<Bool>

    /// Sources over `source`'s `readers`.
    init(source: AccountKey, readers: ReaderPool, ownerMayCommit: Bool) {
        sources = [source]
        self.readers = readers
        self.ownerMayCommit = Mutex(ownerMayCommit)
    }

    /// Frees the owner lock.
    func releaseOwner() {
        ownerMayCommit.withLock { $0 = false }
    }

    /// The readers.
    func open(_ source: AccountKey) async -> HeldSourceOpening {
        .readers(readers)
    }

    /// Whether the owner lock is held.
    func previousOwnerMayCommit(_ source: AccountKey) async -> Bool {
        ownerMayCommit.withLock { $0 }
    }
}

/// Writes a held direct chat as a guest's accepted invite does.
private enum TestHeldDirect: StoreStatement {
    /// One row.
    case hold

    /// Room and inviter.
    typealias Bindings = Parameters<RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString { "INSERT INTO direct_held (room_nid, inviter_nid, held_commit) VALUES (?1, ?2, 1)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Marks the store's first sync committed.
private enum TestLifecycle: StoreStatement {
    /// `initialized`.
    case initialized

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE store_meta SET lifecycle = 3 WHERE id = 1" }
    /// `core`.
    var module: SchemaModuleID { .core }
}

/// Reads of the carry's results.
private enum CarryProbe: StoreQuery {
    /// Every intent's kind.
    case intentKinds
    /// Every pending shared-document edit's key.
    case pendingEdits

    /// No parameters.
    typealias Bindings = NoBindings
    /// One text column.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .intentKinds: "SELECT kind FROM intent ORDER BY created_commit, rowid"
        case .pendingEdits: "SELECT CAST(doc_key AS TEXT) FROM shared_document_pending"
        }
    }
    /// The module of the table.
    var module: SchemaModuleID {
        switch self {
        case .intentKinds: WorkModule.id
        case .pendingEdits: .sync
        }
    }
}
