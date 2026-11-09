internal import FabricAPI
package import FabricCore
internal import FabricJSON
internal import Foundation
internal import Synchronization

/// How a design world lets people sign in (DESIGN.md 5.2 row 21): the password every world offers, or, for a row-21
/// scene, single sign-on with its identity providers or OAuth 2.0 with the world as its own authorisation server. Each is
/// answered as the spec describes it; tuwunel serves neither single sign-on without a configured provider nor an OAuth
/// server, so `designCorpusScriptsMatchTuwunel` compares the login flows with the tenant's where it answers and checks
/// these answers against the spec's schemas in `.tools/matrix-spec` (CR-W14-61).
package enum DesignSignInMethod: Sendable, Equatable {
    /// `m.login.password` and `m.login.token`, as tuwunel lists them.
    case password
    /// `m.login.sso` with these identity providers, beside the password.
    case singleSignOn([DesignIdentityProvider])
    /// OAuth 2.0: `GET /auth_metadata` describes the world's own authorisation server, and the legacy flows still list
    /// the password.
    case oauth
}

/// One identity provider of a world's single sign-on, as `GET /login` lists it.
package struct DesignIdentityProvider: Sendable, Equatable {
    /// The provider's ID.
    package let id: String
    /// Its name.
    package let name: String
    /// The brand the spec names (`github`, `gitlab`, …).
    package let brand: String
    /// Its picture, an `mxc://` URI of the world's media.
    package let icon: String

    /// A provider from its parts.
    package init(id: String, name: String, brand: String, icon: String) {
        self.id = id
        self.name = name
        self.brand = brand
        self.icon = icon
    }

    /// The `identity_providers` entry.
    var json: JSONValue {
        ["id": .string(id), "name": .string(name), "brand": .string(brand), "icon": .string(icon)]
    }
}

/// The sign-in a design world offers and what it issued: the method, the login tokens single sign-on's browser hands
/// back, and the authorisation codes and clients of its OAuth server. Kept behind its own lock, taken after the
/// server's, and never calling the server.
final class DesignSignIn: Sendable {
    /// The server name the OAuth server's URLs carry.
    private let serverName: String
    /// What the world offers and issued.
    private let state = Mutex(SignInBook())

    /// How long an issued OAuth access token lives, in seconds.
    static let tokenLifetime = 3_600

    /// The book of `serverName`'s world, offering the password.
    init(serverName: String) {
        self.serverName = serverName
    }

    /// Puts a copy of this book (the method offered, the counter and what was issued and not used) into `other`, a
    /// fork's book.
    func copy(into other: DesignSignIn) {
        let book = state.withLock { $0 }
        other.state.withLock { $0 = book }
    }

    /// Offers `method` from now on.
    func offer(_ method: DesignSignInMethod) {
        state.withLock { $0.method = method }
    }

    /// The method offered now.
    var method: DesignSignInMethod {
        state.withLock { $0.method }
    }

    /// The `GET /login` answer: the password and token flows, and single sign-on's with its providers when offered.
    var loginFlows: JSONValue {
        var flows: [JSONValue] = [["type": "m.login.password"], ["type": "m.login.token", "get_login_token": true], ["type": "m.login.application_service"]]
        if case .singleSignOn(let providers) = method {
            flows.append(["type": "m.login.sso", "identity_providers": .array(providers.map(\.json))])
        }
        return ["flows": .array(flows)]
    }

    /// The base URL of the world's OAuth server.
    private var issuer: String { "https://\(serverName)/" }

    /// The `GET /auth_metadata` answer while OAuth is offered (the spec's required members, with the values Fabric's
    /// code grant reads); nil otherwise, which the world answers as tuwunel does.
    var authMetadata: JSONValue? {
        guard method == .oauth else {
            return nil
        }
        return [
            "issuer": .string(issuer), "authorization_endpoint": .string(issuer + "oauth/authorize"), "token_endpoint": .string(issuer + "oauth/token"),
            "revocation_endpoint": .string(issuer + "oauth/revoke"), "registration_endpoint": .string(issuer + "oauth/register"),
            "response_types_supported": ["code"], "grant_types_supported": ["authorization_code", "refresh_token"],
            "response_modes_supported": ["query", "fragment"], "code_challenge_methods_supported": ["S256"], "prompt_values_supported": ["create"],
        ]
    }

    /// A login token for `user`, which `POST /login` with `m.login.token` exchanges once (single sign-on's callback).
    func issueLoginToken(for user: UserId) -> String {
        state.withLock { book in
            book.issued += 1
            let token = "design-login-\(book.issued)"
            book.loginTokens[token] = user
            return token
        }
    }

    /// The user `token` was issued for, consumed; nil for a token never issued or already used.
    func redeemLoginToken(_ token: String) -> UserId? {
        state.withLock { $0.loginTokens.removeValue(forKey: token) }
    }

