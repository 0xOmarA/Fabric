import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestTime
import Foundation
import Synchronization

/// A homeserver that answers the send pipeline's requests from a script and records them: a room-event `PUT`
/// returns `$<txnId>` as its event ID, a redaction `$redaction-<txnId>`, a join the room joined, the encryption state endpoint answers 404
/// (the room is unencrypted), and a test can hold the `PUT`s (they wait until released), have the next ones
/// refused, have every room creation refused, lose the responses of redactions the server applied, have
/// `POST /media/v1/create` answered `M_UNRECOGNIZED` (a server that only knows `POST /upload`), have created media IDs
/// stated with an `unused_expires_at` or expire on their upload (`404 M_NOT_FOUND`), and record the state writes it is
/// sent, each answered with an event ID.
///
/// It keeps account data (global and per room) as a server does, one whole document per request path: a `PUT` replaces
/// the document and a `GET` answers it, or 404 `M_NOT_FOUND` when none was written, so a shared-document edit the send
/// pipeline queues (`m.direct` after a direct invite's join, recent emoji after a reaction) reads its own write back and
/// ends, instead of looping on a server that never stores it.
///
/// A test can also script the answers to one request line (`script(_:first:)`), ahead of every rule above: a lost
/// response of a request the server applied, a refusal, or a JSON answer, in order; the bodies of every request are
/// kept per line (`bodies(of:)`), so a test reads what the code sent and answers the reads that follow from it.
///
/// A held `PUT` parks at a tracked wait, so a manual time source's `settle()` and the engine's `runUntilQuiescent()`
/// return while it is held. `awaitHeld(_:settling:)`, `awaitPuts(_:settling:)` and `awaitRequest(_:settling:)` wait
/// until the engine's clocks are quiescent and then say whether the server got there: a request that will never come
/// (the behaviour under test is wrong) ends the wait as `idleWithout` at once instead of leaving the test waiting, and
/// none of them involves a deadline.
final class ScriptedSendServer: RequestSender, TransferSender {
    /// The script, the log and the parked `PUT`s.
    private let state = Mutex(SendServerState())

    /// An empty script: every request succeeds.
    init() {}

    /// Holds every room-event `PUT` until `release()`.
    func hold() {
        state.withLock { $0.holding = .every }
    }

    /// Holds the room-event `PUT` of `transaction` only, until `release()`.
    func hold(_ transaction: TransactionId) {
        state.withLock { $0.holding = .only(transaction) }
    }

    /// Lets held `PUT`s go on, and later ones pass.
    func release() {
        let parked = state.withLock { state -> [TrackedResumer<Void, Never>] in
            state.holding = .none
            defer { state.parked = [] }
            return state.parked
        }
        parked.forEach { $0.resume(returning: ()) }
    }

    /// Whether `count` room-event `PUT`s are parked in `hold()` once `time`'s tracked tasks have nothing left to do.
    func awaitHeld(_ count: Int, settling time: ManualTimeSource) async -> ServerWait {
        await time.settle()
        return held >= count ? .reached : .idleWithout
    }

    /// Whether `count` room-event `PUT`s (refused and failed ones included) have been received once `time`'s tracked
    /// tasks have nothing left to do.
    func awaitPuts(_ count: Int, settling time: ManualTimeSource) async -> ServerWait {
        await time.settle()
        return puts.count >= count ? .reached : .idleWithout
    }

    /// Whether a request whose line (`METHOD path`, as `requests` logs it) is `line` has been received once `time`'s
    /// tracked tasks have nothing left to do.
    func awaitRequest(_ line: String, settling time: ManualTimeSource) async -> ServerWait {
        await time.settle()
        return requests.contains(line) ? .reached : .idleWithout
    }

    /// The account-data document a `PUT` to `path` stored, if any.
    func document(at path: String) -> JSONObject? {
        state.withLock { $0.documents[path] }
    }

