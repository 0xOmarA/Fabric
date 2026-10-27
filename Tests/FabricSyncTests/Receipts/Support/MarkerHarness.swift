import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricWork
import Foundation
import Synchronization

/// The owner-side pieces that carry an own marker from a command to the server: the inbox and submitter, the
/// importer with the marker handlers, and the intent engine with `sync.publishMarker` sending through a
/// scripted server (backbone 4.2 to 4.4, DC 11.5).
struct MarkerHarness {
    /// The store with the counts registered.
    let fixture: UnreadFixture
    /// The scripted homeserver.
    let server: ScriptedMarkerServer
    /// The registered intent kinds.
    let kinds: IntentKindRegistry
    /// Submits commands as the app does.
    let submitter: InboxCommandSubmitter
    /// Imports them as the owner does.
    let importer: CommandImporter

    /// A harness over a fresh store whose rooms `room` and `others` are joined, its markers published or held as
    /// `publication` says.
    static func make(room: RoomId, others: [RoomId] = [], publication: MarkerPublication = .published) async throws -> MarkerHarness {
        let fixture = try await UnreadFixture.make()
        for joined in [room] + others {
            try await fixture.join(joined)
        }
        let server = ScriptedMarkerServer()
        var kinds = IntentKindRegistry()
        try kinds.register(PublishMarkerKind(account: UnreadFixture.me, accountKey: fixture.schema.store.account, sender: server))
        var handlers = CommandHandlerRegistry()
        try MarkerImport(account: UnreadFixture.me, kinds: kinds, publication: publication).register(into: &handlers)
        let inbox = try await InboxWriter.open(
            fixture.schema.store.paths, profile: ConnectionProfile(.app), sealing: fixture.schema.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.schema.store.account, role: .app, signals: NoSignals(), localImports: ImportTrigger())
        let importer = CommandImporter(inbox: inbox, writer: fixture.writer, handlers: handlers)
        return MarkerHarness(fixture: fixture, server: server, kinds: kinds, submitter: submitter, importer: importer)
    }

    /// Submits a command and imports it.
    func submitAndImport<Payload: CommandPayload>(_ payload: Payload) async throws {
        _ = try await submitter.submit(try Command(payload, lane: .independent, origin: .ui))
        _ = try await importer.importPending()
    }

    /// Runs the intent engine until `condition` holds, then stops it.
    func runEngine(until description: String, _ condition: @Sendable () async throws -> Bool) async throws {
        let engine = IntentEngine(
            writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, kinds: kinds, conditions: AlwaysOnline(), jitter: .none)
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(20)
        while try await !condition() {
            guard ContinuousClock.now < deadline else {
                throw MarkerHarnessError.timedOut(description)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        _ = await task.result
    }

    /// Every live or terminal `sync.publishMarker` intent, with its state.
    func markerIntents() async throws -> [IntentState] {
        try await fixture.read { txn throws(StoreFailure) in try txn.query(MarkerIntentsProbe.all, NoBindings()).map(\.state) }
    }
}

/// Why the harness gave up.
enum MarkerHarnessError: Error {
    /// A condition never held.
    case timedOut(String)
}

/// A homeserver that answers marker requests from a script and records every request it received.
final class ScriptedMarkerServer: RequestSender {
    /// The script and the log.
    private let state = Mutex(ServerState())

    /// An empty script: every request succeeds.
    init() {}

    /// Makes the next request fail with a definitive rejection.
    func rejectNext(_ kind: MatrixErrorKind, status: Int) {
        state.withLock { $0.answers.append(.reject(kind, status: status)) }
    }

    /// The targets of the requests received, in order.
    var requests: [String] {
        state.withLock { $0.requests }
    }

    /// The bodies of the room account-data writes received, in order.
    var accountDataWrites: [JSONObject] {
        state.withLock { $0.accountDataWrites }
    }

    /// Answers one request from the script.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let answer = state.withLock { state in
            state.requests.append(endpoint.target)
            if let write = endpoint as? SetAccountDataPerRoom {
                state.accountDataWrites.append(write.content)
            }
            return state.answers.isEmpty ? ScriptedAnswer.succeed : state.answers.removeFirst()
        }
        switch answer {
        case .reject(let kind, let status):
            throw .rejected(kind, status: status)
        case .succeed:
            let value: E.Response
            do throws(ResponseDecodingError) {
                value = try E.decode(HTTPResponse(status: 200, body: .memory(Array("{}".utf8))))
            } catch {
                throw .protocolViolation(error)
            }
            return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        }
    }

    /// Reads are not part of publishing markers.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// The server's script and log.
private struct ServerState {
    /// Answers for the next requests; an empty script succeeds.
    var answers: [ScriptedAnswer] = []
    /// Targets received.
    var requests: [String] = []
    /// Bodies of the room account-data writes received.
    var accountDataWrites: [JSONObject] = []
}

/// One scripted answer.
private enum ScriptedAnswer {
    /// A 2xx with `{}`.
    case succeed
    /// A definitive rejection.
    case reject(MatrixErrorKind, status: Int)
}

/// The network is always up and credentials never change.
struct AlwaysOnline: WorkConditions {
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
struct NoSignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: ProcessSignal) {}

    /// No signals arrive.
    func incoming() -> AsyncStream<ProcessSignal> {
        AsyncStream { $0.finish() }
    }
}

/// The states of every `sync.publishMarker` intent row.
enum MarkerIntentsProbe: StoreQuery {
    /// All rows by creation.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The state.
    typealias Row = IntentStateRow

    /// The SQL.
    var sql: StaticString { "SELECT state FROM intent WHERE kind = 'sync.publishMarker' ORDER BY created_commit, rowid" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One intent state.
struct IntentStateRow: Sendable, SQLRowDecodable {
    /// The state.
    let state: IntentState

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.code(IntentState.self, 0)
    }
}
