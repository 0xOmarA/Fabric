import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricWork
import Foundation

/// `sync.sharedDocumentEdit` wired to the real coordinator of a `NetFixture` (URLSession through the fault
/// proxy to tuwunel): a fresh account store of DC's modules, the inbox, the importer with the shared-document
/// handlers, and intent engines started and stopped by the test, which is how a test kills the owner between
/// two steps and lets the next owner resume from the store alone. Alice's second device is a nio peer that
/// edits the same documents through its own requests, straight to tuwunel.
struct DocumentFixture {
    /// The server, proxy and coordinator.
    let net: NetFixture
    /// Alice's second device, driven by nio.
    let nio: NioPeer
    /// The store's writer, publishing to `feed`.
    let writer: FencedWriter
    /// The store's readers.
    let readers: ReaderPool
    /// The change feed the engines follow.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// Submits commands as the app does.
    let submitter: InboxCommandSubmitter
    /// Imports them as the owner does.
    let importer: CommandImporter

    /// Runs `body` with a fresh server, coordinator, store and nio device.
    static func with(suite: String, body: @Sendable (DocumentFixture) async throws -> Void) async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: suite)) { net in
            let nio = try await NioPeer.start(account: try await secondDevice(of: net), homeserver: net.instance.baseURL)
            do {
                try await body(try await make(net: net, nio: nio))
            } catch {
                await nio.stop()
                throw error
            }
            await nio.stop()
        }
    }

    /// Builds the store and the import over `net`.
    private static func make(net: NetFixture, nio: NioPeer) async throws -> DocumentFixture {
        let folder = try TestScratch.newFolder(named: "documents")
        let store = StoreLocation(root: FabricPaths(root: folder), account: net.account)
        let modules = try AccountSchema.dataCoreModuleSet()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let secrets = EphemeralSecretStore()
        try secrets.provisionSealingKey(.sealingKey, seed: 42)
        let keys = secrets.sealingKeyProvider(for: .sealingKey)
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: feed)
        let editor = SharedDocumentEditor(account: net.alice.userID, accountKey: net.account, sender: net.coordinator)
        var kinds = IntentKindRegistry()
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        var handlers = CommandHandlerRegistry()
        try SharedDocumentImport(kinds: kinds).register(into: &handlers)
        let inbox = try await InboxWriter.open(store.paths, profile: ConnectionProfile(.app), sealing: keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: net.account, role: .app, signals: IgnoredDocumentSignals(), localImports: ImportTrigger())
        return DocumentFixture(
            net: net, nio: nio, writer: writer, readers: try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys),
            feed: feed, kinds: kinds, submitter: submitter, importer: CommandImporter(inbox: inbox, writer: writer, handlers: handlers))
    }

    /// Alice's user ID.
    var alice: UserId { net.alice.userID }

    /// Submits `edit` as the UI does, imports it, and returns its intent.
    func submit(_ edit: SharedDocumentEdit) async throws -> IntentID {
        let keyed = try KeyedDocumentEdit(edit)
        let command = try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// Submits the user's "replace this entry" for a parked edit and imports it.
    func replaceUndecodableEntry(of intent: IntentID) async throws {
        _ = try await submitter.submit(try Command(ReplaceUndecodableEntryCommand(intent: intent), lane: .independent, origin: .ui))
        _ = try await importer.importPending()
    }

    /// Starts an owner's intent engine on `time`; retry delays only pass when that clock moves.
    func startEngine(time: TimeSource = .system) -> RunningEngine {
        let engine = IntentEngine(
            writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: ReachableNetwork(), time: time, jitter: .none)
        return RunningEngine(engine: engine, task: Task { try await engine.run() })
    }

    /// Runs an engine until `intent` settles or parks, then stops it. A cancelled test (its time limit passed)
    /// stops the engine, which resolves the wait as `engineStopped`, so an edit that never settles fails the
    /// test instead of hanging the run.
    func run(_ intent: IntentID) async throws -> IntentOutcome {
        let running = startEngine()
        let outcome = await withTaskCancellationHandler {
            await running.engine.handle(for: intent).outcome()
        } onCancel: {
            running.task.cancel()
        }
        await running.stop()
        return outcome
    }

    /// The step and last failure of `intent` as stored.
    func storedIntent(_ intent: IntentID) async throws -> StoredIntentRow? {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(StoredIntentProbe.byID, intent.bytes).first }.value
    }

    /// The account-data path of `type` for Alice, encoded exactly as Fabric's requests carry it.
    func accountDataPath(_ type: String) -> String {
        GetAccountData(userId: alice, type: type).target
    }

    /// The state path of `type` with an empty state key in `room`, encoded exactly as Fabric's requests carry
    /// it.
    func statePath(_ room: RoomId, _ type: String) throws -> String {
        GetRoomStateWithKey(roomId: room, eventType: try EventType(type), stateKey: StateKey("")).target
    }

    /// The document at `path` as tuwunel holds it, read by Alice's first device straight from the server.
    func serverDocument(_ path: String) async throws -> JSONObject {
        let response = try await net.instance.request(RawAdminRequest(method: .get, path: path), as: net.alice).requiring(status: 200..<300, path: path)
        return try JSONObject(json: try response.document().root)
    }

    /// Writes `document` at `path` as Alice's first device, straight to the server (the state before a test).
    func seed(_ document: JSONValue, at path: String) async throws {
        _ = try await net.instance.request(RawAdminRequest(method: .put, path: path, body: document), as: net.alice)
            .requiring(status: 200..<300, path: path)
    }

    /// The document at `path` as nio reads it; a document the server does not have fails.
    func nioRead(_ path: String) async throws -> JSONObject {
        guard let document = try await nioReadIfPresent(path) else {
            throw DocumentFixtureError.nioReadFound(404)
        }
        return document
    }

    /// The document at `path` as nio reads it, `nil` when the server answers 404.
    func nioReadIfPresent(_ path: String) async throws -> JSONObject? {
        let result = try await nio.peer.send("raw_request", ["method": "GET", "path": .string(path)])
        switch try result.decode(Int.self, at: "status") {
        case 200..<300:
            let text = try result.decode(String.self, at: "body")
            return try JSONObject(json: try JSONDocument.parse(Array(text.utf8)).root)
        case 404:
            return nil
        case let status:
            throw DocumentFixtureError.nioReadFound(status)
        }
    }

    /// Writes `document` at `path` from nio, as a client that writes whole values does.
    func nioWrite(_ document: JSONObject, at path: String) async throws {
        let result = try await nio.peer.send("raw_request", ["method": "PUT", "path": .string(path), "body": .object(document)])
        let status = try result.decode(Int.self, at: "status")
        guard (200..<300).contains(status) else {
            throw DocumentFixtureError.nioWriteRefused(status)
        }
    }

    /// Fabric's own requests to `path` with `method`, as the proxy counted them.
    func fabricRequests(_ method: String, to path: String) async throws -> Int {
        let wanted = "\(method) \(path)".removingPercentEncoding
        return try await net.proxy.counters().requests.filter { $0.key.removingPercentEncoding == wanted }.values.reduce(0, +)
    }

    /// A proxy match for Fabric's `PUT` of `path` (nio talks to tuwunel directly, so only Fabric passes).
    func fabricPut(_ path: String) -> ProxyMatch {
        ProxyMatch(method: .put, path: "^" + NSRegularExpression.escapedPattern(for: path) + "$", token: net.alice.accessToken)
    }

    /// Creates a room as Alice and returns it.
    func createRoom(_ name: String) async throws -> RoomId {
        try await net.createRoom(name: name)
    }

    /// Logs Alice in on a second device with her password.
    private static func secondDevice(of net: NetFixture) async throws -> TestAccount {
        let body: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(net.alice.userID.rawValue)],
            "password": .string(net.alice.password), "initial_device_display_name": "nio",
        ]
        let root = try await net.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/login", body: body), as: nil)
            .requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: net.alice.userID, deviceID: try DeviceId(try root.decode(String.self, at: "device_id")),
            accessToken: try root.decode(String.self, at: "access_token"), password: net.alice.password)
    }
}

