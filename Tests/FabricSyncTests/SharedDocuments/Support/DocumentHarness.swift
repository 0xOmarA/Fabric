import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// The owner-side pieces that carry a shared-document edit from a command to the server (DC 13.2): the inbox
/// and submitter, the importer with the shared-document handlers, and the intent engine with both
/// registrations of `SharedDocumentEditKind` sending through a `MemoryDocumentServer`.
///
/// The store is cloned from the process's template (`StoreTemplates`), and the importer and every engine `run(_:)`
/// starts run on the manual time source `time`: an engine runs until it has nothing left to do
/// (`IntentEngine.runUntilQuiescent()`), so a run ends with the edit's outcome or without one, never on a deadline.
struct DocumentHarness {
    /// The account.
    static let me = try! UserId("@me:example.org")

    /// The store.
    let schema: SchemaFixture
    /// The writer, publishing to `feed`.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The change feed the engine follows.
    let feed: ChangeFeed
    /// The scripted homeserver.
    let server: MemoryDocumentServer
    /// The registered intent kinds.
    let kinds: IntentKindRegistry
    /// Submits commands as the app does.
    let submitter: InboxCommandSubmitter
    /// Imports them as the owner does.
    let importer: CommandImporter
    /// The clocks of the importer and of every engine `run(_:)` starts, moved only by the test.
    let time: ManualTimeSource

    /// A harness over a fresh store and an empty server.
    static func make() async throws -> DocumentHarness {
        let modules = try AccountSchema.dataCoreModuleSet()
        let schema = try SchemaFixture(rootURL: try TestScratch.newFolder(named: "sync"), modules: modules, creation: .useExisting)
        _ = try await StoreTemplates.createAccountStore(schema.store, modules: modules, creator: .app)
        let time = ManualTimeSource()
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber)
            .acquire(schema.store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: .empty, sealing: schema.keys, feed: feed)
        let server = MemoryDocumentServer()
        let editor = SharedDocumentEditor(account: me, accountKey: schema.store.account, sender: server)
        var kinds = IntentKindRegistry()
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        var handlers = CommandHandlerRegistry()
        try SharedDocumentImport(kinds: kinds).register(into: &handlers)
        let inbox = try await InboxWriter.open(schema.store.paths, profile: ConnectionProfile(.app), sealing: schema.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: schema.store.account, role: .app, signals: NoSignals(), localImports: ImportTrigger())
        return DocumentHarness(
            schema: schema, writer: writer, readers: try schema.readers(), feed: feed, server: server, kinds: kinds, submitter: submitter,
            importer: CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: time.timeSource), time: time)
    }

    /// Submits `edit` as the UI does, imports it, and returns its intent.
    func submit(_ edit: SharedDocumentEdit) async throws -> IntentID {
        let keyed = try KeyedDocumentEdit(edit)
        let command = try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// Runs an intent engine on `time` until it has nothing left to do, stops it, and returns how `intent` ended: `nil`
    /// when it had not settled by then.
    func run(_ intent: IntentID) async throws -> IntentOutcome? {
        let engine = IntentEngine(
            writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
        let watch = await engine.watch(intent)
        _ = try await engine.runUntilQuiescent()
        let outcome = watch.settled
        await engine.stop()
        return outcome
    }

    /// Joins `room` from a complete snapshot of `state`.
    func join(_ room: RoomId, state: [Decoded<TimelineEvent>]) async throws {
        try await apply(try RoomEvents.join(RoomEvents.fullSnapshot(state), in: room))
    }

    /// Applies a sync delta of `room` carrying `state` as `state_after`.
    func sync(_ room: RoomId, state: [Decoded<TimelineEvent>]) async throws {
        try await apply(try RoomEvents.join(RoomEvents.after(state), in: room))
    }

    /// The room's topic as the UI shows it: the synced `m.room.topic` with the pending edits overlaid.
    func shownTopic(of room: RoomId) async throws -> String? {
        let key = SharedDocumentKey.state(room, try EventType("m.room.topic"), StateKey(""))
        return try await readers.read { snapshot throws(StoreFailure) -> String? in
            let synced: LatestDocument =
                switch try RoomFacts(account: Self.me).state("m.room.topic", of: room, in: snapshot) {
                case .content(let view): .present(try Self.object(view))
                case .absent: .absent
                }
            guard case .present(let object) = try SharedDocumentPending.overlaid(key, synced: synced, in: snapshot),
                case .some(.string(let topic)) = object["topic"]
            else {
                return nil
            }
            return topic
        }.value
    }

    /// The number of echo rows stored, live or not.
    func echoRows() async throws -> Int {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(EchoRowsProbe.all, NoBindings()).count }.value
    }

    /// Applies one delta in one commit inside the room's savepoint.
    private func apply(_ delta: RoomDelta) async throws {
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// A stored content view as an object; stored content is always an object.
    private static func object(_ view: JSONView) throws(StoreFailure) -> JSONObject {
        do {
            return try JSONObject(json: view)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "room_state.content", defect: .undecodableJSON))
        }
    }
}

/// Every echo row, whatever its intent.
enum EchoRowsProbe: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID.
    typealias Row = EchoRow

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM shared_document_pending" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One echo row's intent.
struct EchoRow: Sendable, SQLRowDecodable {
    /// The intent ID bytes.
    let intent: [UInt8]

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        intent = try row.blob(0)
    }
}
