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
    /// The transfer the request moves, if it is one.
    let transfer: TransferTarget?
    /// Headers the request sends besides `Content-Type` and `Authorization`: a download's range and encoding
    /// headers.
    let extraHeaders: [RequestHeader]
    /// How the request may go when the account's token is a guest's (ES 1.2.7, 1.3.7).
    let guestAdmission: GuestAdmission

    /// A request for `endpoint`.
    init<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions, negativeKey: NegativeCacheKey?) {
        self.scope = scope
        operation = E.operation
        method = E.method
        auth = E.auth
        effect = E.effect
        rateClass = E.rateClass
        profile = endpoint.timeout
        family = EndpointFamily.of(endpoint)
        let query = endpoint.query
        switch endpoint.location {
        case .path(let path): target = .homeserver(path: path.encoded, query: query)
        case .absolute(let url): target = .absolute(url: url.text, query: query)
        }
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
        self.transfer = transfer
        extraHeaders = headers
        guestAdmission = GuestAdmission.of(operation: operation, auth: auth, effect: .read, profileField: nil)
    }

    /// A copy that reports progress as `transfer` (uploads).
    func reporting(_ transfer: TransferTarget) -> PreparedRequest {
        PreparedRequest(copying: self, transfer: transfer)
    }

    /// The absolute URL on `homeserver`.
    func url(on homeserver: HomeserverURL) throws(RequestBuildError) -> URL {
        let text =
            switch target {
            case .homeserver(let path, let query): homeserver.baseText + path + Self.queryText(query)
            case .absolute(let url, let query): url + Self.queryText(query)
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
