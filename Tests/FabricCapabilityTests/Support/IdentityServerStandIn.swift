import CryptoKit
import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import Foundation
import Synchronization

/// A small identity server for capability tests (identity-service-api.md v2), reached through the app's transport
/// seam: the composition's `AppSystem.transport` is this transport, which answers requests to `https://<host>` itself
/// and hands every other request to the production transport unchanged. Nothing touches the Mac's trust store; the
/// app's identity requests never leave the process.
///
/// It is the weaker oracle in every test that uses it: it was written beside the code it checks, from the same
/// specification, so it can share a misreading. Each test therefore checks what it can on tuwunel too.
///
/// What it serves:
/// - the status check, `/account/register` (which asks `verify` whose OpenID token the app sent: tuwunel's own answer
///   in the tests), `/account`, `/account/logout`, `/terms` (GET and POST) with the policies it was given, refusing
///   every authenticated request with `M_TERMS_NOT_SIGNED` until they are accepted, `/hash_details` and `/lookup` with
///   `sha256` (computed here with CryptoKit, not with Fabric's hashing) and a pepper of its own, and the email
///   validation session (`/validate/email/requestToken`, `/submitToken`) with a known code;
/// - the homeserver's half that tuwunel does not implement (it refuses `invite` by address with `M_THREEPID_DENIED`,
///   ignores `invite_3pid` at creation and has no `/account/3pid/bind`): an invitation by address, in a room or in a
///   creation that tuwunel itself performs, is stored here (`/store-invite`'s work) and its `m.room.third_party_invite`
///   event is sent to tuwunel as the inviter with the app's own token, so the room on tuwunel holds the event; a bind
///   of a validated session binds the address here; an unbind removes it;
/// - optionally the server-name host's `/.well-known/matrix/client`, naming this server as discovery would, and its
///   `/.well-known/matrix/support` with a support page, or a 404 without one.
final class IdentityServerStandIn: HTTPTransport, Sendable {
    /// The base URL the app is given: `https://<host>`.
    let base: URL
    /// The production transport every other request goes to.
    private let inner: any HTTPTransport
    /// The homeserver's URL as the app reaches it (the app's listener).
    private let homeserver: URL
    /// The host whose `.well-known/matrix/client` this serves, if any.
    private let wellKnownHost: String?
    /// The support page that host's `.well-known/matrix/support` names, when it serves one.
    private let supportPage: String?
    /// Asks the homeserver whose OpenID token this is.
    private let verify: @Sendable (String) async -> String?
    /// Sends one request of the homeserver's half straight to tuwunel as the inviter (method, path, JSON body; the
    /// status and the JSON answer), never through the app's listener: the app's own request stays the one open exchange
    /// its settle sees, so the app is not taken for at rest while tuwunel is still answering the stand-in.
    private let direct: @Sendable (String, String, JSONValue) async -> (status: Int, body: JSONValue?)
    /// The state.
    private let state: Mutex<StandInState>

    /// The code every validation session accepts.
    static let code = "246810"

    /// A stand-in at `https://<host>` in front of `inner`, for an app whose homeserver is `homeserver`, serving
    /// `policies` as its terms; `verify` turns an OpenID token into its user ID, and `direct` sends the homeserver
    /// half's requests to tuwunel.
    init(
        host: String, inner: any HTTPTransport, homeserver: URL, policies: [StandInPolicy] = [], wellKnownHost: String? = nil,
        supportPage: String? = nil, verify: @escaping @Sendable (String) async -> String?,
        direct: @escaping @Sendable (String, String, JSONValue) async -> (status: Int, body: JSONValue?)
    ) {
        self.direct = direct
        self.supportPage = supportPage
        base = URL(string: "https://\(host)")!
        self.inner = inner
        self.homeserver = homeserver
        self.wellKnownHost = wellKnownHost
        self.verify = verify
        state = Mutex(StandInState(policies: policies))
    }

    /// The `id_server` name of this server.
    var serverName: String {
        base.host() ?? ""
    }

    // MARK: Observations

    /// The paths the app sent here, in order (identity paths only).
    var requests: [String] {
        state.withLock { $0.log }
    }

    /// The addresses bound now, with their user IDs.
    var bindings: [StandInAddress: String] {
        state.withLock { $0.bindings }
    }

    /// The invitations stored, in order.
    var invitations: [StandInInvitation] {
        state.withLock { $0.invitations }
    }