    /// The request path of the account's global account data of `type`, as `requests` and `document(at:)` key it.
    static func accountDataPath(of user: UserId, type: String) -> String {
        path(of: GetAccountData(userId: user, type: type))
    }

    /// The decoded request path of `endpoint`.
    static func path<E: Endpoint>(of endpoint: E) -> String {
        endpoint.target.removingPercentEncoding ?? endpoint.target
    }

    /// Answers the next `count` room-event `PUT`s `502 Bad Gateway`, a failure worth retrying.
    func failTransiently(_ count: Int) {
        state.withLock { $0.transientFailures += count }
    }

    /// Fails the next `count` room-event `PUT`s before they leave, as a Mac without a network path does.
    func failWithoutPath(_ count: Int) {
        state.withLock { $0.pathFailures += count }
    }

    /// Refuses the next `count` room-event `PUT`s with `kind` and `status`.
    func refuse(_ count: Int, with kind: MatrixErrorKind, status: Int) {
        state.withLock { $0.refusals += Array(repeating: SendRefusal(kind: kind, status: status), count: count) }
    }

    /// Answers the next requests whose line (`METHOD path`, as `requests` logs it) is `line` with `replies`, one each in
    /// order and ahead of every other rule; later requests of the line are answered by those rules again.
    func script(_ line: String, first replies: [ScriptedReply]) {
        state.withLock { $0.scripted[line, default: []] += replies }
    }

    /// The JSON bodies of the requests whose line is `line`, in arrival order (empty bytes for a request without one).
    func bodies(of line: String) -> [[UInt8]] {
        state.withLock { $0.bodies[line] ?? [] }
    }

    /// Answers every `POST /createRoom` with `room` as the created room's ID.
    func createRooms(as room: RoomId) {
        state.withLock { $0.creationAnswer = .created(room) }
    }

    /// Refuses every `POST /createRoom` with `kind` and `status`.
    func refuseRoomCreations(with kind: MatrixErrorKind, status: Int) {
        state.withLock { $0.creationAnswer = .refused(SendRefusal(kind: kind, status: status)) }
    }

    /// Refuses the next `count` redactions with `kind` and `status`; the refused redactions are logged like the others.
    func refuseRedactions(_ count: Int, with kind: MatrixErrorKind, status: Int) {
        state.withLock { $0.redactionRefusals += Array(repeating: SendRefusal(kind: kind, status: status), count: count) }
    }

    /// Applies the next `count` redactions but loses their responses (the connection drops after the request).
    func loseRedactionResponses(_ count: Int) {
        state.withLock { $0.lostRedactions += count }
    }

    /// Refuses every upload with `kind` and `status`, as a server over a quota does (CR-W6-16).
    func refuseUploads(with kind: MatrixErrorKind, status: Int) {
        state.withLock { $0.uploadRefusal = SendRefusal(kind: kind, status: status) }
    }

    /// Answers the next `count` uploads of `part` to a created media ID `404 M_NOT_FOUND`, as a server that let the ID
    /// expire does (`content-repo.yaml` uploadContentToMXC).
    func expireUploads(of part: TransferPart, count: Int) {
        state.withLock { $0.expiries[part, default: 0] += count }
    }

    /// States each of `instants` (milliseconds on the homeserver's clock, `nil` for none) as `unused_expires_at` of the
    /// next `create`s, in order; later ones state none.
    func stateUnusedExpiry(_ instants: [Int64?]) {
        state.withLock { $0.unusedExpiries += instants }
    }

    /// Answers every `POST /media/v1/create` with `M_UNRECOGNIZED`, as a server without `create` does.
    func refuseMediaCreation() {
        state.withLock { $0.mediaCreationAnswer = .unrecognized }
    }

    /// Refuses every `POST /media/v1/create` with `kind` and `status`, as a server over a quota does (CR-W6-16).
    func refuseMediaCreation(with kind: MatrixErrorKind, status: Int) {
        state.withLock { $0.mediaCreationAnswer = .refused(SendRefusal(kind: kind, status: status)) }
    }

