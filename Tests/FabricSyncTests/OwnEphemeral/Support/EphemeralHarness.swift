import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricWork
import Foundation
import Synchronization

/// The owner-side pieces that carry a typing state or a presence choice from a command to the server: the inbox and
/// submitter, the importer with the typing and presence handlers, and the intent engine with `sync.typing` and
/// `sync.presence` sending through a scripted server (DC 5.6, 12.1).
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
        let importer = CommandImporter(inbox: inbox, writer: fixture.writer, handlers: handlers, time: .system)
        return EphemeralHarness(fixture: fixture, server: server, kinds: kinds, submitter: submitter, importer: importer)
    }

    /// Submits commands in order, then imports them all as one owner turn does.
    func submitThenImport(_ payloads: [any CommandPayload]) async throws {
        for payload in payloads {
            _ = try await submitter.submit(try Self.command(payload))
        }
        _ = try await importer.importPending()
    }

    /// Runs the intent engine while `body` runs, then stops it.
    func running(_ body: () async throws -> Void) async throws {
        let engine = IntentEngine(
            writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, kinds: kinds, conditions: AlwaysOnline(), time: .system, jitter: .none)
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        try await body()
        task.cancel()
        _ = await task.result
    }

    /// Submits a command, imports it and returns the ID of the intent its import creates (the command's ID).
    func submitImportingIntent(_ payload: any CommandPayload) async throws -> IntentID {
        let command = try Self.command(payload)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// Runs the intent engine until `intent` settles or parks, then stops it; waits on the engine's handle, not on
    /// time.
    func run(_ intent: IntentID) async throws -> IntentOutcome {
        let engine = IntentEngine(
            writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, kinds: kinds, conditions: AlwaysOnline(), time: .system, jitter: .none)
        let task = Task { try await engine.run() }
        let outcome = await engine.handle(for: intent).outcome()
        task.cancel()
        _ = await task.result
        return outcome
    }

    /// Waits until `condition` holds, for at most 20 s.
    func until(_ description: String, _ condition: @Sendable () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while try await !condition() {
            guard ContinuousClock.now < deadline else {
                throw MarkerHarnessError.timedOut(description)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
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
/// first typing request until released.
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
        let parked = state.withLock { state -> CheckedContinuation<Void, Never>? in
            defer { state.parked = nil }
            return state.parked
        }
        parked?.resume()
    }

    /// Refuses the next typing request with `kind` and `status`.
    func refuseNextTyping(_ kind: MatrixErrorKind, status: Int) {
        state.withLock { $0.refusal = EphemeralRefusal(kind: kind, status: status) }
    }

    /// Answers one request.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if let typing = endpoint as? SetTyping {
            let refusal = state.withLock { state -> EphemeralRefusal? in
                state.typing.append(ServedTyping(room: typing.roomId, typing: typing.request.typing, timeout: typing.request.timeout))
                defer { state.refusal = nil }
                return state.refusal
            }
            if let refusal {
                throw .rejected(refusal.kind, status: refusal.status)
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    guard state.holdNext else {
                        return true
                    }
                    state.holdNext = false
                    state.parked = continuation
                    return false
                }
                if resumeNow {
                    continuation.resume()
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
    /// The held request.
    var parked: CheckedContinuation<Void, Never>?
    /// A refusal for the next typing request.
    var refusal: EphemeralRefusal?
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
