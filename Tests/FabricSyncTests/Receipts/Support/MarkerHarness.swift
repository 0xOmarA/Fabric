import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// The owner-side pieces that carry an own marker from a command to the server: the inbox and submitter, the
/// importer with the marker handlers, and the intent engine with `sync.publishMarker` sending through a
/// scripted server (backbone 4.2 to 4.4, DC 11.5).
///
/// Every clock of the importer and of the engines is the one manual time source `time`, which only a test moves, so
/// no retry or backoff ever waits in real time. `publish()` runs an engine until everything it set in motion waits
/// (`IntentEngine.runUntilQuiescent()`) and stops it: the requests and rows a test then reads are the engine's final
/// word, with no polling and no deadline.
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
    /// The clocks of the importer and of every engine the harness runs.
    let time: ManualTimeSource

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
        let time = ManualTimeSource()
        let importer = CommandImporter(inbox: inbox, writer: fixture.writer, handlers: handlers, time: time.timeSource)
        return MarkerHarness(fixture: fixture, server: server, kinds: kinds, submitter: submitter, importer: importer, time: time)
    }

    /// Submits a command and imports it.
    func submitAndImport<Payload: CommandPayload>(_ payload: Payload) async throws {
        _ = try await submitter.submit(try Command(payload, lane: .independent, origin: .ui))
        _ = try await importer.importPending()
    }

    /// Submits a command, imports it and returns the ID of the intent its import creates (the command's ID).
    func submitImportingIntent<Payload: CommandPayload>(_ payload: Payload) async throws -> IntentID {
        let command = try Command(payload, lane: .independent, origin: .ui)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// Runs an intent engine until everything it set in motion waits, then stops it, and returns the outcome of
    /// `intent`: the outcome it settled with, or `engineStopped` when it still waited (a retry timer, a held request).
    /// The watch is registered before the engine starts, so the outcome never races the engine.
    func run(_ intent: IntentID) async throws -> IntentOutcome {
        let engine = engine()
        let watch = await engine.watch(intent)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
        return await watch.outcome()
    }

    /// Runs an intent engine until everything it set in motion waits (`IntentEngine.runUntilQuiescent()`), then stops
    /// it: every marker intent that could be published has been, and its rows are final until the next command.
    func publish() async throws {
        let engine = engine()
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
    }

    /// Starts an intent engine on the harness's clock and returns it once everything it set in motion waits (a retry's
    /// delay); the caller stops it.
    func startEngine() async throws -> IntentEngine {
        let engine = engine()
        _ = try await engine.runUntilQuiescent()
        return engine
    }

    /// A new intent engine over the store on the harness's clock.
    private func engine() -> IntentEngine {
        IntentEngine(
            writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)
    }

    /// The room's stored `m.fully_read` marker events (zero or one).
    func fullyReadEvents(_ room: RoomId) async throws -> [String] {
        try await fixture.read { txn throws(StoreFailure) in try txn.query(FullyReadProbe.ofRoom, room.rawValue).map(\.event) }
    }

    /// Every live or terminal `sync.publishMarker` intent, with its state.
    func markerIntents() async throws -> [IntentState] {
        try await fixture.read { txn throws(StoreFailure) in try txn.query(MarkerIntentsProbe.all, NoBindings()).map(\.state) }
    }
}

/// A homeserver that answers marker requests from a script and records every request it received.
final class ScriptedMarkerServer: RequestSender {
    /// The script and the log.
    private let state = Mutex(ServerState())

    /// An empty script: every request succeeds.
    init() {}

    /// Makes the next request fail with a 429 asking to wait `retryAfter`, as a server's rate limit does.
    func rateLimitNext(retryAfter: Duration) {
        state.withLock { $0.answers.append(.rateLimit(retryAfter)) }
    }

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

    /// Every request received, in order, with its path decoded and its JSON body as sent.
    var received: [ReceivedMarkerRequest] {
        state.withLock { $0.received }
    }

    /// Answers one request from the script.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let answer = state.withLock { state in
            state.requests.append(endpoint.target)
            state.received.append(ReceivedMarkerRequest(endpoint))
            if let write = endpoint as? SetAccountDataPerRoom {
                state.accountDataWrites.append(write.content)
            }
            return state.answers.isEmpty ? ScriptedAnswer.succeed : state.answers.removeFirst()
        }
        switch answer {
        case .reject(let kind, let status):
            throw .rejected(kind, status: status)
        case .rateLimit(let wait):
            throw .rateLimited(retryAfter: wait)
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
    /// Every request with its body.
    var received: [ReceivedMarkerRequest] = []
}

/// One request the scripted server received: the decoded path and the exact JSON body bytes, so a test can tell an
/// `m.fully_read` from an `m.read` key or a missing `thread_id`.
struct ReceivedMarkerRequest: Sendable, Equatable {
    /// The target with percent-encoding removed.
    let path: String
    /// The compact JSON body, or `nil` for a request without one.
    let body: String?

    /// A record from its parts.
    init(path: String, body: String?) {
        self.path = path
        self.body = body
    }

    /// The record of `endpoint`.
    init<E: Endpoint>(_ endpoint: E) {
        path = endpoint.target.removingPercentEncoding ?? endpoint.target
        switch endpoint.body {
        case .json(let json): body = String(decoding: json.bytes, as: UTF8.self)
        case .none, .form, .file: body = nil
        }
    }
}

/// One scripted answer.
private enum ScriptedAnswer {
    /// A 2xx with `{}`.
    case succeed
    /// A definitive rejection.
    case reject(MatrixErrorKind, status: Int)
    /// A 429 asking to wait this long.
    case rateLimit(Duration)
}

/// The network is always up and credentials never change.
struct AlwaysOnline: WorkConditions {
    /// A satisfied path.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: .satisfied, credentials: CredentialEpoch(1))
    }

    /// No changes.
    func events() -> TrackedStream<WorkConditionEvent> {
        .ended()
    }
}

/// Process signals nobody listens to.
struct NoSignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: ProcessSignal) {}

    /// No signals arrive.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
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