    /// Keeps the room's member list for invites, as a server applies them: an invite (`POST /invite`, or a guest's
    /// `PUT /state/m.room.member/{user}` stating `invite`) of a user who holds no membership, left or was invited is
    /// applied, and a user of `joining` then joins at once, as a target who accepts before the inviter's store shows the
    /// invite; an invite of a joined or banned user is refused `M_FORBIDDEN` (403), as tuwunel refuses it. The member
    /// event read back states the list's membership, and a user the list does not hold has none (404).
    func keepMembers(joiningOnInvite joining: Set<UserId>) {
        state.withLock { $0.members = MemberList(joining: joining) }
    }

    /// The answers to the invites received, in order: 200 for an applied invite, 403 for a refused one.
    var inviteStatuses: [Int] {
        state.withLock { $0.members?.inviteStatuses ?? [] }
    }

    /// The redaction `PUT`s received, in order.
    var redactions: [ServedRedaction] {
        state.withLock { $0.redactions }
    }

    /// How many `POST /media/v1/create` requests were received.
    var mediaCreations: Int {
        state.withLock { $0.mediaCreations }
    }

    /// The uploads received, in order.
    var uploads: [ServedUpload] {
        state.withLock { $0.uploads }
    }

    /// The media IDs `create` reserved, in order.
    var createdMedia: [MxcUri] {
        state.withLock { $0.createdMedia }
    }

    /// The state writes (`PUT /rooms/{roomId}/state/{type}/{key}`) received, in order.
    var stateWrites: [ServedStateWrite] {
        state.withLock { $0.stateWrites }
    }

    /// How many `POST /createRoom` requests were received.
    var roomCreations: Int {
        state.withLock { $0.roomCreations }
    }

    /// The room-event `PUT`s received, in order: transaction ID and body.
    var puts: [ServedPut] {
        state.withLock { $0.puts }
    }

    /// How many room-event `PUT`s failed without a network path.
    var pathlessAttempts: Int {
        state.withLock { $0.pathlessAttempts }
    }

    /// How many `PUT`s wait in `hold()`.
    var held: Int {
        state.withLock { $0.parked.count }
    }

    /// Every request received through `send` and `read`, as `METHOD path` with the path decoded, oldest first.
    var requests: [String] {
        state.withLock { $0.requests }
    }

