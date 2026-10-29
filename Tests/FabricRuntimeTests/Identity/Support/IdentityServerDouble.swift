import FabricAPI
import FabricCore
import FabricJSON
import FabricTestTime
import Foundation
import Synchronization

/// A homeserver's OpenID endpoint, its `.well-known`, and identity servers, answering as the specification describes
/// (identity-service-api.md, `openid.yaml`), with every request recorded: its operation, scope, target and body.
///
/// Each identity server keeps the tokens it issued; `GET /account` and every authenticated request accept only those,
/// and answer 401 `M_UNAUTHORIZED` otherwise. A server with policies answers 403 `M_TERMS_NOT_SIGNED` to an authenticated
/// request until a token's user accepted every policy with `POST /terms`. Answers are encoded JSON decoded by each
/// endpoint's own decoder, so the session sees what a coordinator would hand it. Weaker oracle: an in-process stand-in
/// written from the specification; no identity server runs in the harness.
final class IdentityServerDouble: RequestSender {
    /// The servers' state and the log.
    private let state = Mutex(IdentityServerState())
    /// The clock answers are stamped with.
    private let time: ManualTimeSource

    /// Servers answering on `time`'s clock.
    init(time: ManualTimeSource) {
        self.time = time
    }

    /// Every request so far.
    var requests: [IdentityRequestLine] {
        state.withLock { $0.requests }
    }

    /// The requests to `server`, as `METHOD target`.
    func lines(at server: String) -> [String] {
        requests.filter { $0.server == server }.map(\.line)
    }

    /// The requests to the homeserver, as `METHOD target`.
    var homeserverLines: [String] {
        requests.filter { $0.server == IdentityRequestLine.homeserver }.map(\.line)
    }

    /// Makes `server` offer `policies` (`{id: {"version", language: {"name", "url"}}}`).
    func offer(_ policies: String, at server: String) {
        state.withLock { $0.policies[server] = policies }
    }

    /// Records that the user accepted `urls` at `server` earlier.
    func preAccept(_ urls: [String], at server: String) {
        state.withLock { $0.accepted[server, default: []] += urls }
    }

    /// Makes the homeserver's `.well-known` name `server` (nil: no `m.identity_server`).
    func recommend(_ server: String?) {
        state.withLock { $0.recommended = server }
    }

    /// Answers the next requests of `operation` with `failure` instead, `times` times.
    func fail(_ operation: OperationID, with failure: NetworkFailure, times: Int = 1) {
        state.withLock { $0.failures[operation, default: []] += Array(repeating: failure, count: times) }
    }

    /// Makes `server` forget every token it issued, as a server that dropped its sessions does.
    func forgetTokens(at server: String) {
        state.withLock { $0.issued[server] = [] }
    }

    /// The policy URLs the user accepted at `server`, in order.
    func accepted(at server: String) -> [String] {
        state.withLock { $0.accepted[server] ?? [] }
    }

    /// The tokens `server` holds as live.
    func liveTokens(at server: String) -> Set<String> {
        state.withLock { $0.issued[server] ?? [] }
    }

    /// Answers one request.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let answer = state.withLock { state in
            state.answer(E.operation, method: E.method.rawValue, target: endpoint.target, scope: scope, body: Self.text(of: endpoint.body))
        }
        switch answer {
        case .failure(let failure):
            throw failure
        case .success(let json):
            do throws(ResponseDecodingError) {
                let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(json.utf8))))
                return Received(
                    value: value, receivedAt: time.timeSource.continuousNow, serverDate: .unknown(.notReportedByServer),
                    trace: RequestTrace(id: options.trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        }
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// The text of a JSON body.
    private static func text(of body: RequestBody) -> String {
        switch body {
        case .json(let json): String(decoding: json.bytes, as: UTF8.self)
        case .none, .form, .file: ""
        }
    }
}

/// One request as the double saw it.
struct IdentityRequestLine: Sendable, Equatable {
    /// The server: an identity server's base URL text, or `homeserver`.
    let server: String
    /// The operation.
    let operation: OperationID
    /// `METHOD target`.
    let line: String
    /// The credential the request carried at an identity server, `nil` at the homeserver.
    let credential: IdentityCredential?
    /// The JSON body text, empty without one.
    let body: String

    /// The name the homeserver's requests are recorded under.
    static let homeserver = "homeserver"
}

