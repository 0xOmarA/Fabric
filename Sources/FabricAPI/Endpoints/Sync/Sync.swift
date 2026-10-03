package import FabricCore
package import FabricProtocol

/// Synchronise the client's state and receive new messages.
///
/// `GET /_matrix/client/v3/sync`
package struct Sync: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = RawResponseBody
    /// The operation.
    package static let operation = OperationID.sync
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.sync
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/sync"

    /// The ID of a filter created using the filter API or a filter JSON object encoded as a string. The
    /// server will detect whether it is an ID or a JSON object by whether the first character is a "{" open
    /// brace. Passing the JSON inline is best suited to one off requests.
    package let filter: String?

    /// A point in time to continue a sync from. This should be the next_batch token returned by an earlier
    /// call to this endpoint.
    package let since: SyncToken?

    /// Controls whether to include the full state for all rooms the user is a member of.
    package let fullState: Bool?

    /// Controls whether the client is automatically marked as online by polling this API. If this parameter
    /// is omitted then the client is automatically marked as online when it uses this API. Otherwise if the
    /// parameter is set to "offline" then the client is not marked as being online when it uses this API.
    package let setPresence: SyncSetPresence?

    /// The maximum time to wait, in milliseconds, before returning this request. If no events (or other data)
    /// become available before this time elapses, the server will return a response with empty fields.
    package let serverTimeout: Duration?

    /// Controls whether to receive state changes between the previous sync and the **start** of the timeline,
    /// or between the previous sync and the **end** of the timeline.
    package let useStateAfter: Bool?

    /// How long the request may wait for bytes; chosen by the caller.
    package let profile: TimeoutProfile

    /// Creates the request; a missing required parameter does not compile.
    package init(
        filter: String? = nil,
        since: SyncToken? = nil,
        fullState: Bool? = nil,
        setPresence: SyncSetPresence? = nil,
        serverTimeout: Duration? = nil,
        useStateAfter: Bool? = nil,
        profile: TimeoutProfile
    ) {
        self.filter = filter
        self.since = since
        self.fullState = fullState
        self.setPresence = setPresence
        self.serverTimeout = serverTimeout
        self.useStateAfter = useStateAfter
        self.profile = profile
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("sync")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            filter.map { QueryItem(name: "filter", value: $0) },
            since.map { QueryItem(name: "since", value: $0.rawValue) },
            fullState.map { QueryItem(name: "full_state", value: $0 ? "true" : "false") },
            setPresence.map { QueryItem(name: "set_presence", value: $0.wireValue) },
            serverTimeout.map { QueryItem(name: "timeout", value: String($0.wholeMilliseconds)) },
            useStateAfter.map { QueryItem(name: "use_state_after", value: $0 ? "true" : "false") }
        ] as [QueryItem?]).compactMap(\.self)
    }

    /// The request body.
    package var body: RequestBody {
        .none
    }

    /// The first-byte and idle deadlines of the request.
    package var timeout: TimeoutProfile {
        profile
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        RawResponseBody(body: response.body)
    }
}

/// The values of the SyncSetPresence field; other values are kept verbatim.
package enum SyncSetPresence: OpenStringEnum {
    /// `offline`.
    case offline
    /// `online`.
    case online
    /// `unavailable`.
    case unavailable
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [SyncSetPresence] { [.offline, .online, .unavailable] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .offline: "offline"
        case .online: "online"
        case .unavailable: "unavailable"
        case .unknown(let value): value
        }
    }
}
