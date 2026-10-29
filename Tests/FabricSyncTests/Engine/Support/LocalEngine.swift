import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
import FabricWork
import Foundation
import Synchronization

/// A sync engine over a scratch account store with DC's modules and EI's `e2ee` module, answering its `/sync`
/// requests from a script instead of a server: the engine tests that need bodies no test server can produce
/// (40,000 members, a 1,500-room catch-up) or exact failure sequences run here.
///
/// The store has DC's projections over EI's decrypted payloads and the intent kinds the applier creates work through
/// (the shared-document edits among them, which an accepted direct invite queues for `m.direct`); it has no Olm
/// account, so to-device events are skipped by EI (none of these tests send any).
struct LocalEngine: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")

    /// The store.
    let fixture: SchemaFixture
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// EI's ingest.
    let crypto: CryptoIngest
    /// EI's verification flows, which take the batches' in-room verification events (an in-room transport that sends
    /// nothing: these tests send nothing).
    let verification: VerificationService
    /// The scripted server.
    let server: ScriptedSyncServer

    /// A fresh store and script, with `probes` registered after DC's projections and `room` as EI's in-room transport.
    static func make(probes: [any Projection] = [], room: any VerificationRoomTransport = UnavailableRoomTransport()) async throws -> LocalEngine {
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [E2EEModule.self])
        let fixture = try SchemaFixture(rootURL: try TestScratch.newFolder(named: "engine"), modules: modules)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(fixture.store, as: .app, wait: .immediate)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: words),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()), RoomListOrder(), SpaceGraph(),
        ] + probes
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: try ProjectionRegistry(projections), sealing: fixture.keys, feed: feed)
        let readers = try fixture.readers()
        let server = ScriptedSyncServer()
        let own = OwnDevice(user: me, device: try DeviceId("LOCALDEVICE"), account: fixture.store.account)
        var kinds = IntentKindRegistry()
        let steps = StateSnapshotSteps(sender: server, account: fixture.store.account, readers: readers, paths: fixture.store.paths, ingest: RoomStateIngest(account: me))
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        try kinds.register(ResolveSendersKind(sender: server, account: fixture.store.account))
        try kinds.register(VerifyOwnMembershipKind(sender: server, account: fixture.store.account, user: me, kinds: kinds))
        try kinds.register(QueryKeysKind(device: own, sender: server))
        let editor = SharedDocumentEditor(account: me, accountKey: fixture.store.account, sender: server)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        let sources = DecryptionSources(events: StoredEncryptedEvents(), membership: LocalMembership(), relevance: LocalRelevance(), backup: NoKeyBackup())
        return LocalEngine(
            fixture: fixture, writer: writer, readers: readers, feed: feed, kinds: kinds,
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources),
            verification: VerificationService(
                device: own, creator: IntentCreator(kinds: kinds), clock: FixedHomeserverClock(), room: room,
                release: BlockedSendRelease(
                    context: EncryptionContext(device: own, facts: SyncRoomFacts(account: me), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: FixedHomeserverClock(), time: .system), kinds: kinds)),
            server: server)
    }

    /// The engine's parts for `role` (the app unless a test checks the agent's rules), with the attention facts of
    /// `contexts`, publishing typing and presence to `ephemeral`, stamping receipts with `machine`.
    func parts(
        role: SyncRole = .app, observer: any SyncObserver = SilentSyncObserver(), time: TimeSource = .system,
        contexts: CommitContextSource = .withoutAttention, ephemeral: EphemeralState = EphemeralState(), machine: MachineClock = .unavailable
    ) -> SyncEngineParts {
        SyncEngineParts(
            store: fixture.store, writer: writer, readers: readers, sender: server, bytes: NoResponseBytes(), crypto: crypto,
            verification: verification, kinds: kinds, user: Self.me, role: role, time: time, observer: observer, contexts: contexts,
            ephemeral: ephemeral, jitter: .none, machine: machine)
    }

    /// The engine's parts of the app role sending through `sender` instead of the scripted server, on `time`, publishing
    /// typing and presence to `ephemeral`.
    func parts(sender: any RequestSender, time: TimeSource, ephemeral: EphemeralState) -> SyncEngineParts {
        SyncEngineParts(
            store: fixture.store, writer: writer, readers: readers, sender: sender, bytes: NoResponseBytes(), crypto: crypto,
            verification: verification, kinds: kinds, user: Self.me, role: .app, time: time, observer: SilentSyncObserver(),
            contexts: .withoutAttention, ephemeral: ephemeral, jitter: .none, machine: .unavailable)
    }

    /// Runs an engine stamping receipts with `machine` until `condition` holds on a snapshot, then stops it as a
    /// terminating process would.
    ///
    /// The condition is read once as the engine starts and again after every commit of the writer's feed, so the run
    /// stops at the commit that made it hold (the stop is requested before the wait's other half, which waits for the
    /// engine's end, is collected); an engine that ends before it holds fails the run at once with
    /// `conditionNotReached` rather than leaving it waiting. No timer and no wall-clock deadline is involved.
    @discardableResult
    func sync(
        observer: any SyncObserver = SilentSyncObserver(), time: TimeSource = .system, machine: MachineClock = .unavailable,
        until condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) async throws -> SyncStopReason {
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: parts(observer: observer, time: time, machine: machine), stop: stop)
        let subscription = feed.subscribeToEveryCommit()
        let task = Task { () async throws -> SyncStopReason in try await engine.run() }
        let readers = self.readers
        let reached = await withTaskGroup(of: CommitWaitEnd.self) { group in
            group.addTask {
                var wakeups = subscription.wakeups.makeAsyncIterator()
                repeat {
                    _ = subscription.drain()
                    switch await Self.holds(condition, in: readers) {
                    case .holds: return .reached
                    case .unreadable: return .unreadable
                    case .notYet: continue
                    }
                } while await wakeups.next() != nil
                return .feedEnded
            }
            group.addTask {
                _ = await task.result
                return .engineEnded
            }
            let first = await group.next() ?? .feedEnded
            stop.request(.terminating)
            group.cancelAll()
            return first
        }
        let ended = await task.result
        switch reached {
        case .reached:
            return try ended.get()
        case .engineEnded where await Self.holds(condition, in: readers) == .holds:
            return try ended.get()
        case .engineEnded, .feedEnded, .unreadable:
            throw LocalEngineError.conditionNotReached
        }
    }

    /// Whether `condition` holds on a fresh snapshot of `readers`.
    private static func holds(
        _ condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool, in readers: ReaderPool
    ) async -> SnapshotCheck {
        do {
            return try await readers.read(condition).value ? .holds : .notYet
        } catch {
            return .unreadable
        }
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }
}

