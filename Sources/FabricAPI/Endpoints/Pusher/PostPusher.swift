package import FabricJSON
package import FabricProtocol

/// Modify a pusher for this user on the homeserver.
///
/// `POST /_matrix/client/v3/pushers/set`
package struct PostPusher: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.postPusher
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/pushers/set"

    /// The JSON request body.
    package let request: PostPusherRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: PostPusherRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("pushers"), .literal("set")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .json(EncodedJSON(request.jsonValue()))
    }

    /// The first-byte and idle deadlines of the request.
    package var timeout: TimeoutProfile {
        .standard
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// Required if kind is not null. A dictionary of information for the pusher implementation itself.
package struct PostPusherRequestData: JSONCodable, Equatable {
    /// Required if kind is http. The URL to use for sending notifications. MUST be an HTTPS URL with a path
    /// of /_matrix/push/v1/notify.
    package let url: String?

    /// The format in which to send notifications to the push gateway if the kind is http. The details about
    /// what fields the homeserver should include are defined in the Push Gateway Specification. If omitted,
    /// the server is expected to populate all of the event-related fields specified in
    /// /_matrix/push/v1/notify.
    package let format: PostPusherRequestDataFormat?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        url: String? = nil,
        format: PostPusherRequestDataFormat? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.url = url
        self.format = format
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        url = try json.decodeOptional(String.self, at: "url")
        format = try json.decodeOptional(PostPusherRequestDataFormat.self, at: "format")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                url.map { JSONObject.Member(key: "url", value: $0.jsonValue()) },
                format.map { JSONObject.Member(key: "format", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["url", "format"]
}

/// A JSON object defined by the specification (PostPusherRequest).
package struct PostPusherRequest: JSONCodable, Equatable {
    /// This is a unique identifier for this pusher. The value you should use for this is the routing or
    /// destination address information for the notification, for example, the APNS token for APNS or the
    /// Registration ID for GCM. If your notification client has no such concept, use any unique identifier.
    /// Max length, 512 bytes.
    package let pushkey: String

    /// The kind of pusher to configure. "http" makes a pusher that sends HTTP pokes. "email" makes a pusher
    /// that emails the user with unread notifications. null deletes the pusher.
    package let kind: String

    /// This is a reverse-DNS style identifier for the application. It is recommended that this end with the
    /// platform, such that different platform versions get different app identifiers. Max length, 64 chars.
    package let appId: String

    /// Required if kind is not null. A string that will allow the user to identify what application owns this
    /// pusher.
    package let appDisplayName: String?

    /// Required if kind is not null. A string that will allow the user to identify what device owns this
    /// pusher.
    package let deviceDisplayName: String?

    /// This string determines which set of device specific rules this pusher executes.
    package let profileTag: String?

    /// Required if kind is not null. The preferred language for receiving notifications (e.g. 'en' or
    /// 'en-US').
    package let lang: String?

    /// Required if kind is not null. A dictionary of information for the pusher implementation itself.
    package let data: PostPusherRequestData?

    /// If true, the homeserver should add another pusher with the given pushkey and App ID in addition to any
    /// others with different user IDs. Otherwise, the homeserver must remove any other pushers with the same
    /// App ID and pushkey for different users. The default is false.
    package let append: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        pushkey: String,
        kind: String,
        appId: String,
        appDisplayName: String? = nil,
        deviceDisplayName: String? = nil,
        profileTag: String? = nil,
        lang: String? = nil,
        data: PostPusherRequestData? = nil,
        append: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.pushkey = pushkey
        self.kind = kind
        self.appId = appId
        self.appDisplayName = appDisplayName
        self.deviceDisplayName = deviceDisplayName
        self.profileTag = profileTag
        self.lang = lang
        self.data = data
        self.append = append
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        pushkey = try json.decode(String.self, at: "pushkey")
        kind = try json.decode(String.self, at: "kind")
        appId = try json.decode(String.self, at: "app_id")
        appDisplayName = try json.decodeOptional(String.self, at: "app_display_name")
        deviceDisplayName = try json.decodeOptional(String.self, at: "device_display_name")
        profileTag = try json.decodeOptional(String.self, at: "profile_tag")
        lang = try json.decodeOptional(String.self, at: "lang")
        data = try json.decodeOptional(PostPusherRequestData.self, at: "data")
        append = try json.decodeOptional(Bool.self, at: "append")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "pushkey", value: pushkey.jsonValue()),
                JSONObject.Member(key: "kind", value: kind.jsonValue()),
                JSONObject.Member(key: "app_id", value: appId.jsonValue()),
                appDisplayName.map { JSONObject.Member(key: "app_display_name", value: $0.jsonValue()) },
                deviceDisplayName.map { JSONObject.Member(key: "device_display_name", value: $0.jsonValue()) },
                profileTag.map { JSONObject.Member(key: "profile_tag", value: $0.jsonValue()) },
                lang.map { JSONObject.Member(key: "lang", value: $0.jsonValue()) },
                data.map { JSONObject.Member(key: "data", value: $0.jsonValue()) },
                append.map { JSONObject.Member(key: "append", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["pushkey", "kind", "app_id", "app_display_name", "device_display_name", "profile_tag", "lang", "data", "append"]
}

/// The format in which to send notifications to the push gateway if the kind is http. The details about what
/// fields the homeserver should include are defined in the Push Gateway Specification. If omitted, the server
/// is expected to populate all of the event-related fields specified in /_matrix/push/v1/notify.
package enum PostPusherRequestDataFormat: OpenStringEnum {
    /// `event_id_only`.
    case eventIdOnly
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [PostPusherRequestDataFormat] { [.eventIdOnly] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .eventIdOnly: "event_id_only"
        case .unknown(let value): value
        }
    }
}