/// The double's state.
private struct IdentityServerState {
    /// Every request so far.
    var requests: [IdentityRequestLine] = []
    /// Live tokens by server.
    var issued: [String: Set<String>] = [:]
    /// Accepted policy URLs by server.
    var accepted: [String: [String]] = [:]
    /// Offered policies by server, as JSON.
    var policies: [String: String] = [:]
    /// What `.well-known` names.
    var recommended: String?
    /// Scripted failures by operation.
    var failures: [OperationID: [NetworkFailure]] = [:]
    /// OpenID tokens handed out.
    var openIdCount = 0
    /// Identity tokens issued.
    var tokenCount = 0

    /// The JSON answer to one request, or its failure.
    mutating func answer(_ operation: OperationID, method: String, target: String, scope: RequestScope, body: String) -> Result<String, NetworkFailure> {
        switch scope {
        case .identityServer(let identity):
            let server = identity.server.baseText
            requests.append(
                IdentityRequestLine(server: server, operation: operation, line: "\(method) \(target)", credential: identity.credential, body: body))
            if var queue = failures[operation], !queue.isEmpty {
                let failure = queue.removeFirst()
                failures[operation] = queue
                return .failure(failure)
            }
            return identityAnswer(operation, server: server, credential: identity.credential, body: body)
        case .account, .anonymous, .provisional:
            requests.append(IdentityRequestLine(server: IdentityRequestLine.homeserver, operation: operation, line: "\(method) \(target)", credential: nil, body: body))
            if var queue = failures[operation], !queue.isEmpty {
                let failure = queue.removeFirst()
                failures[operation] = queue
                return .failure(failure)
            }
            return homeserverAnswer(operation)
        }
    }

    /// The homeserver's answers.
    private mutating func homeserverAnswer(_ operation: OperationID) -> Result<String, NetworkFailure> {
        switch operation {
        case .requestOpenIdToken:
            openIdCount += 1
            return .success(#"{"access_token":"openid-\#(openIdCount)","token_type":"Bearer","matrix_server_name":"fabric.test","expires_in":3600}"#)
        case .getWellknown:
            guard let recommended else {
                return .success(#"{"m.homeserver":{"base_url":"https://matrix.fabric.test"}}"#)
            }
            return .success(#"{"m.homeserver":{"base_url":"https://matrix.fabric.test"},"m.identity_server":{"base_url":"\#(recommended)"}}"#)
        default:
            return .failure(.rejected(.unrecognized, status: 404))
        }
    }

    /// An identity server's answers.
    private mutating func identityAnswer(_ operation: OperationID, server: String, credential: IdentityCredential, body: String)
        -> Result<String, NetworkFailure>
    {
        switch operation {
        case .identityPingV2:
            return .success("{}")
        case .identityGetTerms:
            return .success(#"{"policies":\#(policies[server] ?? "{}")}"#)
        case .identityRegisterAccount:
            tokenCount += 1
            let token = "id-token-\(tokenCount)"
            issued[server, default: []].insert(token)
            return .success(#"{"token":"\#(token)"}"#)
        default:
            break
        }
        guard case .token(let token) = credential, issued[server, default: []].contains(token.revealForAuthorizationHeader()) else {
            return .failure(.authentication(.identityTokenRejected))
        }
        switch operation {
        case .identityLogout:
            issued[server]?.remove(token.revealForAuthorizationHeader())
            return .success("{}")
        case .identityAgreeToTerms:
            let urls = (try? JSONDocument.parse(Array(body.utf8)).root.decode([String].self, at: "user_accepts")) ?? []
            accepted[server, default: []] += urls.filter { !accepted[server, default: []].contains($0) }
            return .success("{}")
        default:
            break
        }
        guard termsAccepted(at: server) else {
            return .failure(.rejected(.termsNotSigned, status: 403))
        }
        switch operation {
        case .identityGetAccount:
            return .success(#"{"user_id":"@me:fabric.test"}"#)
        case .identityGetHashDetails:
            return .success(#"{"lookup_pepper":"matrixrocks","algorithms":["sha256"]}"#)
        default:
            return .failure(.rejected(.unrecognized, status: 404))
        }
    }

    /// Whether every offered policy has a URL the user accepted.
    private func termsAccepted(at server: String) -> Bool {
        guard let text = policies[server], let root = try? JSONDocument.parse(Array(text.utf8)).root, let members = try? root.members() else {
            return true
        }
        let accepted = Set(self.accepted[server] ?? [])
        return members.allSatisfy { policy in
            let urls = ((try? policy.value.members()) ?? []).compactMap { language in try? language.value.decode(String.self, at: "url") }
            return !Set(urls).isDisjoint(with: accepted)
        }
    }
}