/// Why a local engine run failed.
enum LocalEngineError: Error {
    /// The engine ended, or the store could not be read, before the awaited state was reached.
    case conditionNotReached
}

/// How a commit-driven wait of `LocalEngine.sync` ended.
private enum CommitWaitEnd: Sendable {
    /// The condition held after a commit.
    case reached
    /// The engine's run ended first.
    case engineEnded
    /// The change feed ended first.
    case feedEnded
    /// A snapshot could not be read.
    case unreadable
}

/// What one reading of a `LocalEngine.sync` condition found.
private enum SnapshotCheck: Sendable, Equatable {
    /// It holds.
    case holds
    /// It does not hold yet.
    case notYet
    /// The snapshot could not be read.
    case unreadable
}

/// A `/sync` server that answers from a script, recording every request; bootstrap chunks and `GET /joined_rooms` are
/// answered from their own scripts and any other endpoint fails as a local fault.
///
/// Answers keyed by `since` take precedence (a response requested again from the same position gets the same body);
/// otherwise answers are given in order and the last one repeats. A bootstrap chunk request is answered with one
/// response holding every room it asks for: the room's own answer, else the fallback's (a room with neither is left
/// out).
final class ScriptedSyncServer: RequestSender {
    /// The ordered answers not yet given.
    private let script = Mutex<[ScriptedSyncAnswer]>([])
    /// Answers by `since` (`""` for a request without one).
    private let bySince = Mutex<[String: ScriptedSyncAnswer]>([:])
    /// Bootstrap chunk rooms (`"<room id>": {...}` members of `rooms.join`) by room.
    private let chunks = Mutex<[String: String]>([:])
    /// The chunk room of a room without its own answer.
    private let chunkFallback = Mutex<(@Sendable (String) -> String?)?>(nil)
    /// The requests received.
    private let received = Mutex<[ScriptedSyncRequest]>([])
    /// The bootstrap chunk requests received, in order.
    private let chunkRequests = Mutex<[ScriptedChunkRequest]>([])
    /// The `GET /joined_rooms` body, or none while that endpoint fails as a local fault.
    private let joinedRooms = Mutex<[UInt8]?>(nil)
    /// The `GET /joined_rooms` requests received, answered or failed.
    private let joinedRoomsReads = Mutex(0)
    /// The answer to `GET /rooms/{roomId}/state/m.room.member/{userId}`: the content, or none for a 404.
    private let memberState = Mutex<ScriptedMemberState>(.unscripted)
    /// The member state reads received, answered or failed.
    private let memberStateReads = Mutex(0)
    /// The `Date` every answer carries: none unless a case dates them (EI E9: the homeserver's clock).
    private let date = Mutex<Knowledge<ServerInstant>>(.unknown(.notReportedByServer))

