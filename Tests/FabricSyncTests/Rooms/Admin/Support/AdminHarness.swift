import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratch
import FabricWork
import Foundation

/// The room-administration kinds over a fresh store and a scripted homeserver (DC 12.1): the shared-document edit
/// kinds the migration queues its edits through, the room-administration pipeline with its handlers, the inbox
/// with its submitter and importer, and an intent engine run on demand.
struct AdminHarness {
    /// The account.
    static let me = UnreadFixture.me
    /// The room most tests upgrade or administer.
    static let room = try! RoomId("!admin:example.org")
    /// A second room, usually the successor.
    static let other = try! RoomId("!other:example.org")
    /// The room directories and previews describe.
    static let swiftRoom = try! RoomId("!swift:example.org")

    /// The store.
    let schema: SchemaFixture
    /// The writer.
    let writer: FencedWriter
    /// Reader snapshots.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The scripted homeserver.
    let server: AdminServer
    /// Submits commands as the app does.
    let submitter: InboxCommandSubmitter
    /// Imports them as the owner does.
    let importer: CommandImporter
    /// The inbox.
    let inbox: InboxWriter

    /// A harness over an empty account store; the settings migration waits for a join as `successorWait` says.
    static func make(successorWait: SuccessorWait = .standard) async throws -> AdminHarness {
        let schema = try SchemaFixture.fresh()
        let registry = try ProjectionRegistry([RelationsIndex(ownUser: me, plaintext: TestPlaintexts())])
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber).acquire(schema.store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: registry, sealing: schema.keys, feed: feed)
        let readers = try schema.readers()
        let server = AdminServer()
        let own = OwnDevice(user: me, device: try DeviceId("ADMINDEVICE"), account: schema.store.account)
        var kinds = IntentKindRegistry()
        let editor = SharedDocumentEditor(account: me, accountKey: schema.store.account, sender: server)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        let pipeline = RoomAdminPipeline(
            context: RoomAdminContext(device: own, sender: server, readers: readers, feed: feed, time: .system), successorWait: successorWait)
        try pipeline.register(into: &kinds)
        var handlers = CommandHandlerRegistry()
        try pipeline.register(into: &handlers, kinds: kinds)
        let inbox = try await InboxWriter.open(schema.store.paths, profile: ConnectionProfile(.app), sealing: schema.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: schema.store.account, role: .app, signals: NoSignals(), localImports: ImportTrigger())
        return AdminHarness(
            schema: schema, writer: writer, readers: readers, feed: feed, kinds: kinds, server: server, submitter: submitter,
            importer: CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: .system), inbox: inbox)
    }

    /// Joins `room` from a complete snapshot of a two-member room, with `extra` state events added to it.
    func join(_ room: RoomId, extra: [Decoded<TimelineEvent>] = []) async throws {
        let delta = try RoomEvents.join(RoomEvents.fullSnapshot(UnreadFixture.baseState(of: room) + extra), in: room)
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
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
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.skeleton(.initialLogin)), in: &txn)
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

    /// Submits a command on `lane` and imports it; returns its intent.
    @discardableResult
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane = .independent) async throws -> IntentID {
        let command = try Command(payload, lane: lane, origin: .ui)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// Runs the intent engine until `condition` holds, then stops it.
    func runEngine(until description: String, _ condition: @Sendable () async throws -> Bool) async throws {
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: .system, jitter: .none)
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(30)
        while try await !condition() {
            guard ContinuousClock.now < deadline else {
                throw AdminHarnessError.timedOut(description)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        _ = await task.result
    }

    /// The header of an intent.
    func intent(_ intent: IntentID) async throws -> IntentLookup<IntentHeader> {
        try await read { snapshot throws(StoreFailure) in try IntentRecords.header(of: intent, in: snapshot) }
    }

    /// The state of an intent, `nil` when its row is gone.
    func state(of intent: IntentID) async throws -> IntentState? {
        guard case .found(let header) = try await self.intent(intent) else {
            return nil
        }
        return header.state
    }

    /// The kinds and states of every intent, oldest first, as `kind:state`.
    func intents() async throws -> [String] {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(SendIntentsProbe.all, NoBindings()) }
    }

    /// Runs `body` in one commit.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await SchemaFixture.write(writer, body)
    }

    /// Runs `body` on a snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }
}

/// Why the harness gave up.
enum AdminHarnessError: Error {
    /// A condition never held.
    case timedOut(String)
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