    /// The policy URLs accepted so far, by user ID.
    var accepted: [String: Set<String>] {
        state.withLock { $0.accepted }
    }

    /// Holds the next request of `route` (the path after `/_matrix/identity/v2`, such as `/hash_details`) until
    /// `releaseHeld()`, as a slow identity server would; later requests of the route are answered at once.
    func holdNext(_ route: String) {
        state.withLock { _ = $0.holdingNext.insert(route) }
    }

    /// How many requests are held now.
    var heldCount: Int {
        state.withLock { $0.held.count }
    }

    /// Answers every held request.
    func releaseHeld() {
        let held = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            defer { state.held = [] }
            return state.held
        }
        held.forEach { $0.resume() }
    }

    /// Binds `address` to `user` as another client of that user would have (the lookups find it).
    func bind(_ address: StandInAddress, to user: String) {
        state.withLock { $0.bindings[address] = user }
    }

    // MARK: HTTPTransport

    /// Answers a request to this server or to the emulated homeserver half; passes every other request on.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        let host = request.url.host()
        if host == base.host() {
            let task = Task { [self] in
                let answer = await identity(request)
                Self.deliver(answer, to: observer)
            }
            return StandInHandle(task: task)
        }
        if let wellKnownHost, host == wellKnownHost, request.url.path() == "/.well-known/matrix/support" {
            let answer = supportPage.map { StandInAnswer(200, ["support_page": .string($0)]) } ?? .error(404, "M_NOT_FOUND")
            Self.deliver(answer, to: observer)
            return StandInHandle(task: nil)
        }
        if let wellKnownHost, host == wellKnownHost, request.url.path() == "/.well-known/matrix/client" {
            Self.deliver(
                StandInAnswer(200, ["m.homeserver": ["base_url": .string(homeserver.absoluteString)], "m.identity_server": ["base_url": .string(base.absoluteString)]]),
                to: observer)
            return StandInHandle(task: nil)
        }
        if request.url.host() == homeserver.host(), request.url.port == homeserver.port, let emulated = homeserverHalf(request) {
            let task = Task {
                Self.deliver(await emulated(), to: observer)
            }
            return StandInHandle(task: task)
        }
        return inner.start(request, observer: observer)
    }

    /// Closes the production transport's idle connections.
    func flushConnections() async {
        await inner.flushConnections()
    }

    // MARK: The identity server

    /// The answer to one identity request.
    private func identity(_ request: TransportRequest) async -> StandInAnswer {
        let path = request.url.path()
        state.withLock { $0.log.append("\(request.method.rawValue) \(path)") }
        let prefix = "/_matrix/identity/v2"
        guard path.hasPrefix(prefix) else {
            return .error(404, "M_UNRECOGNIZED")
        }
        let route = String(path.dropFirst(prefix.count))
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let held = state.withLock { state -> Bool in
                guard state.holdingNext.remove(route) != nil else {
                    return false
                }
                state.held.append(waiter)
                return true
            }
            if !held {
                waiter.resume()
            }
        }
        let body = Self.body(of: request)
        switch (request.method, route) {
        case (.get, ""), (.get, "/"):
            return StandInAnswer(200, [:])
        case (.get, "/terms"):
            return StandInAnswer(200, ["policies": .object(state.withLock { $0.termsDocument })])
        case (.post, "/account/register"):
            guard let openId = try? body?.decode(String.self, at: "access_token"), let user = await verify(openId) else {
                return .error(401, "M_UNKNOWN_TOKEN")
            }
            let token = state.withLock { $0.register(user) }
            return StandInAnswer(200, ["token": .string(token)])
        default:
            break
        }
        guard case .identityBearer(let bearer) = request.authorization, let user = state.withLock({ $0.tokens[bearer.revealForAuthorizationHeader()] }) else {
            return .error(401, "M_UNAUTHORIZED")
        }
        switch (request.method, route) {
        case (.get, "/account"):
            return StandInAnswer(200, ["user_id": .string(user)])
        case (.post, "/account/logout"):
            state.withLock { _ = $0.tokens.removeValue(forKey: bearer.revealForAuthorizationHeader()) }
            return StandInAnswer(200, [:])
        case (.post, "/terms"):
            let urls = (try? body?.member("user_accepts").elements().map { view throws(JSONDecodingError) in try view.string() }) ?? []
            state.withLock { $0.accepted[user, default: []].formUnion(urls) }
            return StandInAnswer(200, [:])
        default:
            break
        }
        guard state.withLock({ $0.signed(user) }) else {
            return .error(403, "M_TERMS_NOT_SIGNED")
        }
        switch (request.method, route) {
        case (.get, "/hash_details"):
            return StandInAnswer(200, ["algorithms": ["sha256"], "lookup_pepper": .string(StandInState.pepper)])
        case (.post, "/lookup"):
            return lookup(body)
        case (.post, "/validate/email/requestToken"):
            guard let email = try? body?.decode(String.self, at: "email"), let secret = try? body?.decode(String.self, at: "client_secret") else {
                return .error(400, "M_MISSING_PARAM")
            }
            let sid = state.withLock { $0.open(StandInAddress(medium: "email", address: email), secret: secret) }
            return StandInAnswer(200, ["sid": .string(sid)])
        case (.post, "/validate/email/submitToken"):
            let sid = (try? body?.decode(String.self, at: "sid")) ?? ""
            let code = (try? body?.decode(String.self, at: "token")) ?? ""
            let success = state.withLock { $0.submit(sid: sid, code: code.filter { !$0.isWhitespace }) }
            return StandInAnswer(200, ["success": .bool(success)])
        default:
            return .error(404, "M_UNRECOGNIZED")
        }
    }

    /// `POST /lookup` with `sha256`: each hash of a bound address the request asked for, mapped to its user.
    private func lookup(_ body: JSONView?) -> StandInAnswer {
        guard let body, (try? body.decode(String.self, at: "algorithm")) == "sha256", (try? body.decode(String.self, at: "pepper")) == StandInState.pepper else {
            return .error(400, "M_INVALID_PEPPER")
        }
        let asked = Set((try? body.member("addresses").elements().map { view throws(JSONDecodingError) in try view.string() }) ?? [])
        let bindings = state.withLock { $0.bindings }
        var mappings = JSONObject()
        for (address, user) in bindings {
            let hash = Self.hash(address)
            if asked.contains(hash) {
                mappings = JSONObject(members: mappings.members + [JSONObject.Member(key: JSONKey(hash), value: .string(user))])
            }
        }
        return StandInAnswer(200, ["mappings": .object(mappings)])
    }

    /// The spec's hashed lookup query of `address`: SHA-256 of "address medium pepper", unpadded URL-safe base64.
    static func hash(_ address: StandInAddress) -> String {
        let digest = SHA256.hash(data: Data("\(address.address) \(address.medium) \(StandInState.pepper)".utf8))
        return Data(digest).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: The homeserver's half

    /// The emulation of a homeserver request tuwunel does not implement, or nil to pass it on.
    private func homeserverHalf(_ request: TransportRequest) -> (@Sendable () async -> StandInAnswer)? {
        let path = request.url.path(percentEncoded: false)
        let body = Self.body(of: request)
        guard request.method == .post, let body else {
            return nil
        }
        if path.hasPrefix("/_matrix/client/v3/rooms/"), path.hasSuffix("/invite"), let server = try? body.decode(String.self, at: "id_server") {
            let room = String(path.dropFirst("/_matrix/client/v3/rooms/".count).dropLast("/invite".count))
            return { [self] in await invite(body, server: server, room: room, as: request) }
        }
        if path == "/_matrix/client/v3/createRoom", let invites = try? body.member("invite_3pid").elements(), !invites.isEmpty {
            return { [self] in await createRoom(request, inviting: invites) }
        }
        if path == "/_matrix/client/v3/account/3pid/bind" {
            return { [self] in bind(body) }
        }
        if path == "/_matrix/client/v3/account/3pid/unbind" {
            return { [self] in unbind(body) }
        }
        return nil
    }

    /// `POST /rooms/{roomId}/invite` by address: stores the invitation as `/store-invite` would and sends its
    /// `m.room.third_party_invite` event to tuwunel as the inviter.
    private func invite(_ body: JSONView, server: String, room: String, as request: TransportRequest) async -> StandInAnswer {
        let status = await announce(body, server: server, room: room, as: request)
        return status == 200 ? StandInAnswer(200, [:]) : .error(status, status == 400 ? "M_THREEPID_DENIED" : "M_UNKNOWN")
    }

    /// `POST /createRoom` with `invite_3pid`: tuwunel creates the room (it ignores `invite_3pid`), then each invitation
    /// is stored and announced in the new room as `invite` does; tuwunel's answer is the answer.
    private func createRoom(_ request: TransportRequest, inviting invites: [JSONView]) async -> StandInAnswer {
        guard case .bytes(let bytes) = request.body, let sent = try? JSONDocument.parse(bytes).root.value() else {
            return .error(400, "M_NOT_JSON")
        }
        let (status, answer) = await direct("POST", "/_matrix/client/v3/createRoom", sent)
        guard status == 200, case .object(let object)? = answer, case .string(let room)? = object["room_id"] else {
            return StandInAnswer(status, answer ?? [:])
        }
        for invite in invites {
            let server = (try? invite.decode(String.self, at: "id_server")) ?? ""
            _ = await announce(invite, server: server, room: room, as: request)
        }
        return StandInAnswer(200, ["room_id": .string(room)])
    }

    /// Stores the invitation `body` names and sends its event to `room` on tuwunel as the inviter (`direct`): the status
    /// of that write, or 400 when the invitation names another server, an unknown token, unaccepted terms or not an email.
    private func announce(_ body: JSONView, server: String, room: String, as request: TransportRequest) async -> Int {
        guard server == serverName, let token = try? body.decode(String.self, at: "id_access_token"),
            let inviter = state.withLock({ $0.tokens[token] }), state.withLock({ $0.signed(inviter) }),
            let medium = try? body.decode(String.self, at: "medium"), medium == "email", let address = try? body.decode(String.self, at: "address")
        else {
            return 400
        }
        let invitation = state.withLock { $0.storeInvite(StandInAddress(medium: medium, address: address), room: room, sender: inviter) }
        let key = "https://\(serverName)/_matrix/identity/v2/pubkey/isvalid"
        let content: JSONValue = [
            "display_name": .string(invitation.displayName), "key_validity_url": .string(key), "public_key": .string(StandInState.publicKey),
            "public_keys": [["public_key": .string(StandInState.publicKey), "key_validity_url": .string(key)]],
        ]
        let escaped = room.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room
        return await direct("PUT", "/_matrix/client/v3/rooms/\(escaped)/state/m.room.third_party_invite/\(invitation.token)", content).status
    }

    /// `POST /account/3pid/bind`: binds a validated session's address to the token's user.
    private func bind(_ body: JSONView) -> StandInAnswer {
        guard (try? body.decode(String.self, at: "id_server")) == serverName, let token = try? body.decode(String.self, at: "id_access_token"),
            let sid = try? body.decode(String.self, at: "sid"), let secret = try? body.decode(String.self, at: "client_secret")
        else {
            return .error(400, "M_MISSING_PARAM")
        }
        let bound = state.withLock { $0.bind(sid: sid, secret: secret, token: token) }
        return bound ? StandInAnswer(200, [:]) : .error(400, "M_SESSION_NOT_VALIDATED")
    }

    /// `POST /account/3pid/unbind`: removes the binding.
    private func unbind(_ body: JSONView) -> StandInAnswer {
        guard let medium = try? body.decode(String.self, at: "medium"), let address = try? body.decode(String.self, at: "address") else {
            return .error(400, "M_MISSING_PARAM")
        }
        let removed = state.withLock { $0.bindings.removeValue(forKey: StandInAddress(medium: medium, address: address)) != nil }
        return StandInAnswer(200, ["id_server_unbind_result": .string(removed ? "success" : "no-support")])
    }

    // MARK: Plumbing

    /// The JSON body of `request`, if it has one.
    private static func body(of request: TransportRequest) -> JSONView? {
        guard case .bytes(let bytes) = request.body else {
            return nil
        }
        return try? JSONDocument.parse(bytes).root
    }

    /// Reports `answer` to `observer` as a transport reports a response.
    private static func deliver(_ answer: StandInAnswer, to observer: any TransportObserver) {
        let bytes = answer.body.encoded()
        observer.transportReceivedHead()
        observer.transportReceived(byteCount: bytes.count)
        observer.transportFinished(
            .response(
                TransportResponse(
                    status: answer.status, headers: ResponseHeaders(fields: [ResponseHeaders.Field(name: "Content-Type", value: "application/json")]),
                    body: .memory(bytes))))
    }
}