    /// An empty script.
    init() {}

    /// Dates every later answer `instant`, as a server's `Date` header does.
    func dateAnswers(_ instant: ServerInstant) {
        date.withLock { $0 = .known(instant) }
    }

    /// Appends ordered answers.
    func enqueue(_ answers: [ScriptedSyncAnswer]) {
        script.withLock { $0 += answers }
    }

    /// Answers every request from `since` (`nil` for a request without one) with `answer`.
    func answer(since: String?, with answer: ScriptedSyncAnswer) {
        bySince.withLock { $0[since ?? ""] = answer }
    }

    /// Answers `room` in bootstrap chunks with `member` (a `rooms.join` member).
    func answerChunk(of room: String, with member: String) {
        chunks.withLock { $0[room] = member }
    }

    /// Answers rooms without their own chunk answer with `fallback`'s member.
    func answerOtherChunks(with fallback: @escaping @Sendable (String) -> String?) {
        chunkFallback.withLock { $0 = fallback }
    }

    /// Answers `GET /joined_rooms` with `rooms`.
    func answerJoinedRooms(_ rooms: [String]) {
        let listed = rooms.map { "\"\($0)\"" }.joined(separator: ",")
        joinedRooms.withLock { $0 = Array("{\"joined_rooms\":[\(listed)]}".utf8) }
    }

    /// Answers every member state read with `content` (a member event's content), or with 404 when it is `nil`.
    func answerMemberState(_ content: String?) {
        memberState.withLock { $0 = content.map { .content(Array($0.utf8)) } ?? .notFound }
    }

    /// The member state reads so far, including those that failed.
    var memberStateRequests: Int {
        memberStateReads.withLock { $0 }
    }

    /// The chunk response for `rooms`.
    private func chunk(_ rooms: [RoomId]) -> [UInt8] {
        let own = chunks.withLock { $0 }
        let fallback = chunkFallback.withLock { $0 }
        let members = rooms.compactMap { room in own[room.rawValue] ?? fallback?(room.rawValue) }
        return SyntheticSync.response(nextBatch: "chunk", joined: members)
    }

    /// The requests so far.
    var requests: [ScriptedSyncRequest] {
        received.withLock { $0 }
    }

    /// The traces of the bootstrap chunk requests so far, which the job's log lines for their responses carry.
    var chunkTraces: [TraceID] {
        chunkRequests.withLock { $0 }.map(\.trace)
    }

    /// The `set_presence` of each bootstrap chunk request so far, in order.
    var chunkPresences: [SyncSetPresence] {
        chunkRequests.withLock { $0 }.map(\.presence)
    }

    /// The `GET /joined_rooms` requests so far, including those that failed.
    var joinedRoomsRequests: Int {
        joinedRoomsReads.withLock { $0 }
    }

