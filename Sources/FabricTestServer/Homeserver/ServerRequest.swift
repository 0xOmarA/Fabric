package import FabricAPI
package import FabricCore
package import FabricJSON

/// One request as `MemoryHomeserver` receives it: what a homeserver reads off the wire, whichever way the request came
/// in (`RequestSender` calls of a component under test, or FabricNet's real request code over the HTTP transport
/// adapter), so scripts, routes and the request log never depend on how the client was composed.
package struct ServerRequest: Sendable, Equatable {
    /// The HTTP method.
    package let method: HTTPMethod
    /// The request-target path without its query, percent-encoded as it goes on the wire
    /// (`/_matrix/client/v3/rooms/%21room%3Aexample.org/send/m.room.message/1`), or the whole URL text of an absolute
    /// endpoint (OAuth).
    package let path: String
    /// The query items in request order, with their values unencoded.
    package let query: [QueryItem]
    /// The body.
    package let body: ServerRequestBody
    /// Who sent it.
    package let caller: ServerCaller

    /// A request to `path`.
    package init(
        _ method: HTTPMethod, _ path: String, query: [QueryItem] = [], body: ServerRequestBody = .empty,
        caller: ServerCaller = .anonymous
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.caller = caller
    }

    /// The request an endpoint renders, as the coordinator would send it for `scope`.
    package init<E: Endpoint>(_ endpoint: E, scope: RequestScope) {
        let path: String =
            switch endpoint.location {
            case .path(let path): path.encoded
            case .absolute(let url): url.text
            }
        self.init(
            E.method, path, query: endpoint.query, body: ServerRequestBody(endpoint.body),
            caller: ServerCaller(scope))
    }

    /// The value of the last query item named `name`; absent when the request has none.
    package func queryValue(_ name: String) -> String? {
        query.last { $0.name == name }?.value
    }
}

/// A request body as the server reads it.
package enum ServerRequestBody: Sendable, Hashable {
    /// No body.
    case empty
    /// Bytes: a JSON or form body, encoded once by the client.
    case bytes([UInt8])
    /// A staged upload file, which the server does not read: routes match uploads by path and caller.
    case file(StagedFile)

    /// The body of an endpoint's request.
    init(_ body: RequestBody) {
        switch body {
        case .none: self = .empty
        case .json(let json): self = .bytes(json.bytes)
        case .form(let form): self = .bytes(form.bytes)
        case .file(let staged): self = .file(staged)
        }
    }

    /// The body parsed as JSON: `notJSON` for an empty body, a file, or bytes that do not parse, so a route that needs
    /// a JSON body says why it has none.
    package var json: ServerJSONBody {
        switch self {
        case .empty, .file:
            return .notJSON
        case .bytes(let bytes):
            do throws(JSONParseError) {
                return .parsed(try JSONDocument.parse(bytes))
            } catch {
                return .notJSON
            }
        }
    }
}

/// A request body read as JSON.
package enum ServerJSONBody: Sendable {
    /// The parsed document.
    case parsed(JSONDocument)
    /// The body is empty, a file, or not JSON.
    case notJSON
}

/// Who sent a request, as far as the server can tell.
package enum ServerCaller: Sendable, Equatable {
    /// No credential: discovery, login, registration.
    case anonymous
    /// A signed-in account of a `RequestSender` caller: the token stays in the client's credential store, so the
    /// server knows the account and not its token.
    case account(AccountKey)
    /// A bearer token on the wire: requests through the HTTP transport adapter, and `RequestScope.provisional`.
    case bearer(AccessToken)

    /// The caller a request scope stands for; an identity server's scope carries no homeserver credential, so a request
    /// in it that reaches this homeserver is anonymous here (the coordinator never routes one to a homeserver).
    init(_ scope: RequestScope) {
        switch scope {
        case .account(let account): self = .account(account)
        case .anonymous, .identityServer: self = .anonymous
        case .provisional(let credential): self = .bearer(credential.token)
        }
    }
}

/// Which requests a script, a route, a shaping rule or a wait applies to: a method, a path pattern and a caller.
package struct RequestPattern: Sendable, Equatable {
    /// The method.
    package let method: HTTPMethod
    /// The path.
    package let path: PathPattern
    /// The caller.
    package let caller: CallerPattern

    /// Requests whose path is exactly `path` (the query is not part of it).
    package init(_ method: HTTPMethod, _ path: String, caller: CallerPattern = .anyCaller) {
        self.method = method
        self.path = .exact(path)
        self.caller = caller
    }

    /// Requests whose path starts with `prefix`: paths ending in an identifier the client makes up (a transaction ID).
    package init(_ method: HTTPMethod, pathPrefix prefix: String, caller: CallerPattern = .anyCaller) {
        self.method = method
        path = .prefix(prefix)
        self.caller = caller
    }

    /// `GET /_matrix/client/v3/sync` of any caller: the long poll.
    package static let sync = RequestPattern(.get, "/_matrix/client/v3/sync")

    /// Whether `request` is one of the requests this match names.
    package func matches(_ request: ServerRequest) -> Bool {
        guard request.method == method else {
            return false
        }
        let pathMatches =
            switch path {
            case .exact(let exact): request.path == exact
            case .prefix(let prefix): request.path.hasPrefix(prefix)
            }
        guard pathMatches else {
            return false
        }
        switch caller {
        case .anyCaller: return true
        case .only(let caller): return request.caller == caller
        }
    }
}

/// How a match compares a request's path.
package enum PathPattern: Sendable, Hashable {
    /// The path is exactly this.
    case exact(String)
    /// The path starts with this.
    case prefix(String)
}

/// Which callers a match accepts.
package enum CallerPattern: Sendable, Equatable {
    /// Every caller.
    case anyCaller
    /// Only this caller.
    case only(ServerCaller)
}
