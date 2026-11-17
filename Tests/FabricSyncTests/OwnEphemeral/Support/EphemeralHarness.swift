import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// The owner-side pieces that carry a typing state or a presence choice from a command to the server: the inbox and
/// submitter, the importer with the typing and presence handlers, and the intent engine with `sync.typing` and
/// `sync.presence` sending through a scripted server (DC 5.6, 12.1).
///
/// Every clock of the importer and of the engines is the one manual time source `time`, which only a test moves.
/// `startEngine()` returns an engine once everything it set in motion waits (a request the server holds waits at a
/// tracked wait), and `time.settle()` after a commit or a release returns once the engine has acted on it: the requests
/// and rows a test then reads are final, with no polling and no deadline.
struct EphemeralHarness {
    /// The store, with `room` joined.
    let fixture: UnreadFixture
    /// The scripted homeserver.
    let server: ScriptedEphemeralServer
    /// The registered intent kinds.
    let kinds: IntentKindRegistry
    /// Submits commands as the app does.
    let submitter: InboxCommandSubmitter
    /// Imports them as the owner does.
    let importer: CommandImporter
    /// The clocks of the importer and of every engine the harness runs.
    let time: ManualTimeSource

    /// A harness over a fresh store whose room `room` is joined, publishing or dropping as `publication` says.
    static func make(room: RoomId, publication: EphemeralPublication = .published) async throws -> EphemeralHarness {
        let fixture = try await UnreadFixture.make()
        try await fixture.join(room)
        let server = ScriptedEphemeralServer()
        var kinds = IntentKindRegistry()
        try kinds.register(PublishTypingKind(account: UnreadFixture.me, accountKey: fixture.schema.store.account, sender: server))
        try kinds.register(PublishPresenceKind(account: UnreadFixture.me, accountKey: fixture.schema.store.account, sender: server))
        var handlers = CommandHandlerRegistry()
        try OwnEphemeralImport(kinds: kinds, publication: publication).register(into: &handlers)
        let inbox = try await InboxWriter.open(
            fixture.schema.store.paths, profile: ConnectionProfile(.app), sealing: fixture.schema.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.schema.store.account, role: .app, signals: NoSignals(), localImports: ImportTrigger())
        let time = ManualTimeSource()
        let importer = CommandImporter(inbox: inbox, writer: fixture.writer, handlers: handlers, time: time.timeSource)
        return EphemeralHarness(fixture: fixture, server: server, kinds: kinds, submitter: submitter, importer: importer, time: time)
    }

    /// Submits commands in order, then imports them all as one owner turn does.
    func submitThenImport(_ payloads: [any CommandPayload]) async throws {
        for payload in payloads {
            _ = try await submitter.submit(try Self.command(payload))
        }
        _ = try await importer.importPending()
    }

    /// Starts an intent engine on the harness's clock and returns it once everything it set in motion waits; the
    /// caller stops it.
    func startEngine() async throws -> IntentEngine {
        let engine = engine()
        _ = try await engine.runUntilQuiescent()
        return engine
    }

    /// Runs an intent engine until everything it set in motion waits, then stops it.
    func publish() async throws {
        let engine = try await startEngine()
        await engine.stop()
    }

    /// Submits a command, imports it and returns the ID of the intent its import creates (the command's ID).
    func submitImportingIntent(_ payload: any CommandPayload) async throws -> IntentID {
        let command = try Self.command(payload)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// Runs an intent engine until everything it set in motion waits, then stops it, and returns the outcome of
    /// `intent`: the outcome it settled with, or `engineStopped` when it still waited. The watch is registered before
    /// the engine starts, so the outcome never races the engine.
    func run(_ intent: IntentID) async throws -> IntentOutcome {
        let engine = engine()
        let watch = await engine.watch(intent)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
        return await watch.outcome()
    }

    /// A new intent engine over the store on the harness's clock.
    private func engine() -> IntentEngine {
        engine(conditions: AlwaysOnline(), time: time)
    }

    /// Starts an intent engine under `conditions` on `time` (a relaunch's clocks), and returns it once everything it set
    /// in motion waits; the caller stops it.
    func startEngine(conditions: any WorkConditions, time: ManualTimeSource, wallClock: IntentWallClock? = nil) async throws -> IntentEngine {
        let engine = engine(conditions: conditions, time: time, wallClock: wallClock)
        _ = try await engine.runUntilQuiescent()
        return engine
    }

    /// A new intent engine over the store under `conditions` on `time`, its bounds judged on `wallClock` (the default
    /// manual clock of `time` when nil).
    private func engine(conditions: any WorkConditions, time: ManualTimeSource, wallClock: IntentWallClock? = nil) -> IntentEngine {
        IntentEngine(
            writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, kinds: kinds, conditions: conditions, time: time.timeSource,
            jitter: .none, wallClock: wallClock)
    }

    /// The `sync.typing` and `sync.presence` intent rows, live or terminal, with their states.
    func intents() async throws -> [IntentState] {
        try await fixture.read { txn throws(StoreFailure) in try txn.query(EphemeralIntentsProbe.all, NoBindings()).map(\.state) }
    }

    /// `payload` as an independent command of the interface.
    private static func command(_ payload: any CommandPayload) throws -> Command {
        try Command(payload, lane: .independent, origin: .ui)
    }
}

/// A homeserver that records every typing and presence request, answers 200 unless told to refuse, and can hold the
/// first typing request until released. The held request waits at a tracked wait (`TrackedContinuation`), so an engine
/// whose only work is that request is quiescent while it is held.
final class ScriptedEphemeralServer: RequestSender {
    /// The log, the script and the held request.
    private let state = Mutex(EphemeralServerState())