    /// Answers `/sync` and bootstrap chunks from the script, dated as `dateAnswers` set.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let answered = try await undated(endpoint, options: options)
        return Received(value: answered.value, receivedAt: answered.receivedAt, serverDate: date.withLock { $0 }, trace: answered.trace)
    }

    /// The scripted answer to `endpoint`, without a `Date`.
    private func undated<E: Endpoint>(_ endpoint: E, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let answer: ScriptedSyncAnswer?
        if let sync = endpoint as? Sync {
            let request = ScriptedSyncRequest(
                since: sync.since, serverTimeout: sync.serverTimeout, filter: sync.filter, presence: sync.setPresence, trace: options.trace)
            received.withLock { $0.append(request) }
            answer = bySince.withLock { $0[sync.since?.rawValue ?? ""] } ?? nextOrdered()
        } else if let request = endpoint as? BootstrapSyncRequest {
            chunkRequests.withLock { $0.append(ScriptedChunkRequest(presence: request.presence, trace: options.trace)) }
            answer = .body(chunk(request.rooms))
        } else if endpoint is GetRoomStateWithKey {
            memberStateReads.withLock { $0 += 1 }
            switch memberState.withLock({ $0 }) {
            case .unscripted: answer = nil
            case .content(let bytes): answer = .body(bytes)
            case .notFound: throw .rejected(.notFound, status: 404)
            }
        } else if endpoint is GetJoinedRooms {
            joinedRoomsReads.withLock { $0 += 1 }
            answer = joinedRooms.withLock { $0 }.map(ScriptedSyncAnswer.body)
        } else {
            answer = nil
        }
        switch answer {
        case .none:
            throw .localFault(.unclassifiedTransportOutcome)
        case .body(let bytes):
            do {
                let response = try E.decode(HTTPResponse(status: 200, body: .memory(bytes)))
                return Received(value: response, receivedAt: ContinuousClock.now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        case .failure(let failure):
            throw failure
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// The next ordered answer; the last one repeats.
    private func nextOrdered() -> ScriptedSyncAnswer? {
        script.withLock { script -> ScriptedSyncAnswer? in
            guard let first = script.first else {
                return nil
            }
            if script.count > 1 {
                script.removeFirst()
            }
            return first
        }
    }
}

/// How the scripted server answers a member state read.
enum ScriptedMemberState: Sendable {
    /// Not scripted: a local fault.
    case unscripted
    /// 200 with this content.
    case content([UInt8])
    /// 404 `M_NOT_FOUND`.
    case notFound
}

/// One scripted answer.
enum ScriptedSyncAnswer: Sendable {
    /// A 200 with this body.
    case body([UInt8])
    /// A classified failure.
    case failure(NetworkFailure)
}

/// One request the script received.
struct ScriptedSyncRequest: Sendable, Equatable {
    /// `since`.
    let since: SyncToken?
    /// `timeout`.
    let serverTimeout: Duration?
    /// `filter`.
    let filter: String?
    /// `set_presence`.
    let presence: SyncSetPresence?
    /// The request's trace, which the engine's log lines for the response carry (backbone 7.4).
    let trace: TraceID
}

/// A bootstrap chunk request as the scripted server received it.
struct ScriptedChunkRequest: Sendable, Equatable {
    /// `set_presence`.
    let presence: SyncSetPresence
    /// The request's trace, which the job's log lines for the response carry (backbone 7.4).
    let trace: TraceID
}

/// Membership at an event, unknown in these tests.
struct LocalMembership: EventMembershipSource {
    /// Unknown.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<MembershipAtEvent> {
        .unknown(.notYetLoaded)
    }
}

/// Notification relevance, unknown in these tests.
struct LocalRelevance: NotificationRelevance {
    /// Unknown.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<EventRelevance> {
        .unknown(.notYetLoaded)
    }
}

/// Runs of an engine that end on an observed condition rather than a store state.
extension LocalEngine {
    /// Runs an engine of `role` until `condition` holds (or `timeout` passes, which fails), stops it, and returns how it
    /// ended.
    func run(
        role: SyncRole = .app, observer: LoopObserver, time: TimeSource, contexts: CommitContextSource = .withoutAttention,
        ephemeral: EphemeralState = EphemeralState(), timeout: Duration = .seconds(60), until condition: @escaping @Sendable () -> Bool
    ) async throws -> Result<SyncStopReason, SyncEngineFailure> {
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: parts(role: role, observer: observer, time: time, contexts: contexts, ephemeral: ephemeral), stop: stop)
        let task = Task { () async throws -> SyncStopReason in try await engine.run() }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                stop.request(.terminating)
                _ = await task.result
                throw LocalEngineError.conditionNotReached
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        stop.request(.terminating)
        let ended = await task.result
        return ended.mapError { $0 as? SyncEngineFailure ?? .cancelled }
    }

    /// Writes the stored position directly, as an earlier build or another process left it.
    func storePosition(token: String, epoch: Int64, digest: [UInt8]) async throws {
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.execute(LocalPositionWrite.streaming, Parameters(token, epoch, digest), effect: .bookkeeping)
            try txn.setLifecycle(.initialized)
        }
    }
}

/// Writes a streaming `sync_position` row.
enum LocalPositionWrite: StoreStatement {
    /// The row.
    case streaming

    /// Token, epoch, digest.
    typealias Bindings = Parameters<String, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest) VALUES (1, 2, ?1, ?2, ?3)
        ON CONFLICT (id) DO UPDATE SET stream_phase = 2, token = excluded.token, continuity_epoch = excluded.continuity_epoch,
          filter_digest = excluded.filter_digest
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
