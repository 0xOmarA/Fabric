import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Fabric never removes a message from this Mac by itself (owner 2026-11-23), against tuwunel with a nio peer: the
/// compaction job the runtime registers, far past any budget, keeps every encrypted message placed and decrypted.
@Suite(.serialized, .scratchDirectory)
struct SyncEngineEvictionTests {
    /// Bob (nio) sends 130 Megolm messages in an encrypted room shared with Alice; Alice's engine syncs the newest 20 and
    /// her pages fetch the rest, each page decrypting what it places. Alice reads the newest message, and the compaction
    /// job the runtime registers (`AccountCompaction`, every participant, over a store of every production module, a
    /// 1-byte budget) runs to its end: every message is still placed, decrypts to what Bob sent, and no decrypted
    /// payload, inbound session or key request changed. Fails if the job removed any of them (the eviction of DC 16
    /// removed the oldest messages and their decrypted text here).
    @Test
    func aStoreFarPastItsBudgetKeepsEveryEncryptedMessage() async throws {
        try await EngineFixture.with(schema: .production) { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            var sent: [EventId] = []
            for index in 0..<Self.messages {
                sent.append(try await bob.sendText("evict \(index)", to: room))
            }
            let newest = try #require(sent.last)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(newest, snapshot) != nil }
            let pages = EvictionPages(fixture: fixture, owner: owner)
            try await pages.fill(room, until: sent)
            try await owner.write { txn throws(StoreFailure) in try EvictionTestReceipt.markRead(newest, room: room, account: fixture.alice, in: &txn) }
            let decryptedBefore = try await owner.read { snapshot throws(StoreFailure) in
                try snapshot.query(EvictionTestCount.decryptedPayloads, NoBindings()).first ?? 0
            }
            let sessions = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(EvictionTestCount.sessions, NoBindings()).first ?? 0 }
            let keyRequests = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(EvictionTestCount.keyRequests, NoBindings()).first ?? 0 }
            let job = AccountCompaction.job(
                account: fixture.alice, decryption: owner.crypto.decryption, clock: owner.homeserverClock,
                checkpointer: WALCheckpointer(writer: owner.writer, profile: .host),
                policy: CompactionPolicy(
                    budget: .fixed(try FabricSync.StoreBytes(1)), periodCommits: 1, rowsPerChunk: CompactionPolicy.standard.rowsPerChunk,
                    negativeFetchCommits: CompactionPolicy.standard.negativeFetchCommits))

            // Act
            try await EvictionPages.drain(job, owner: owner)
            let placed = try await Self.placed(sent, in: room, owner: owner)
            let bodies = try await Self.bodies(of: sent, owner: owner)
            let decryptedAfter = try await owner.read { snapshot throws(StoreFailure) in
                try snapshot.query(EvictionTestCount.decryptedPayloads, NoBindings()).first ?? 0
            }
            let sessionsAfter = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(EvictionTestCount.sessions, NoBindings()).first ?? 0 }
            let keyRequestsAfter = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(EvictionTestCount.keyRequests, NoBindings()).first ?? 0 }
            await bob.stop()

            // Assert
            #expect(placed == Self.messages)
            #expect(bodies == (0..<Self.messages).map { "evict \($0)" })
            #expect(decryptedAfter == decryptedBefore)
            #expect(sessionsAfter == sessions && sessions >= 1)
            #expect(keyRequestsAfter == keyRequests)
            await owner.release()
        }
    }

    /// Bob's messages: the live sync's 20 (`SyncFilterLimits.liveCount`), a full back-pagination page of 100 and 10 more.
    static let messages = 130

    /// The decrypted bodies of `events`, `"-"` for an event without one.
    static func bodies(of events: [EventId], owner: EngineOwner) async throws -> [String] {
        try await owner.read { snapshot throws(StoreFailure) in
            try events.map { event throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) ?? "-" }
        }
    }

    /// Whether each of `events` is placed in the room's main sequence.
    static func placedFlags(_ events: [EventId], in room: RoomId, owner: EngineOwner) async throws -> [Bool] {
        try await owner.read { snapshot throws(StoreFailure) in
            try events.map { event throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
        }
    }

    /// How many of `events` are placed in the room's main sequence.
    static func placed(_ events: [EventId], in room: RoomId, owner: EngineOwner) async throws -> Int {
        try await owner.read { snapshot throws(StoreFailure) in
            var count = 0
            for event in events where try EngineProbes.placed(event, in: room, snapshot) {
                count += 1
            }
            return count
        }
    }
}