    /// Answers a request from the script.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let path = log(endpoint)
        if let scripted = try scriptedAnswer(endpoint, at: path, trace: options.trace) {
            return scripted
        }
        if Self.isAccountData(path) {
            return try accountData(endpoint, at: path, trace: options.trace)
        }
        if endpoint is CreateContent {
            let answer = state.withLock { state -> MediaCreationAnswer in
                state.mediaCreations += 1
                return state.mediaCreationAnswer
            }
            switch answer {
            case .created:
                break
            case .unrecognized:
                throw .rejected(.unrecognized, status: 404)
            case .refused(let refusal):
                throw .rejected(refusal.kind, status: refusal.status)
            }
            let uri = "mxc://example.org/m\(UUID().uuidString.prefix(8))"
            let expiry = state.withLock { state -> Int64? in
                state.createdMedia.append(try! MxcUri(uri))
                return state.unusedExpiries.isEmpty ? nil : state.unusedExpiries.removeFirst()
            }
            let expires = expiry.map { #","unused_expires_at":\#($0)"# } ?? ""
            return try Self.answer(E.self, json: #"{"content_uri":"\#(uri)"\#(expires)}"#, trace: options.trace)
        }
        if let join = endpoint as? JoinRoom {
            return try Self.answer(E.self, json: #"{"room_id":"\#(join.roomIdOrAlias.rawValue)"}"#, trace: options.trace)
        }
        if let redaction = endpoint as? RedactEvent {
            let (lost, refusal) = state.withLock { state -> (Bool, SendRefusal?) in
                state.redactions.append(
                    ServedRedaction(event: redaction.eventId, transaction: redaction.txnId, reason: redaction.request.reason))
                if !state.redactionRefusals.isEmpty {
                    return (false, state.redactionRefusals.removeFirst())
                }
                guard state.lostRedactions > 0 else {
                    return (false, nil)
                }
                state.lostRedactions -= 1
                return (true, nil)
            }
            if let refusal {
                throw .rejected(refusal.kind, status: refusal.status)
            }
            if lost {
                throw .outcomeUnknown(.connectionLostAfterSend)
            }
            return try Self.answer(E.self, json: #"{"event_id":"$redaction-\#(redaction.txnId.rawValue)"}"#, trace: options.trace)
        }
        if let invited = Self.invitee(of: endpoint) {
            let applied = state.withLock { state -> Bool? in state.members?.invite(invited) }
            switch applied {
            case .some(false): throw .rejected(.forbidden, status: 403)
            case .some(true), .none: break
            }
            if endpoint is SetRoomStateWithKey {
                return try Self.answer(E.self, json: #"{"event_id":"$invite-\#(UUID().uuidString.prefix(8))"}"#, trace: options.trace)
            }
        }
        if let write = endpoint as? SetRoomStateWithKey, write.eventType.rawValue != "m.room.member" {
            let index = state.withLock { state -> Int in
                state.stateWrites.append(
                    ServedStateWrite(eventType: write.eventType.rawValue, stateKey: write.stateKey.rawValue, content: write.content.jsonValue().encoded()))
                return state.stateWrites.count
            }
            return try Self.answer(E.self, json: #"{"event_id":"$state-\#(index)"}"#, trace: options.trace)
        }
        if endpoint is CreateRoom {
            let answer = state.withLock { state -> RoomCreationAnswer in
                state.roomCreations += 1
                return state.creationAnswer
            }
            switch answer {
            case .scripted: break
            case .created(let room): return try Self.answer(E.self, json: #"{"room_id":"\#(room.rawValue)"}"#, trace: options.trace)
            case .refused(let refusal): throw .rejected(refusal.kind, status: refusal.status)
            }
        }
        guard let put = endpoint as? SendMessage else {
            return try Self.answer(E.self, json: "{}", trace: options.trace)
        }
        let noPath = state.withLock { state -> Bool in
            guard state.pathFailures > 0 else {
                return false
            }
            state.pathFailures -= 1
            state.pathlessAttempts += 1
            return true
        }
        if noPath {
            throw .connectivity(.noPath)
        }
        let (transient, refusal) = state.withLock { state -> (Bool, SendRefusal?) in
            state.puts.append(ServedPut(transaction: put.txnId, eventType: put.eventType.rawValue, body: put.content.jsonValue().encoded()))
            if state.transientFailures > 0 {
                state.transientFailures -= 1
                return (true, nil)
            }
            return (false, state.refusals.isEmpty ? nil : state.refusals.removeFirst())
        }
        if transient {
            throw .serverUnavailable(status: 502)
        }
        if let refusal {
            throw .rejected(refusal.kind, status: refusal.status)
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            let resumeNow = state.withLock { state -> Bool in
                guard state.holding.holds(put.txnId) else {
                    return true
                }
                state.parked.append(resumer)
                return false
            }
            if resumeNow {
                resumer.resume(returning: ())
            }
        }
        return try Self.answer(E.self, json: #"{"event_id":"$\#(put.txnId.rawValue)"}"#, trace: options.trace)
    }

    /// Answers a read: 404 for any state key, no joined room (a room creation's read-back finds none), an empty
    /// member list otherwise.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let path = log(endpoint)
        if let scripted = try scriptedAnswer(endpoint, at: path, trace: options.base.trace) {
            return scripted
        }
        if Self.isAccountData(path) {
            return try accountData(endpoint, at: path, trace: options.base.trace)
        }
        if let read = endpoint as? GetRoomStateWithKey {
            let held = state.withLock { state -> String? in
                read.eventType.rawValue == "m.room.member" ? state.members?.memberships[read.stateKey.rawValue] : nil
            }
            guard let held else {
                throw .rejected(.notFound, status: 404)
            }
            return try Self.answer(E.self, json: #"{"membership":"\#(held)"}"#, trace: options.base.trace)
        }
        if endpoint is GetJoinedRooms {
            return try Self.answer(E.self, json: #"{"joined_rooms":[]}"#, trace: options.base.trace)
        }
        return try Self.answer(E.self, json: #"{"chunk":[]}"#, trace: options.base.trace)
    }

    /// Accepts every upload, unless uploads are refused or the part's next upload to a created ID is scripted to find it
    /// expired: a `PUT` at its created media ID, a `POST` at a media ID the server allocates. Each upload is logged with
    /// the bytes of the file it streamed.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        if let refusal = state.withLock({ $0.uploadRefusal }) {
            throw .rejected(refusal.kind, status: refusal.status)
        }
        let uri: MxcUri
        let method: UploadMethod
        let file: StagedFile
        do {
            switch request.operation {
            case .toCreated(let endpoint):
                uri = try MxcUri("mxc://\(endpoint.serverName.rawValue)/\(endpoint.mediaId)")
                method = .toCreated
                file = endpoint.file
            case .direct(let endpoint):
                uri = try MxcUri("mxc://example.org/d\(UUID().uuidString.prefix(8))")
                method = .direct
                file = endpoint.file
            }
        } catch {
            throw .localFault(.unbuildableRequest(.invalidURL))
        }
        let bytes = (try? Data(contentsOf: file.url)).map(Array.init) ?? []
        let expired = state.withLock { state -> Bool in
            let expires = method == .toCreated && state.expiries[progress.part, default: 0] > 0
            if expires {
                state.expiries[progress.part, default: 0] -= 1
            }
            state.uploads.append(ServedUpload(method: method, uri: uri, part: progress.part, expired: expires, bytes: bytes))
            return expires
        }
        if expired {
            throw .rejected(.notFound, status: 404)
        }
        return UploadReceipt(uri: uri, serverDate: .unknown(.notReportedByServer))
    }

    /// No downloads in these tests.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure) -> DownloadReceipt {
        throw .localFault(.unbuildableRequest(.invalidURL))
    }

    /// Logs `endpoint` as `METHOD path`, keeps its body under that line, and returns the decoded path.
    private func log<E: Endpoint>(_ endpoint: E) -> String {
        let path = Self.path(of: endpoint)
        let body: [UInt8] =
            switch endpoint.body {
            case .json(let encoded): encoded.bytes
            case .none, .form, .file: []
            }
        state.withLock { state in
            let line = "\(E.method.rawValue) \(path)"
            state.requests.append(line)
            state.bodies[line, default: []].append(body)
        }
        return path
    }

    /// The next scripted reply of the request line of `endpoint` at `path`, taken from the script; `nil` when none is
    /// left, so the server's other rules answer.
    private func scriptedAnswer<E: Endpoint>(_ endpoint: E, at path: String, trace: TraceID) throws(NetworkFailure) -> Received<E.Response>? {
        let line = "\(E.method.rawValue) \(path)"
        let reply = state.withLock { state -> ScriptedReply? in
            guard var replies = state.scripted[line], !replies.isEmpty else {
                return nil
            }
            let next = replies.removeFirst()
            state.scripted[line] = replies
            return next
        }
        switch reply {
        case .none: return nil
        case .lost: throw .outcomeUnknown(.connectionLostAfterSend)
        case .refused(let kind, let status): throw .rejected(kind, status: status)
        case .json(let text): return try Self.answer(E.self, json: text, trace: trace)
        }
    }

    /// Whether `path` is an account-data document's, global (`/user/{userId}/account_data/{type}`) or per room
    /// (`/user/{userId}/rooms/{roomId}/account_data/{type}`).
    private static func isAccountData(_ path: String) -> Bool {
        path.contains("/account_data/")
    }

    /// Answers an account-data request from the stored documents: a `PUT` stores its body's object and answers `{}`, a
    /// `GET` answers the stored object or 404 `M_NOT_FOUND`.
    private func accountData<E: Endpoint>(_ endpoint: E, at path: String, trace: TraceID) throws(NetworkFailure) -> Received<E.Response> {
        let answer = state.withLock { state -> JSONObject? in
            switch (E.method, endpoint.body) {
            case (.put, .json(let encoded)):
                guard let root = try? JSONDocument.parse(encoded.bytes).root, let object = try? JSONObject(json: root) else {
                    return nil
                }
                state.documents[path] = object
                return JSONObject(members: [])
            case (.get, _):
                return state.documents[path]
            case (.put, _), (.post, _), (.delete, _):
                return nil
            }
        }
        guard let answer else {
            throw .rejected(.notFound, status: 404)
        }
        return try Self.answer(E.self, json: String(decoding: JSONValue.object(answer).encoded(), as: UTF8.self), trace: trace)
    }

    /// The user an invite request invites: `POST /invite`'s user, or the state key of a member event stating `invite`.
    private static func invitee(of endpoint: some Endpoint) -> String? {
        if let invite = endpoint as? InviteUser {
            return invite.request.userId.rawValue
        }
        guard let write = endpoint as? SetRoomStateWithKey, write.eventType.rawValue == "m.room.member",
            case .string("invite") = write.content["membership"]
        else {
            return nil
        }
        return write.stateKey.rawValue
    }

    /// A decoded 200 answer of `json`.
    private static func answer<E: Endpoint>(_ endpoint: E.Type, json: String, trace: TraceID) throws(NetworkFailure) -> Received<E.Response> {
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try endpoint.decode(HTTPResponse(status: 200, body: .memory(Array(json.utf8))))
        } catch {
            throw .protocolViolation(error)
        }
        return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: trace, attempt: 1))
    }
}

/// The scripted server's state.
private struct SendServerState: Sendable {
    /// Which `PUT`s are held.
    var holding = PutHold.none
    /// Held `PUT`s.
    var parked: [TrackedResumer<Void, Never>] = []
    /// Refusals for the next `PUT`s.
    var refusals: [SendRefusal] = []
    /// The `PUT`s received.
    var puts: [ServedPut] = []
    /// How room creations are answered.
    var creationAnswer = RoomCreationAnswer.scripted
    /// The room creations received.
    var roomCreations = 0
    /// How many more redactions lose their response.
    var lostRedactions = 0
    /// How many more room-event `PUT`s fail with a 502.
    var transientFailures = 0
    /// How many more room-event `PUT`s fail without a network path.
    var pathFailures = 0
    /// How many room-event `PUT`s failed without a network path.
    var pathlessAttempts = 0
    /// The refusals the next redactions get.
    var redactionRefusals: [SendRefusal] = []
    /// The redactions received.
    var redactions: [ServedRedaction] = []
    /// How `create` is answered.
    var mediaCreationAnswer = MediaCreationAnswer.created
    /// The `create` requests received.
    var mediaCreations = 0
    /// The uploads received.
    var uploads: [ServedUpload] = []
    /// The refusal of every upload, when the test refuses them.
    var uploadRefusal: SendRefusal?
    /// How many more uploads of each part to a created ID find it expired.
    var expiries: [TransferPart: Int] = [:]
    /// The `unused_expires_at` of the next `create`s.
    var unusedExpiries: [Int64?] = []
    /// The media IDs `create` reserved.
    var createdMedia: [MxcUri] = []
    /// The state writes received.
    var stateWrites: [ServedStateWrite] = []
    /// The room's member list, when the test keeps one.
    var members: MemberList?
    /// Every request through `send` and `read`, as `METHOD path`.
    var requests: [String] = []
    /// Account-data documents by decoded request path.
    var documents: [String: JSONObject] = [:]
    /// The scripted replies left, by request line.
    var scripted: [String: [ScriptedReply]] = [:]
    /// The request bodies, by request line.
    var bodies: [String: [[UInt8]]] = [:]
}

/// A scripted answer to one request.
enum ScriptedReply: Sendable {
    /// The server applied the request and its response was lost on the way back: the caller sees an unknown outcome.
    case lost
    /// The server refused the request with this Matrix error and HTTP status.
    case refused(MatrixErrorKind, status: Int)
    /// A 200 answer of this JSON text.
    case json(String)
}

/// Whether the server got where a test waited for it to get.
enum ServerWait: Sendable, Equatable {
    /// It did.
    case reached
    /// Everything on the engine's clocks waits for a stimulus and the server never got there.
    case idleWithout
}

/// The member list of `ScriptedSendServer.keepMembers(joiningOnInvite:)`.
private struct MemberList: Sendable {
    /// The users who join as soon as they are invited.
    let joining: Set<UserId>
    /// Each user's membership by user ID text.
    var memberships: [String: String] = [:]
    /// The answers to the invites received.
    var inviteStatuses: [Int] = []

    /// Applies an invite of `user`; false when the server refuses it.
    mutating func invite(_ user: String) -> Bool {
        switch memberships[user] {
        case "join", "ban":
            inviteStatuses.append(403)
            return false
        default:
            inviteStatuses.append(200)
            memberships[user] = joining.contains { $0.rawValue == user } ? "join" : "invite"
            return true
        }
    }
}

/// How the server answers `POST /createRoom`.
private enum RoomCreationAnswer: Sendable {
    /// As every other request without a script of its own.
    case scripted
    /// With this room as the created room.
    case created(RoomId)
    /// With this refusal.
    case refused(SendRefusal)
}

/// How the server answers `POST /media/v1/create`.
private enum MediaCreationAnswer: Sendable {
    /// With a fresh media ID.
    case created
    /// With `M_UNRECOGNIZED`, as a server without `create`.
    case unrecognized
    /// With this refusal.
    case refused(SendRefusal)
}

/// Which room-event `PUT`s the server holds.
private enum PutHold: Sendable {
    /// None.
    case none
    /// Every one.
    case every
    /// The one of this transaction.
    case only(TransactionId)

    /// Whether the `PUT` of `transaction` is held.
    func holds(_ transaction: TransactionId) -> Bool {
        switch self {
        case .none: false
        case .every: true
        case .only(let held): held == transaction
        }
    }
}

/// One scripted refusal.
private struct SendRefusal: Sendable {
    /// The error kind.
    let kind: MatrixErrorKind
    /// The status.
    let status: Int
}

/// One room-event `PUT` the server received.
struct ServedPut: Sendable, Equatable {
    /// Its transaction ID.
    let transaction: TransactionId
    /// Its wire type.
    let eventType: String
    /// Its body bytes.
    let body: [UInt8]
}

/// One redaction `PUT` the server received.
struct ServedRedaction: Sendable, Equatable {
    /// The redacted event.
    let event: EventId
    /// Its transaction ID.
    let transaction: TransactionId
    /// The body's `reason`.
    let reason: String?
}

/// One upload the server received.
struct ServedUpload: Sendable, Equatable {
    /// How it went up.
    let method: UploadMethod
    /// The URI the bytes went to.
    let uri: MxcUri
    /// Which part of the item it was.
    let part: TransferPart
    /// Whether the server answered that the media ID expired (`404 M_NOT_FOUND`) instead of storing the bytes.
    let expired: Bool
    /// The bytes of the file it streamed.
    let bytes: [UInt8]
}

/// One state write the server received.
struct ServedStateWrite: Sendable, Equatable {
    /// The state event type.
    let eventType: String
    /// The state key.
    let stateKey: String
    /// The content's bytes.
    let content: [UInt8]

    /// The content as JSON.
    var json: JSONValue? {
        try? JSONDocument.parse(content).root.value()
    }
}

/// How an upload went up.
enum UploadMethod: Sendable, Equatable {
    /// `PUT /upload/{server}/{mediaId}` to a created media ID.
    case toCreated
    /// `POST /upload`, the server allocating the media ID.
    case direct
}

/// DC's room facts in EI's terms, over the store's own reads (the forwarding conformance the runtime provides).
struct SyncRoomFacts: RoomFactsSource {
    /// DC's facts.
    let facts: RoomFacts

    /// Facts of `account`.
    init(account: UserId) {
        facts = RoomFacts(account: account)
    }

    /// The tri-state in a snapshot.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        Self.fact(try facts.encryption(of: room, in: snapshot))
    }

    /// The tri-state in the writer's transaction.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        Self.fact(try facts.encryption(of: room, in: txn))
    }

    /// Joined plus admitted invited members, from a complete list only.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        try facts.recipients(of: room, in: txn).map { ShareRecipients(joined: $0.joined, invited: $0.invited) }
    }