/// An intent engine running in a task, stopped by cancelling it as a killed owner stops.
struct RunningEngine {
    /// The engine.
    let engine: IntentEngine
    /// The task running it.
    let task: Task<Void, any Error>

    /// Cancels the engine and waits until it stopped.
    func stop() async {
        task.cancel()
        _ = await task.result
    }
}

/// Why the fixture stopped.
enum DocumentFixtureError: Error {
    /// tuwunel refused nio's write with this status.
    case nioWriteRefused(Int)
    /// tuwunel answered nio's read with this status.
    case nioReadFound(Int)
}

/// The network is reachable and credentials never change.
private struct ReachableNetwork: WorkConditions {
    /// A satisfied path.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: .satisfied, credentials: CredentialEpoch(1))
    }

    /// No changes.
    func events() -> AsyncStream<WorkConditionEvent> {
        AsyncStream { $0.finish() }
    }
}

/// Process signals nobody listens to.
private struct IgnoredDocumentSignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: FabricStore.ProcessSignal) {}

    /// No signals arrive.
    func incoming() -> AsyncStream<FabricStore.ProcessSignal> {
        AsyncStream { $0.finish() }
    }
}

/// Reads one intent row's state, step and last failure.
enum StoredIntentProbe: StoreQuery {
    /// By intent ID.
    case byID

    /// The intent ID bytes.
    typealias Bindings = [UInt8]
    /// The row.
    typealias Row = StoredIntentRow

    /// The SQL.
    var sql: StaticString { "SELECT state, step, last_failure FROM intent WHERE intent_id = ?1" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One intent row as the tests read it.
struct StoredIntentRow: Sendable, Equatable, SQLRowDecodable {
    /// The state.
    let state: IntentState
    /// The step.
    let step: String
    /// The last failure's class, when an attempt failed.
    let lastFailure: String?

    /// Decodes `state, step, last_failure`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.code(IntentState.self, 0)
        step = try row.text(1)
        lastFailure = try row.optionalText(2)
    }
}
