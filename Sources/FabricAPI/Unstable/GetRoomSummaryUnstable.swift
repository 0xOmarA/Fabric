package import FabricCore
package import FabricJSON

/// The room summary at MSC3266's unstable path, for servers that list `im.nheko.summary` in `unstable_features` but do
/// not advertise v1.15, where `GET /_matrix/client/v1/room_summary/{roomIdOrAlias}` (`GetRoomSummary`) was added.
///
/// `GET /_matrix/client/unstable/im.nheko.summary/summary/{roomIdOrAlias}`
///
/// The path is MSC3266's current unstable one (its "Unstable prefix" section; the older
/// `.../im.nheko.summary/rooms/{roomIdOrAlias}/summary` is called a mistake there and is not used), and tuwunel serves it.
/// It takes the stable endpoint's `via` and answers the stable response; MSC3266 notes that some implementations
/// still prefix the newer members (`im.nheko.summary.room_version`, `im.nheko.summary.encryption`), which the response
/// keeps in its extensions. Hand-written beside the generated endpoints, which hold only the specification's
/// operations; it shares `getRoomSummary`'s operation, pool and authentication.
package struct GetRoomSummaryUnstable: SpecEndpoint, ReadEndpoint, Equatable {
    /// The stable endpoint's response.
    package typealias Response = GetRoomSummaryResponse
    /// The stable endpoint's operation.
    package static let operation = OperationID.getRoomSummary
    /// `GET`.
    package static let method = HTTPMethod.get
    /// As the stable endpoint: a token when the account has one.
    package static let auth = GetRoomSummary.auth
    /// A read.
    package static let effect = EffectClass.read
    /// The stable endpoint's pool.
    package static let rateClass = GetRoomSummary.rateClass
    /// `/_matrix/client/unstable`.
    package static let base = APIBase.clientUnstable
    /// The path under the unstable prefix.
    package static let pathTemplate = "/im.nheko.summary/summary/{roomIdOrAlias}"

    /// The room identifier or alias to summarise.
    package let roomIdOrAlias: RoomOrAlias
    /// The servers to ask when the user's homeserver cannot summarise the room.
    package let via: [ServerName]?

    /// The request for `roomIdOrAlias`, routed through `via`.
    package init(roomIdOrAlias: RoomOrAlias, via: [ServerName]? = nil) {
        self.roomIdOrAlias = roomIdOrAlias
        self.via = via
    }

    /// `/im.nheko.summary/summary/{roomIdOrAlias}`, the identifier percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("im.nheko.summary"), .literal("summary"), .parameter(roomIdOrAlias.rawValue)])
    }

    /// One `via` item per server, as the stable endpoint sends them.
    package var query: [QueryItem] {
        (via ?? []).map { QueryItem(name: "via", value: $0.rawValue) }
    }

    /// No body.
    package var body: RequestBody {
        .none
    }

    /// Standard deadlines.
    package var timeout: TimeoutProfile {
        .standard
    }

    /// Decodes the stable response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// Which room summary request a server serves (DESIGN 3.15's summary gate, CR-W14-26; owner decision 15: a request is
/// sent only where the server says it serves it).
package enum RoomSummaryRoute: Sendable, Hashable {
    /// `GetRoomSummary`: the server advertises v1.15 or later.
    case stable
    /// `GetRoomSummaryUnstable`: the server advertises no v1.15 but lists `im.nheko.summary` in `unstable_features`.
    case unstable
    /// Neither: no summary is asked for, and the preview takes its no-summary path.
    case notServed

    /// The first version whose servers serve `GetRoomSummary`.
    package static let stableVersion = MatrixVersion(major: 1, minor: 15)
    /// The `unstable_features` name of MSC3266.
    package static let unstableFeature: JSONKey = "im.nheko.summary"

    /// The route of a server advertising `versions`.
    package init(_ versions: SupportedVersions) {
        if versions.advertises(atLeast: Self.stableVersion) {
            self = .stable
        } else if versions.unstableFeatures?.entries[Self.unstableFeature] == true {
            self = .unstable
        } else {
            self = .notServed
        }
    }
}