    /// The history visibility.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        try facts.historyVisibility(of: room, in: txn)
    }

    /// The refresh the room waits for.
    func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        try facts.pendingStateRefresh(of: room, in: txn)
    }

    /// The account's membership.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        try facts.ownMembership(of: room, in: txn).map { fact in
            switch fact {
            case .joined: .joined
            case .invited: .invited
            case .knocked: .knocked
            case .left: .left
            case .banned: .banned
            }
        }
    }

    /// DC's tri-state in EI's terms (only the plaintext case matters to these tests).
    private static func fact(_ encryption: FabricSync.RoomEncryption) -> RoomEncryptionFact {
        switch encryption {
        case .unknown:
            .unknown
        case .unencrypted(let confirmation):
            .unencrypted(confirmedBy: PlaintextConfirmation(evidence: .completeSnapshot, commit: confirmation.commit))
        case .encrypted(let settings, _):
            .encrypted(RoomEncryptionParameters(algorithm: settings.algorithm, period: .specDefault, messages: .specDefault), downgrade: .none)
        }
    }
}

/// A custody mirror that is always writable and has every watermark.
struct OpenSendCustody: SendCustody {
    /// Writable.
    func availability() -> MirrorAvailability {
        .writable
    }

    /// Outbound crypto may run.
    func awaitOutboundAllowed() async {}

