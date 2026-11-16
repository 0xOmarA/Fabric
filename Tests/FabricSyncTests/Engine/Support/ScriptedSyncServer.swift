import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import FabricTestTime
import Foundation
import Synchronization

/// A `/sync` server that answers from a script, recording every request, whose script has an end: a `/sync` request
/// the script has no answer for parks until the test answers its `since` or the engine cancels it (a terminating stop
/// does). Bootstrap chunks and `GET /joined_rooms` are answered from their own scripts, global account data is kept as
/// a server keeps it (a `PUT` replaces the document, a `GET` answers it or 404 `M_NOT_FOUND`), so a shared-document edit
/// the applier queued runs its round trip here, and any other endpoint fails as a local fault.
///
/// Answers keyed by `since` take precedence and repeat (a response requested again from the same position gets the
/// same body); ordered answers are given once each, in order. A request past `endScript(afterRequests:)` parks
/// whatever the script holds. Because a request the script cannot answer waits instead of failing or repeating, an
/// engine that has applied everything scripted stops requesting: `parked(since:)` tells the test so, with no polling
/// and no deadline, and the requests and commits it made are exactly those of the script (docs/TESTING.md 2). The
/// park is a tracked wait, so a manual clock's `settle()` counts a parked engine as idle.
///
/// Every answer is stamped as received at the reading of `receipts`, the test's manual continuous clock, so
/// observation windows span scripted time only.
///
/// ```swift
/// server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
/// let run = local.start()
/// await server.parked(since: "s1")      // s1 applied, the request from s1 waits
/// server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2")))   // resumes it
/// ```
final class ScriptedSyncServer: RequestSender {
    /// The `/sync` script, its requests, its parked requests and the tests waiting for a park.
    private let script = Mutex(SyncScript())
    /// Bootstrap chunk rooms (`"<room id>": {...}` members of `rooms.join`) by room.
    private let chunks = Mutex<[String: String]>([:])
    /// The chunk room of a room without its own answer.
    private let chunkFallback = Mutex<(@Sendable (String) -> String?)?>(nil)
    /// The to-device events every bootstrap chunk response carries (none unless a test adds them).
    private let chunkToDevice = Mutex<[String]>([])
    /// The bootstrap chunk requests received, in order.
    private let chunkRequests = Mutex<[ScriptedChunkRequest]>([])
    /// The failures the next chunk requests meet, one each, in order, before any is answered.
    private let chunkFailures = Mutex<[NetworkFailure]>([])
    /// The rooms an answer to a chunk that names no rooms carries besides the chunk's: rooms of the account the job did
    /// not plan, as a server answers every joined room.
    private let unplannedRooms = Mutex<[String]>([])
    /// The `GET /joined_rooms` body, or none while that endpoint fails as a local fault.
    private let joinedRooms = Mutex<[UInt8]?>(nil)
    /// The `GET /joined_rooms` requests received, answered or failed.
    private let joinedRoomsReads = Mutex(0)
    /// The answer to `GET /rooms/{roomId}/state/m.room.member/{userId}`: the content, or none for a 404.
    private let memberState = Mutex<ScriptedMemberState>(.unscripted)
    /// The member state reads received, answered or failed.
    private let memberStateReads = Mutex(0)
    /// Failures the next member state reads answer, in order, before `memberState` answers.
    private let memberStateFailures = Mutex<[NetworkFailure]>([])
    /// Global account-data documents by decoded request path.
    private let documents = Mutex<[String: JSONObject]>([:])
    /// The account-data requests, as `METHOD path`.
    private let documentRequests = Mutex<[String]>([])
    /// The clock every answer is stamped with.
    private let receipts: ManualClock
    /// The `Date` every answer carries: none unless a case dates them (EI E9: the homeserver's clock).
    private let date = Mutex<Knowledge<ServerInstant>>(.unknown(.notReportedByServer))

    /// An empty script whose answers are received at `receipts`' instants.
    init(receipts: ManualClock) {
        self.receipts = receipts
    }

    /// Dates every later answer `instant`, as a server's `Date` header does.
    func dateAnswers(_ instant: ServerInstant) {
        date.withLock { $0 = .known(instant) }
    }

    /// Appends ordered answers, each given once; a request parked already is not answered by them.
    func enqueue(_ answers: [ScriptedSyncAnswer]) {
        script.withLock { $0.ordered += answers }
    }

    /// Answers every request from `since` (`nil` for a request without one) with `answer`, including the requests
    /// from `since` parked now, which resume with it.
    func answer(since: String?, with answer: ScriptedSyncAnswer) {
        let resumed = script.withLock { script in
            script.bySince[since] = answer
            return script.takeParked(since: since)
        }
        resumed.forEach { $0.resume(returning: answer) }
    }

