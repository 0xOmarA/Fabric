import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// The room-administration kinds over a templated store and a scripted homeserver (DC 12.1): the shared-document edit
/// kinds the migration queues its edits through, the room-administration pipeline with its handlers, the inbox with its
/// submitter and importer, and intent engines on one manual clock.
///
/// The store and its sync-side writes are a `SettingsStoreHarness`. Every clock of the pipeline, the importer and the
/// engines is the one manual time source `time`, which only a test moves: `startEngine()` returns an engine once
/// everything it set in motion waits (a request the server never answers, a retry timer, a wait for a join), so the
/// rows and requests a test reads are final until the next stimulus, with no polling and no wall-clock deadline.
struct AdminHarness {
    /// The account.
    static let me = UnreadFixture.me
    /// The room most tests upgrade or administer.
    static let room = try! RoomId("!admin:example.org")
    /// A second room, usually the successor.
    static let other = try! RoomId("!other:example.org")
    /// The room directories and previews describe.
    static let swiftRoom = try! RoomId("!swift:example.org")

    /// The store and its sync-side writes.
    let store: SettingsStoreHarness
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
    /// The clocks of the pipeline, the importer and every engine.
    let time: ManualTimeSource

    /// A harness over an empty account store; the settings migration waits for a join as `successorWait` says, and a
    /// third-party invitation takes its identity server and token from `identity`, none composed unless a test gives one.
    static func make(successorWait: SuccessorWait = .standard, identity: IdentityReach = .notComposed) async throws -> AdminHarness {
        let store = try await SettingsStoreHarness.make()
        let schema = store.schema
        let time = ManualTimeSource()
        let server = AdminServer()
        let own = OwnDevice(user: me, device: try DeviceId("ADMINDEVICE"), account: schema.store.account)
        var kinds = IntentKindRegistry()
        let editor = SharedDocumentEditor(account: me, accountKey: schema.store.account, sender: server)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        let pipeline = RoomAdminPipeline(
            context: RoomAdminContext(device: own, sender: server, readers: store.readers, feed: store.feed, time: time.timeSource, identity: identity),
            successorWait: successorWait)
        try pipeline.register(into: &kinds)
        var handlers = CommandHandlerRegistry()
        try pipeline.register(into: &handlers, kinds: kinds)
        let inbox = try await InboxWriter.open(schema.store.paths, profile: ConnectionProfile(.app), sealing: schema.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: schema.store.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        return AdminHarness(
            store: store, kinds: kinds, server: server, submitter: submitter,
            importer: CommandImporter(inbox: inbox, writer: store.writer, handlers: handlers, time: time.timeSource), inbox: inbox, time: time)
    }

    /// Joins `room` from a complete snapshot of a two-member room, with `extra` state events added to it.
    func join(_ room: RoomId, extra: [Decoded<TimelineEvent>] = []) async throws {
        try await store.join(room, extra: extra)
    }

    /// Writes a room account-data document as the sync pipeline stores it.
    func setRoomAccountData(_ room: RoomId, type: String, content: String) async throws {
        try await store.setRoomAccountData(room, type: type, content: content)
    }

    /// Writes a global account-data document as the sync pipeline stores it.
    func setGlobalAccountData(type: String, content: String) async throws {
        try await store.setGlobalAccountData(type: type, content: content)
    }

    /// Writes one `m.direct` entry the way the sync pipeline stores it.
    func setDirectEntry(user: UserId, room: RoomId) async throws {
        try await store.setDirectEntry(user: user, room: room)
    }

    /// Submits a command on `lane` and imports it; returns its intent.
    @discardableResult
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane = .independent) async throws -> IntentID {
        let command = try Command(payload, lane: lane, origin: .ui)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// Starts an intent engine on the harness's clock and returns it once everything it set in motion waits; the
    /// caller stops it.
    func startEngine() async throws -> IntentEngine {
        let engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
        _ = try await engine.runUntilQuiescent()
        return engine
    }

    /// Runs an intent engine until everything it set in motion waits, then stops it.
    func runEngine() async throws {
        let engine = try await startEngine()
        await engine.stop()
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
        try await store.write(body)
    }

    /// Runs `body` on a snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await store.read(body)
    }
}
