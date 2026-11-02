import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import Foundation

/// An account store for the room-settings reads (DC 12.1, 9.8): a store cloned from the process's template, its fenced
/// writer with the relations index, one reader pool, and the writes the sync pipeline would make (joins from complete
/// or skeleton state, account data, `m.direct` entries). No engine, no inbox and no server: the settings readers are
/// pure reads of what sync stored, so their tests pay only for the clone and the commits they make.
///
/// `AdminHarness` composes one for the administration kinds.
///
/// ```swift
/// let store = try await SettingsStoreHarness.make()
/// try await store.join(AdminHarness.room)
/// let acl = try await store.read { snapshot throws(StoreFailure) in try RoomSettings.serverAcl(of: AdminHarness.room, in: snapshot) }
/// ```
struct SettingsStoreHarness {
    /// The store.
    let schema: SchemaFixture
    /// The writer.
    let writer: FencedWriter
    /// The one reader pool every read of the harness uses.
    let readers: ReaderPool
    /// The writer's change feed.
    let feed: ChangeFeed

    /// A store cloned from the template of DC's modules, acquired by the app, with the relations index registered.
    static func make() async throws -> SettingsStoreHarness {
        let schema = try await SchemaFixture.templated()
        let registry = try ProjectionRegistry([RelationsIndex(ownUser: AdminHarness.me, plaintext: TestPlaintexts())])
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber).acquire(schema.store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: registry, sealing: schema.keys, feed: feed)
        return SettingsStoreHarness(schema: schema, writer: writer, readers: try schema.readers(), feed: feed)
    }

    /// Joins `room` from a complete snapshot of a two-member room, with `extra` state events added to it.
    func join(_ room: RoomId, extra: [Decoded<TimelineEvent>] = []) async throws {
        let delta = try RoomEvents.join(RoomEvents.fullSnapshot(UnreadFixture.baseState(of: room) + extra), in: room)
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: AdminHarness.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Joins `room` from the skeleton an initial sync delivers: only the summary types are complete, and the member
    /// list is partial.
    func joinSkeleton(_ room: RoomId) async throws {
        let types = try SummaryStateTypes.types.map { try EventType($0) }
        let delta = try RoomEvents.join(
            .after(
                StateBlock(events: try UnreadFixture.baseState(of: room)),
                scope: .complete(types: StateTypeSelection(types: .listed(types), members: .lazy))), in: room)
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: AdminHarness.me).apply(delta, from: .stream(.skeleton(.initialLogin)), in: &txn)
            }
        }
    }

    /// Writes a room account-data document as the sync pipeline stores it.
    func setRoomAccountData(_ room: RoomId, type: String, content: String) async throws {
        try await write { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(
                TestRoomAccountData.upsert, Parameters(nid.value, type, Array(content.utf8)), effect: .changes([.accountData: [.room(room)]]))
        }
    }

    /// Writes a global account-data document as the sync pipeline stores it.
    func setGlobalAccountData(type: String, content: String) async throws {
        try await write { txn throws(StoreFailure) in
            try txn.execute(TestGlobalAccountData.upsert, Parameters(type, Array(content.utf8)), effect: .changes([.accountData: [.account]]))
        }
    }

    /// Writes one `m.direct` entry the way the sync pipeline stores it.
    func setDirectEntry(user: UserId, room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            try txn.execute(AdminDirectEntry.insert, Parameters(user.rawValue, room.rawValue), effect: .bookkeeping)
        }
    }

    /// Runs `body` in one commit.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await SchemaFixture.write(writer, body)
    }

    /// Runs `body` on a snapshot of the harness's one reader pool.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }
}

/// Writes one `direct_entry` row.
enum AdminDirectEntry: StoreStatement {
    /// Inserts the entry as a valid one.
    case insert

    /// The user and the room.
    typealias Bindings = Parameters<String, String>

    /// The SQL.
    var sql: StaticString { "INSERT INTO direct_entry (user_key, room_key, validity) VALUES (?1, ?2, 1)" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}