    /// A code for `user` on the device the authorisation request's `scope` names (`urn:matrix:client:device:<ID>`, or
    /// MSC2967's unstable form), which the token endpoint exchanges once; nil when the scope names no device.
    func authorize(_ user: UserId, scope: String) -> String? {
        let prefixes = ["urn:matrix:client:device:", "urn:matrix:org.matrix.msc2967.client:device:"]
        let device = scope.split(separator: " ").lazy.compactMap { item in
            prefixes.first { item.hasPrefix($0) }.flatMap { try? DeviceId(String(item.dropFirst($0.count))) }
        }.first
        guard let device else {
            return nil
        }
        return state.withLock { book in
            book.issued += 1
            let code = "design-code-\(book.issued)"
            book.codes[code] = DesignGrant(user: user, device: device, scope: scope)
            return code
        }
    }

    /// `POST /oauth/register`: a new client, `201` with its `client_id` and every metadata value the request registered
    /// (the spec's "Client registration"), or 400 `invalid_client_metadata` for a body that is no JSON object.
    func registerClient(_ request: ServerRequest) -> ServerResponse {
        guard case .parsed(let document) = request.body.json, case .object(let metadata) = (try? document.root.value()) ?? .null else {
            return .json(status: 400, ["error": "invalid_client_metadata"])
        }
        let id = state.withLock { book in
            book.issued += 1
            return "design-client-\(book.issued)"
        }
        let members = metadata.members.filter { $0.key.rawValue != "client_id" } + [JSONObject.Member(key: JSONKey("client_id"), value: .string(id))]
        return .json(status: 201, .object(JSONObject(members: members)))
    }

    /// `POST /oauth/token`: an authorisation code exchanged once for the device it names, or a refresh token for a new
    /// access token of the same device; `signIn` makes or re-tokens the device on the model. Anything else is
    /// `invalid_grant`, as RFC 6749 answers it.
    func token(_ request: ServerRequest, signIn: (DesignGrant, ModelAccount?) -> ModelAccount?) -> ServerResponse {
        let form = Self.form(of: request)
        let invalid = ServerResponse.json(status: 400, ["error": "invalid_grant"])
        let grant: DesignGrant
        let previous: ModelAccount?
        switch form["grant_type"] {
        case "authorization_code":
            guard let code = form["code"], let found = state.withLock({ $0.codes.removeValue(forKey: code) }) else {
                return invalid
            }
            grant = found
            previous = nil
        case "refresh_token":
            guard let refresh = form["refresh_token"], let found = state.withLock({ $0.refreshes.removeValue(forKey: refresh) }) else {
                return invalid
            }
            grant = found.grant
            previous = found.account
        default:
            return invalid
        }
        guard let account = signIn(grant, previous) else {
            return invalid
        }
        let refresh = state.withLock { book in
            book.issued += 1
            let refresh = "design-refresh-\(book.issued)"
            book.refreshes[refresh] = DesignRefresh(grant: grant, account: account)
            return refresh
        }
        return .ok([
            "access_token": .string(account.accessToken.revealForAuthorizationHeader()), "token_type": "Bearer",
            "expires_in": .number(JSONNumber(Self.tokenLifetime)), "refresh_token": .string(refresh), "scope": .string(grant.scope),
        ])
    }

    /// The members of a form-encoded body.
    private static func form(of request: ServerRequest) -> [String: String] {
        guard case .bytes(let bytes) = request.body, let text = String(bytes: bytes, encoding: .utf8) else {
            return [:]
        }
        var members: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).replacing("+", with: " ").removingPercentEncoding ?? String($0) }
            if parts.count == 2 {
                members[parts[0]] = parts[1]
            }
        }
        return members
    }
}

/// One authorisation the world's OAuth server granted: whose, for which device, and the scope asked for.
struct DesignGrant: Sendable {
    /// The user.
    let user: UserId
    /// The device the scope named.
    let device: DeviceId
    /// The scope.
    let scope: String
}

/// A refresh token's grant and the device account it last tokened.
private struct DesignRefresh: Sendable {
    /// The grant.
    let grant: DesignGrant
    /// The device's account as last issued.
    let account: ModelAccount
}

/// What a world's sign-in offers and issued.
private struct SignInBook: Sendable {
    /// The method offered.
    var method = DesignSignInMethod.password
    /// How many tokens, codes and clients were issued, for their names.
    var issued = 0
    /// Single sign-on's unused login tokens, by token.
    var loginTokens: [String: UserId] = [:]
    /// The OAuth server's unused codes, by code.
    var codes: [String: DesignGrant] = [:]
    /// The OAuth server's live refresh tokens, by token.
    var refreshes: [String: DesignRefresh] = [:]
}
