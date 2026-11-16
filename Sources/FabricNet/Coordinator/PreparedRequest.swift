import FabricAPI
import FabricCore
import Foundation

/// Everything the pipeline needs about one request, taken from its endpoint (or media download) once, so
/// the admission, exchange and recording steps are not generic.
struct PreparedRequest: Sendable {
    /// Whose credentials and base URL.
    let scope: RequestScope
    /// The operation, which keys rate-limit pauses and appears in every log line.
    let operation: OperationID
    /// The HTTP method.
    let method: HTTPMethod
    /// How the request authenticates.
    let auth: AuthRequirement
    /// What repeating it does.
    let effect: EffectClass
    /// Its concurrency pool.
    let rateClass: RateClass
    /// Its deadlines.
    let profile: TimeoutProfile
    /// Which error grammar it speaks.
    let family: EndpointFamily
    /// Whether it goes to the homeserver (connectivity is tracked) or an absolute OAuth address.
    let target: RequestTarget
    /// The body.
    let body: TransportBody
    /// The `Content-Type` header, when the body has one.
    let contentType: ContentType
    /// The caller's options.
    let options: SendOptions
    /// The negative-cache key, for reads that asked for one.
    let negativeKey: NegativeCacheKey?
    /// Whether the request may join an identical one in flight.
    let sharing: RequestSharing
    /// Whether a token refresh must wait for a stable path (ES 1.3.7).
    let pathRule: PathRule
    /// Where the body of the answer goes.
    let destination: DestinationRule
    /// The most its answer may hold and the longest it may take (`ResponseBounds`).
    let bound: ResponseBound
    /// The transfer the request moves, if it is one.
    let transfer: TransferTarget?
    /// Headers the request sends besides `Content-Type` and `Authorization`: a download's range and encoding
    /// headers.
    let extraHeaders: [RequestHeader]
    /// How the request may go when the account's token is a guest's (ES 1.2.7, 1.3.7).
    let guestAdmission: GuestAdmission