    /// Ends the script after `count` `/sync` requests: every later one parks, whatever the script holds, until its
    /// `since` is answered again. A loop that repeats one answer (a backoff sequence) ends there.
    func endScript(afterRequests count: Int) {
        script.withLock { $0.end = .afterRequests(count) }
    }

    /// Returns `.reached` once a `/sync` request matching `match` is parked (at once when one is), or `.cancelled`
    /// when the calling task is cancelled first.
    @discardableResult
    func parked(_ match: ParkMatch) async -> ParkWait {
        let ticket = script.withLock { $0.newTicket() }
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<ParkWait, Never>) in
                let now = script.withLock { script -> ParkWait? in
                    if script.isParked(match) {
                        return .reached
                    }
                    if Task.isCancelled {
                        return .cancelled
                    }
                    script.waiters[ticket] = ParkWaiter(match: match, resumer: resumer)
                    return nil
                }
                if let now {
                    resumer.resume(returning: now)
                }
            }
        } onCancel: {
            let waiter = script.withLock { $0.waiters.removeValue(forKey: ticket) }
            waiter?.resumer.resume(returning: .cancelled)
        }
    }

    /// `parked(.since(token))`: a request from `token` (`nil`: one without `since`) is parked.
    @discardableResult
    func parked(since token: String?) async -> ParkWait {
        await parked(.since(token))
    }

    /// The `since` of each `/sync` request parked now (`nil` for one without), oldest first.
    var parkedSinces: [String?] {
        script.withLock { script in script.parked.sorted { $0.key < $1.key }.map(\.value.since) }
    }

    /// Answers `room` in bootstrap chunks with `member` (a `rooms.join` member).
    func answerChunk(of room: String, with member: String) {
        chunks.withLock { $0[room] = member }
    }

    /// Answers rooms without their own chunk answer with `fallback`'s member.
    func answerOtherChunks(with fallback: @escaping @Sendable (String) -> String?) {
        chunkFallback.withLock { $0 = fallback }
    }

    /// Fails the next chunk requests with `failures`, one each, in order (a client deadline that passed, a gateway's
    /// 504), before the following ones are answered.
    func failChunks(with failures: [NetworkFailure]) {
        chunkFailures.withLock { $0 += failures }
    }

    /// Adds `rooms` (answered by the chunk fallback) to every answer of a chunk that names no rooms, as a server
    /// answers every joined room of the account. Such an answer lists its rooms in an order of the server's own, the
    /// reverse of the chunk's, so only the job's ordering puts them in priority order.
    func answerUnnamedChunks(alsoWith rooms: [String]) {
        unplannedRooms.withLock { $0 = rooms }
    }

    /// The chunk requests received, in order.
    var chunkLog: [ScriptedChunkRequest] {
        chunkRequests.withLock { $0 }
    }

    /// Puts `events` (to-device events, each a JSON object) into every later bootstrap chunk response, as a server
    /// that fills a chunk's to-device section would.
    func answerChunks(withToDevice events: [String]) {
        chunkToDevice.withLock { $0 = events }
    }

    /// Answers `GET /joined_rooms` with `rooms`.
    func answerJoinedRooms(_ rooms: [String]) {
        let listed = rooms.map { "\"\($0)\"" }.joined(separator: ",")
        joinedRooms.withLock { $0 = Array("{\"joined_rooms\":[\(listed)]}".utf8) }
    }

    /// Fails the next member state reads with `failures`, one each, before `answerMemberState(_:)`'s answer.
    func failMemberStateReads(with failures: [NetworkFailure]) {
        memberStateFailures.withLock { $0 += failures }
    }

    /// Answers every member state read with `content` (a member event's content), or with 404 when it is `nil`.
    func answerMemberState(_ content: String?) {
        memberState.withLock { $0 = content.map { .content(Array($0.utf8)) } ?? .notFound }
    }

    /// The global account-data document of `type` the account's `PUT`s left, if any.
    func accountData(_ type: String, of user: UserId) -> JSONObject? {
        documents.withLock { $0[Self.decodedPath(GetAccountData(userId: user, type: type))] }
    }

    /// The account-data requests so far, as `METHOD path`, oldest first.
    var accountDataRequests: [String] {
        documentRequests.withLock { $0 }
    }

    /// The member state reads so far, including those that failed.
    var memberStateRequests: Int {
        memberStateReads.withLock { $0 }
    }

    /// The `/sync` requests so far, parked ones included.
    var requests: [ScriptedSyncRequest] {
        script.withLock { $0.received }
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

    /// Answers `/sync` from the script (parking past its end), bootstrap chunks, member state and `/joined_rooms`, dated
    /// as `dateAnswers` set.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let answer: ScriptedSyncAnswer?
        if let sync = endpoint as? Sync {
            let request = ScriptedSyncRequest(
                since: sync.since, serverTimeout: sync.serverTimeout, filter: sync.filter, presence: sync.setPresence, trace: options.trace)
            answer = try await syncAnswer(to: request)
        } else if let request = endpoint as? BootstrapSyncRequest {
            chunkRequests.withLock {
                $0.append(
                    ScriptedChunkRequest(
                        presence: request.presence, trace: options.trace, query: request.query.map { "\($0.name)=\($0.value)" },
                        rooms: request.rooms, attempt: request.attempt))
            }
            let failure = chunkFailures.withLock { failures in failures.isEmpty ? nil : failures.removeFirst() }
            if let failure {
                throw failure
            }
            let named = request.filter != .everyRoomSnapshot
            let rooms = request.rooms.map(\.rawValue)
            answer = .body(chunk(named ? rooms : (rooms + unplannedRooms.withLock { $0 }).reversed()))
        } else if endpoint is GetRoomStateWithKey {
            memberStateReads.withLock { $0 += 1 }
            if let failure = memberStateFailures.withLock({ failures in failures.isEmpty ? nil : failures.removeFirst() }) {
                throw failure
            }
            switch memberState.withLock({ $0 }) {
            case .unscripted: answer = nil
            case .content(let bytes): answer = .body(bytes)
            case .notFound: throw .rejected(.notFound, status: 404)
            }
        } else if endpoint is GetJoinedRooms {
            joinedRoomsReads.withLock { $0 += 1 }
            answer = joinedRooms.withLock { $0 }.map(ScriptedSyncAnswer.body)
        } else if endpoint is GetAccountData || endpoint is SetAccountData {
            answer = try accountData(endpoint)
        } else {
            answer = nil
        }
        switch answer {
        case .none:
            throw .localFault(.unclassifiedTransportOutcome)
        case .body(let bytes):
            do {
                let response = try E.decode(HTTPResponse(status: 200, body: .memory(bytes)))
                return Received(
                    value: response, receivedAt: receipts.continuousInstant, serverDate: date.withLock { $0 },
                    trace: RequestTrace(id: options.trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        case .failure(let failure):
            throw failure
        }
    }

    /// Answers a global account-data request from the stored documents: a `PUT` stores its body's object and answers
    /// `{}`, a `GET` answers the stored object or 404 `M_NOT_FOUND`.
    private func accountData<E: Endpoint>(_ endpoint: E) throws(NetworkFailure) -> ScriptedSyncAnswer {
        let path = Self.decodedPath(endpoint)
        documentRequests.withLock { $0.append("\(E.method.rawValue) \(path)") }
        let answer = documents.withLock { documents -> JSONObject? in
            switch (E.method, endpoint.body) {
            case (.put, .json(let encoded)):
                guard let root = try? JSONDocument.parse(encoded.bytes).root, let object = try? JSONObject(json: root) else {
                    return nil
                }
                documents[path] = object
                return JSONObject(members: [])
            case (.get, _):
                return documents[path]
            case (.put, _), (.post, _), (.delete, _):
                return nil
            }
        }
        guard let answer else {
            throw .rejected(.notFound, status: 404)
        }
        return .body(JSONValue.object(answer).encoded())
    }

    /// The decoded request path of `endpoint`.
    private static func decodedPath<E: Endpoint>(_ endpoint: E) -> String {
        endpoint.target.removingPercentEncoding ?? endpoint.target
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// Records `request` and returns the script's answer to it, parking until the test answers its `since` when the
    /// script has none; a cancelled park throws `cancelled`, as a request the coordinator cancelled does.
    private func syncAnswer(to request: ScriptedSyncRequest) async throws(NetworkFailure) -> ScriptedSyncAnswer {
        let since = request.since?.rawValue
        let ticket = script.withLock { $0.newTicket() }
        return try await withTaskCancellationHandler { () async throws(NetworkFailure) -> ScriptedSyncAnswer in
            try await TrackedContinuation.wait { (resumer: TrackedResumer<ScriptedSyncAnswer, NetworkFailure>) in
                let (decided, woken) = script.withLock { script -> (ScriptedSyncDecision, [TrackedResumer<ParkWait, Never>]) in
                    script.received.append(request)
                    if let answer = script.answer(since: since) {
                        return (.answered(answer), [])
                    }
                    if Task.isCancelled {
                        return (.cancelled, [])
                    }
                    script.parked[ticket] = ParkedSync(since: since, resumer: resumer)
                    return (.parked, script.takeWaiters(matching: since))
                }
                switch decided {
                case .answered(let answer): resumer.resume(returning: answer)
                case .cancelled: resumer.resume(throwing: .cancelled)
                case .parked: break
                }
                woken.forEach { $0.resume(returning: .reached) }
            }
        } onCancel: {
            let parked = script.withLock { $0.parked.removeValue(forKey: ticket) }
            parked?.resumer.resume(throwing: .cancelled)
        }
    }

    /// The chunk response for `rooms`.
    private func chunk(_ rooms: [RoomId]) -> [UInt8] {
        chunk(rooms.map(\.rawValue))
    }

    /// The chunk response for the rooms named `rooms`.
    private func chunk(_ rooms: [String]) -> [UInt8] {
        let own = chunks.withLock { $0 }
        let fallback = chunkFallback.withLock { $0 }
        let members = rooms.compactMap { room in own[room] ?? fallback?(room) }
        return SyntheticSync.response(nextBatch: "chunk", joined: members, toDevice: chunkToDevice.withLock { $0 })
    }
}

/// Which parked `/sync` request a test waits for.
enum ParkMatch: Sendable, Equatable {
    /// A request from this `since` (`nil`: one without `since`, the skeleton).
    case since(String?)
    /// Any request: the script has ended.
    case anyRequest

    /// Whether a request from `since` matches.
    func matches(_ since: String?) -> Bool {
        switch self {
        case .since(let token): token == since
        case .anyRequest: true
        }
    }
}

/// How a wait for a parked request ended.
enum ParkWait: Sendable, Equatable {
    /// A matching request is parked.
    case reached
    /// The waiting task was cancelled first.
    case cancelled
}

/// Where the `/sync` script ends.
enum ScriptEnd: Sendable, Equatable {
    /// Where the answers end: a request without an answer for its `since` and no ordered answer left parks.
    case whenUnanswered
    /// After this many requests every request parks.
    case afterRequests(Int)
}

/// The `/sync` script and its parked requests, under one lock so an answer installed by a test and a request deciding
/// to park never miss each other.
private struct SyncScript {
    /// The ordered answers not yet given.
    var ordered: [ScriptedSyncAnswer] = []
    /// Answers by `since` (`nil` for a request without one).
    var bySince: [String?: ScriptedSyncAnswer] = [:]
    /// Where the script ends.
    var end = ScriptEnd.whenUnanswered
    /// The requests received, in order.
    var received: [ScriptedSyncRequest] = []
    /// Parked requests by ticket.
    var parked: [Int: ParkedSync] = [:]
    /// Tests waiting for a park, by ticket.
    var waiters: [Int: ParkWaiter] = [:]
    /// The last ticket handed out.
    private var lastTicket = 0

    /// A new ticket for a request or a waiter.
    mutating func newTicket() -> Int {
        lastTicket += 1
        return lastTicket
    }

    /// The answer to the latest received request, from `since`: none past the script's end.
    mutating func answer(since: String?) -> ScriptedSyncAnswer? {
        if case .afterRequests(let count) = end, received.count > count {
            return nil
        }
        if let keyed = bySince[since] {
            return keyed
        }
        return ordered.isEmpty ? nil : ordered.removeFirst()
    }

    /// Whether a request matching `match` is parked.
    func isParked(_ match: ParkMatch) -> Bool {
        parked.values.contains { match.matches($0.since) }
    }

    /// Removes and returns the resumers of the requests from `since` parked now, oldest first.
    mutating func takeParked(since: String?) -> [TrackedResumer<ScriptedSyncAnswer, NetworkFailure>] {
        let taken = parked.filter { $0.value.since == since }.sorted { $0.key < $1.key }
        taken.forEach { parked.removeValue(forKey: $0.key) }
        return taken.map(\.value.resumer)
    }

    /// Removes and returns the resumers of the waiters a request from `since` satisfies, oldest first.
    mutating func takeWaiters(matching since: String?) -> [TrackedResumer<ParkWait, Never>] {
        let taken = waiters.filter { $0.value.match.matches(since) }.sorted { $0.key < $1.key }
        taken.forEach { waiters.removeValue(forKey: $0.key) }
        return taken.map(\.value.resumer)
    }
}

/// What a `/sync` request found in the script.
private enum ScriptedSyncDecision {
    /// An answer.
    case answered(ScriptedSyncAnswer)
    /// None: it parked.
    case parked
    /// None, and its task was cancelled before it could park.
    case cancelled
}

/// A parked `/sync` request.
private struct ParkedSync {
    /// Its `since`.
    let since: String?
    /// Ends its wait with an answer or a failure.
    let resumer: TrackedResumer<ScriptedSyncAnswer, NetworkFailure>
}

/// A test waiting for a park.
private struct ParkWaiter {
    /// The request it waits for.
    let match: ParkMatch
    /// Ends its wait.
    let resumer: TrackedResumer<ParkWait, Never>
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
    /// The query as the server sees it, `name=value` in order: what decides whether a repeat is the same request.
    let query: [String]
    /// The chunk's rooms, named in the filter or not.
    let rooms: [RoomId]
    /// The client's attempt, which only grows its own deadline.
    let attempt: Int
}