    /// Every watermark is mirrored.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}

/// A homeserver clock at a fixed instant.
struct FixedHomeserverClock: HomeserverClock {
    /// 2023-11-14.
    func now() -> Knowledge<ServerInstant> {
        .known(ServerInstant(milliseconds: 1_700_000_000_000))
    }
}

/// A homeserver clock the test moves by hand, starting at `FixedHomeserverClock`'s instant.
final class SteppedHomeserverClock: HomeserverClock {
    /// The current instant.
    private let instant = Mutex(ServerInstant(milliseconds: 1_700_000_000_000))

    /// A clock at 2023-11-14.
    init() {}

    /// The current instant.
    func now() -> Knowledge<ServerInstant> {
        .known(current)
    }

    /// The current instant, as the test reads it.
    var current: ServerInstant {
        instant.withLock { $0 }
    }

    /// Moves the clock `duration` on.
    func advance(by duration: Duration) {
        instant.withLock { $0 = $0.advanced(by: duration) }
    }
}

/// A server that states no upload limit.
struct UnknownUploadLimit: UploadLimitSource {
    /// Unknown.
    func uploadLimit(in txn: borrowing WriteTransaction) -> UploadLimit {
        .unknown
    }
}

/// A server that states this upload limit.
struct StatedUploadLimit: UploadLimitSource {
    /// The limit in bytes.
    let bytes: Int64

    /// The limit.
    func uploadLimit(in txn: borrowing WriteTransaction) -> UploadLimit {
        .bytes(bytes)
    }
}