/// An email address or phone number at the stand-in.
struct StandInAddress: Sendable, Hashable {
    /// `email` or `msisdn`.
    let medium: String
    /// The address.
    let address: String
}

/// One terms policy of the stand-in, in English.
struct StandInPolicy: Sendable, Hashable {
    /// The policy's ID.
    let id: String
    /// Its version.
    let version: String
    /// Its name.
    let name: String
    /// Its URL.
    let url: String
}

/// An invitation the stand-in stored.
struct StandInInvitation: Sendable, Equatable {
    /// The invited address.
    let address: StandInAddress
    /// The room.
    let room: String
    /// The inviter.
    let sender: String
    /// The event's state key.
    let token: String
    /// The redacted address shown in the room.
    let displayName: String
}

/// The stand-in's state.
private struct StandInState: Sendable {
    /// The pepper of every lookup.
    static let pepper = "standinpepper"
    /// The invitation signing key's public half (never checked by the tests).
    static let publicKey = "c3RhbmRpbnB1YmxpY2tleQ"
    /// The terms.
    let policies: [StandInPolicy]
    /// The paths received.
    var log: [String] = []
    /// The tokens issued, to their users.
    var tokens: [String: String] = [:]
    /// The accepted policy URLs, by user.
    var accepted: [String: Set<String>] = [:]
    /// The bound addresses.
    var bindings: [StandInAddress: String] = [:]
    /// The validation sessions by sid.
    var sessions: [String: (address: StandInAddress, secret: String, validated: Bool)] = [:]
    /// The stored invitations.
    var invitations: [StandInInvitation] = []
    /// The next serial.
    var serial = 0
    /// The routes whose next request is held.
    var holdingNext: Set<String> = []
    /// The held requests.
    var held: [CheckedContinuation<Void, Never>] = []