    /// An empty script: every request succeeds at once.
    init() {}

    /// The typing requests received, in order.
    var typing: [ServedTyping] {
        state.withLock { $0.typing }
    }

    /// The presence requests received, in order.
    var presence: [String] {
        state.withLock { $0.presence }
    }

    /// The JSON bodies of the presence requests received, in order.
    var presenceBodies: [String] {
        state.withLock { $0.presenceBodies }
    }

    /// Whether a typing request waits in `holdFirstTyping()`.
    var holding: Bool {
        state.withLock { $0.parked != nil }
    }

    /// Holds the next typing request until `release()`.
    func holdFirstTyping() {
        state.withLock { $0.holdNext = true }
    }

    /// Lets the held request go on.
    func release() {
        let parked = state.withLock { state -> TrackedResumer<Void, Never>? in
            defer { state.parked = nil }
            return state.parked
        }
        parked?.resume(returning: ())
    }

    /// Refuses the next typing request with `kind` and `status`.
    func refuseNextTyping(_ kind: MatrixErrorKind, status: Int) {
        state.withLock { $0.refusal = EphemeralRefusal(kind: kind, status: status) }
    }

    /// Answers the next typing request 429 with `retryAfter` to wait, as a server's rate limit does.
    func rateLimitNextTyping(retryAfter: Duration) {
        state.withLock { $0.limit = retryAfter }
    }

    /// Answers one request.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if let typing = endpoint as? SetTyping {
            let (refusal, limit) = state.withLock { state -> (EphemeralRefusal?, Duration?) in
                state.typing.append(ServedTyping(room: typing.roomId, typing: typing.request.typing, timeout: typing.request.timeout))
                defer {
                    state.refusal = nil
                    state.limit = nil
                }
                return (state.refusal, state.limit)
            }
            if let limit {
                throw .rateLimited(retryAfter: limit)
            }
            if let refusal {
                throw .rejected(refusal.kind, status: refusal.status)
            }
            await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    guard state.holdNext else {
                        return true
                    }
                    state.holdNext = false
                    state.parked = resumer
                    return false
                }
                if resumeNow {
                    resumer.resume(returning: ())
                }
            }
        } else if let presence = endpoint as? SetPresence {
            state.withLock { state in
                state.presence.append(presence.request.presence.wireValue)
                if case .json(let body) = presence.body {
                    state.presenceBodies.append(String(decoding: body.bytes, as: UTF8.self))
                }
            }
        }
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(HTTPResponse(status: 200, body: .memory(Array("{}".utf8))))
        } catch {
            throw .protocolViolation(error)
        }
        return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// Reads are not part of these kinds.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// One typing request as the server received it.
struct ServedTyping: Sendable, Equatable {
    /// The room.
    let room: RoomId
    /// `typing`.
    let typing: Bool
    /// `timeout`, in milliseconds.
    let timeout: Int64?
}

/// The scripted server's state.
private struct EphemeralServerState {
    /// Typing requests received.
    var typing: [ServedTyping] = []
    /// Presence names received.
    var presence: [String] = []
    /// Presence request bodies received.
    var presenceBodies: [String] = []
    /// Whether the next typing request is held.
    var holdNext = false
    /// The held request, parked at a tracked wait so a manual clock's `settle()` counts it as waiting.
    var parked: TrackedResumer<Void, Never>?
    /// A refusal for the next typing request.
    var refusal: EphemeralRefusal?
    /// A rate limit's wait for the next typing request.
    var limit: Duration?
}

/// A definitive rejection the server answers with.
private struct EphemeralRefusal {
    /// The error.
    let kind: MatrixErrorKind
    /// The status.
    let status: Int
}

/// The states of every `sync.typing` and `sync.presence` intent row.
enum EphemeralIntentsProbe: StoreQuery {
    /// All rows by creation.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The state.
    typealias Row = IntentStateRow

    /// The SQL.
    var sql: StaticString { "SELECT state FROM intent WHERE kind IN ('sync.typing', 'sync.presence') ORDER BY created_commit, rowid" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