    /// A request for `endpoint`; `.localFault(.misroutedRequest)` when the endpoint and the scope name different hosts
    /// (an identity endpoint outside an identity server's scope or another endpoint inside one, ES 1.2.8), before
    /// anything is sent.
    init<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions, negativeKey: NegativeCacheKey?) throws(NetworkFailure) {
        self.scope = scope
        operation = E.operation
        method = E.method
        auth = E.auth
        effect = E.effect
        rateClass = E.rateClass
        profile = endpoint.timeout
        family = EndpointFamily.of(endpoint)
        let query = endpoint.query
        target = try Self.target(of: endpoint.location, query: query, auth: E.auth, scope: scope)
        body = Self.transportBody(endpoint.body)
        contentType = endpoint.body.contentType
        self.options = options
        self.negativeKey = negativeKey
        switch (E.effect, endpoint.body) {
        case (.read, .none), (.read, .json), (.read, .form):
            sharing = .singleFlight(
                SingleFlightKey(scope: scope, operation: E.operation, path: target.path, query: query, body: Self.bytes(of: body)))
        case (.read, .file), (.idempotentWrite, _), (.nonIdempotentWrite, _):
            sharing = .exclusive
        }
        switch (E.operation, family) {
        case (.refresh, _), (_, .oauthToken(.refresh)): pathRule = .requireStablePath
        default: pathRule = .anyPath
        }
        destination = E.rateClass == .sync ? .spillSync : .memory
        bound = ResponseBounds.bound(
            profile: endpoint.timeout, destination: destination, download: nil, sent: Self.sentBytes(of: body), effect: E.effect,
            caller: options.answerLimit)
        transfer = nil
        extraHeaders = []
        guestAdmission = GuestAdmission.of(endpoint)
    }

    /// A download whose body is written as `plan` says, sending `headers`, reporting progress as `transfer`.
    init(download: DownloadRequest, body plan: FileBodyPlan, headers: [RequestHeader], transfer: TransferTarget) {
        scope = download.scope
        operation = download.download.operation
        method = .get
        auth = download.download.auth
        effect = .read
        rateClass = .mediaDownload
        profile = .transfer
        family = .matrix
        target = .homeserver(path: download.download.path.encoded, query: download.download.query)
        body = .none
        contentType = .absent
        options = download.options
        negativeKey = nil
        sharing = .exclusive
        pathRule = .anyPath
        destination = .file(plan)
        bound = ResponseBounds.bound(profile: .transfer, destination: destination, download: download.limit, caller: download.options.answerLimit)
        self.transfer = transfer
        extraHeaders = headers
        guestAdmission = GuestAdmission.of(operation: operation, auth: auth, effect: .read, profileField: nil)
    }

    /// The bytes `body` sends, which an exchange's total bound gives time for (`ResponseBounds`).
    private static func sentBytes(of body: TransportBody) -> Int {
        switch body {
        case .none: 0
        case .bytes(let bytes): bytes.count
        case .file(let file): Int(clamping: file.byteCount)
        }
    }

    /// Where a request at `location` goes in `scope`: an identity family path goes to the identity server of an
    /// `identityServer` scope as an absolute address (so it never counts as an answer of the homeserver), every other
    /// location stays where it was; any other pairing, or an identity endpoint that asks for a homeserver token, is
    /// misrouted.
    private static func target(of location: EndpointLocation, query: [QueryItem], auth: AuthRequirement, scope: RequestScope)
        throws(NetworkFailure) -> RequestTarget
    {
        switch (location, scope) {
        case (.path(let path), .identityServer(let identity)) where path.base.isIdentityService:
            switch auth {
            case .none, .identityToken: return .absolute(url: identity.server.baseText + path.encoded, query: query)
            case .optionalToken, .accessToken: throw .localFault(.misroutedRequest)
            }
        case (.path, .identityServer), (.absolute, .identityServer):
            throw .localFault(.misroutedRequest)
        case (.path(let path), .account), (.path(let path), .anonymous), (.path(let path), .provisional):
            guard !path.base.isIdentityService else {
                throw .localFault(.misroutedRequest)
            }
            return .homeserver(path: path.encoded, query: query)
        case (.absolute(let url), .account), (.absolute(let url), .anonymous), (.absolute(let url), .provisional):
            return .absolute(url: url.text, query: query)
        }
    }

    /// A copy that reports progress as `transfer` (uploads).
    func reporting(_ transfer: TransferTarget) -> PreparedRequest {
        PreparedRequest(copying: self, transfer: transfer)
    }

    /// The absolute URL at `origin`: a homeserver path under the homeserver's base URL, an absolute target as it is. A
    /// homeserver path without a homeserver cannot be built (`PreparedRequest.init` never makes one).
    func url(on origin: RequestOrigin) throws(RequestBuildError) -> URL {
        let text: String
        switch (target, origin) {
        case (.homeserver(let path, let query), .homeserver(let homeserver)): text = homeserver.baseText + path + Self.queryText(query)
        case (.homeserver, .identityServer): throw .invalidURL
        case (.absolute(let url, let query), _): text = url + Self.queryText(query)
        }
        guard let url = URL(string: text) else {
            throw .invalidURL
        }
        return url
    }

    /// The bytes the body sends, for single-flight keys and the request log.
    var bodyByteCount: Int64 {
        switch body {
        case .none: 0
        case .bytes(let bytes): Int64(bytes.count)
        case .file(let file): Int64(clamping: file.byteCount)
        }
    }

    /// The session that carries the request.
    var session: SessionKind {
        switch rateClass {
        case .mediaDownload, .mediaUpload: .transfer
        case .sync, .send, .pagination, .fetch, .keys, .maintenance, .authentication: .api
        }
    }

    /// `?a=b&c=d`, or nothing without items.
    private static func queryText(_ query: [QueryItem]) -> String {
        query.isEmpty ? "" : "?" + query.map(\.encoded).joined(separator: "&")
    }

    /// The transport form of a body.
    private static func transportBody(_ body: RequestBody) -> TransportBody {
        switch body {
        case .none: .none
        case .json(let json): .bytes(json.bytes)
        case .form(let form): .bytes(form.bytes)
        case .file(let file): .file(file)
        }
    }

    /// The in-memory bytes of a body (empty for none and files).
    private static func bytes(of body: TransportBody) -> [UInt8] {
        switch body {
        case .bytes(let bytes): bytes
        case .none, .file: []
        }
    }

    /// A field-by-field copy with another transfer target.
    private init(copying other: PreparedRequest, transfer: TransferTarget) {
        scope = other.scope
        operation = other.operation
        method = other.method
        auth = other.auth
        effect = other.effect
        rateClass = other.rateClass
        profile = other.profile
        family = other.family
        target = other.target
        body = other.body
        contentType = other.contentType
        options = other.options
        negativeKey = other.negativeKey
        sharing = other.sharing
        pathRule = other.pathRule
        destination = other.destination
        bound = other.bound
        self.transfer = transfer
        extraHeaders = other.extraHeaders
        guestAdmission = other.guestAdmission
    }
}

/// Where a request goes.
enum RequestTarget: Sendable {
    /// A path under the scope's homeserver.
    case homeserver(path: String, query: [QueryItem])
    /// An absolute address (OAuth endpoints of the issuer).
    case absolute(url: String, query: [QueryItem])

    /// The path or URL text without the query.
    var path: String {
        switch self {
        case .homeserver(let path, _): path
        case .absolute(let url, _): url
        }
    }
}

/// Whether a read may share an identical exchange in flight.
enum RequestSharing: Sendable {
    /// Joined callers share one exchange (reads only).
    case singleFlight(SingleFlightKey)
    /// Every call is its own exchange (side effects, transfers).
    case exclusive
}

/// Whether a request waits for a path satisfied for 5 s.
enum PathRule: Sendable, Equatable {
    /// Token refreshes (`refresh`, the OAuth refresh grant): never sent into a network still associating.
    case requireStablePath
    /// Everything else.
    case anyPath
}

/// Where an answer's body goes.
enum DestinationRule: Sendable, Equatable {
    /// Memory.
    case memory
    /// `/sync` bodies spill above 4 MiB when the coordinator has an account root.
    case spillSync
    /// A download's file.
    case file(FileBodyPlan)
}