    /// The `policies` member of `GET /terms`.
    var termsDocument: JSONObject {
        JSONObject(
            members: policies.map { policy in
                JSONObject.Member(
                    key: JSONKey(policy.id), value: ["version": .string(policy.version), "en": ["name": .string(policy.name), "url": .string(policy.url)]])
            })
    }

    /// Whether `user` accepted every policy.
    func signed(_ user: String) -> Bool {
        Set(policies.map(\.url)).isSubset(of: accepted[user] ?? [])
    }

    /// Issues a token to `user`.
    mutating func register(_ user: String) -> String {
        serial += 1
        let token = "standin-token-\(serial)"
        tokens[token] = user
        return token
    }

    /// Opens a validation session of `address`.
    mutating func open(_ address: StandInAddress, secret: String) -> String {
        serial += 1
        let sid = "standin-sid-\(serial)"
        sessions[sid] = (address, secret, false)
        return sid
    }

    /// Submits `code` for `sid`.
    mutating func submit(sid: String, code: String) -> Bool {
        guard var session = sessions[sid], code == IdentityServerStandIn.code else {
            return false
        }
        session.validated = true
        sessions[sid] = session
        return true
    }

    /// Binds a validated session to the user of `token`.
    mutating func bind(sid: String, secret: String, token: String) -> Bool {
        guard let session = sessions[sid], session.secret == secret, session.validated, let user = tokens[token] else {
            return false
        }
        bindings[session.address] = user
        return true
    }

    /// Stores an invitation of `address` to `room` by `sender`.
    mutating func storeInvite(_ address: StandInAddress, room: String, sender: String) -> StandInInvitation {
        serial += 1
        let local = address.address.split(separator: "@").first.map(String.init) ?? address.address
        let invitation = StandInInvitation(
            address: address, room: room, sender: sender, token: "standininvite\(serial)", displayName: "\(local.prefix(2))...@...")
        invitations.append(invitation)
        return invitation
    }
}

/// One answer of the stand-in.
private struct StandInAnswer: Sendable {
    /// The status.
    let status: Int
    /// The JSON body.
    let body: JSONValue

    /// An answer of `status` with `body`.
    init(_ status: Int, _ body: JSONValue) {
        self.status = status
        self.body = body
    }

    /// A Matrix error answer.
    static func error(_ status: Int, _ code: String) -> StandInAnswer {
        StandInAnswer(status, ["errcode": .string(code), "error": .string(code)])
    }
}

/// Cancels a stand-in answer.
private struct StandInHandle: TransportHandle {
    /// The answering task.
    let task: Task<Void, Never>?

    /// Cancels it.
    func cancel() {
        task?.cancel()
    }
}