/// The pagination of Alice's open timeline over the owner's writer, as the app wires it: pages decrypt what they place.
struct EvictionPages: Sendable {
    /// The controller.
    let controller: PaginationController
    /// The owner.
    let owner: EngineOwner

    /// A controller over `owner` against `fixture`'s server.
    init(fixture: EngineFixture, owner: EngineOwner) {
        let settlement = FetchedEventSettlement(account: fixture.alice, payloads: DecryptionPayloads(decryption: owner.crypto.decryption))
        let time = fixture.net.clocks.timeSource
        let exchange = PageExchange(
            sender: fixture.net.coordinator, account: fixture.net.account, writer: owner.writer, settlement: settlement,
            anomalies: RoomAnomalies(kinds: owner.kinds), time: time)
        let focus = ContextLoader(
            sender: fixture.net.coordinator, account: fixture.net.account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: time)
        let threads = ThreadLoader(
            sender: fixture.net.coordinator, account: fixture.net.account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: time)
        controller = PaginationController(exchange: exchange, readers: owner.readers, focus: focus, threads: threads)
        self.owner = owner
    }

    /// Scrolls up into the room's newest gap until every one of `events` is placed (at most 30 demands).
    func fill(_ room: RoomId, until events: [EventId]) async throws {
        for _ in 0..<30 {
            if try await SyncEngineEvictionTests.placed(events, in: room, owner: owner) == events.count {
                return
            }
            guard let raw = try await owner.read({ snapshot throws(StoreFailure) in try snapshot.query(EvictionTestGap.newestOfMain, room.rawValue).first }) else {
                return
            }
            _ = await controller.paginate(.notificationGapFill(try GapID(raw)))
        }
    }

    /// Runs `job` until it reports drained.
    static func drain(_ job: CompactionJob, owner: EngineOwner) async throws {
        for _ in 0..<500 {
            guard case .chunk(let plan) = try await owner.read({ snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }) else {
                return
            }
            let output = try await job.compute(plan)
            _ = try await owner.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
        }
    }
}

/// The room's newest gap in its main sequence.
enum EvictionTestGap: StoreQuery {
    /// By room ID.
    case newestOfMain

    /// The room ID.
    typealias Bindings = String
    /// The gap ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.gap_id FROM timeline_sequence AS s JOIN timeline_item AS i ON i.sequence_id = s.sequence_id
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE r.room_id = ?1 AND s.role = 1 AND i.kind = 2 ORDER BY i.order_key DESC LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts the test compares across the eviction.
enum EvictionTestCount: StoreQuery {
    /// Inbound Megolm sessions.
    case sessions
    /// Key-request intents ever recorded.
    case keyRequests
    /// Decrypted payloads of room events.
    case decryptedPayloads

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .sessions: "SELECT count(*) FROM inbound_megolm"
        case .keyRequests: "SELECT count(*) FROM key_request"
        case .decryptedPayloads: "SELECT count(*) FROM decrypted_event"
        }
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Alice's own read receipt, written as the receipt ingest would have.
enum EvictionTestReceipt: StoreStatement {
    /// An unthreaded `m.read` at a placed event.
    case ownRead

    /// Room, user, event.
    typealias Bindings = Parameters<RoomNid, UserNid, EventNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO receipt (room_nid, user_nid, receipt_type, raw_type, thread, thread_root_nid, event_nid, receipt_ts,
                                        resolved_key, updated_commit)
        SELECT ?1, ?2, 1, 'm.read', 1, -1, ?3, NULL, order_key, 0 FROM timeline_item WHERE event_nid = ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }

    /// Marks `event` read by `account`.
    static func markRead(_ event: EventId, room: RoomId, account: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let reference) = try txn.lookup(event) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the read event is not stored"))
        }
        try txn.execute(Self.ownRead, Parameters(try txn.intern(room), try txn.intern(account), reference.nid), effect: .changes([.receipts: [.room(room)]]))
    }
}
