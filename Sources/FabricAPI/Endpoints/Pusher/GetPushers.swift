package import FabricJSON

/// Gets the current pushers for the authenticated user
///
/// `GET /_matrix/client/v3/pushers`
package struct GetPushers: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetPushersResponse
    /// The operation.
    package static let operation = OperationID.getPushers
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/pushers"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("pushers")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .none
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

/// A dictionary of information for the pusher implementation itself.
package struct GetPushersResponsePushersData: JSONCodable, Equatable {
    /// Required if kind is http. The URL to use to send notifications to.
    package let url: String?

    /// The format to use when sending notifications to the Push Gateway.
    package let format: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        url: String? = nil,
        format: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.url = url
        self.format = format
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        url = try json.decodeOptional(String.self, at: "url")
        format = try json.decodeOptional(String.self, at: "format")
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

/// A JSON object defined by the specification (GetPushersResponsePushers).
package struct GetPushersResponsePushers: JSONCodable, Equatable {
    /// This is a unique identifier for this pusher. See /set for more detail. Max length, 512 bytes.
    package let pushkey: String

    /// The kind of pusher. "http" is a pusher that sends HTTP pokes.
    package let kind: String

    /// This is a reverse-DNS style identifier for the application. Max length, 64 chars.
    package let appId: String

    /// A string that will allow the user to identify what application owns this pusher.
    package let appDisplayName: String

    /// A string that will allow the user to identify what device owns this pusher.
    package let deviceDisplayName: String

    /// This string determines which set of device specific rules this pusher executes.
    package let profileTag: String?

    /// The preferred language for receiving notifications (e.g. 'en' or 'en-US')
    package let lang: String

    /// A dictionary of information for the pusher implementation itself.
    package let data: GetPushersResponsePushersData

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        pushkey: String,
        kind: String,
        appId: String,
        appDisplayName: String,
        deviceDisplayName: String,
        profileTag: String? = nil,
        lang: String,
        data: GetPushersResponsePushersData,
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
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        pushkey = try json.decode(String.self, at: "pushkey")
        kind = try json.decode(String.self, at: "kind")
        appId = try json.decode(String.self, at: "app_id")
        appDisplayName = try json.decode(String.self, at: "app_display_name")
        deviceDisplayName = try json.decode(String.self, at: "device_display_name")
        profileTag = try json.decodeOptional(String.self, at: "profile_tag")
        lang = try json.decode(String.self, at: "lang")
        data = try json.decode(GetPushersResponsePushersData.self, at: "data")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "pushkey", value: pushkey.jsonValue()),
                JSONObject.Member(key: "kind", value: kind.jsonValue()),
                JSONObject.Member(key: "app_id", value: appId.jsonValue()),
                JSONObject.Member(key: "app_display_name", value: appDisplayName.jsonValue()),
                JSONObject.Member(key: "device_display_name", value: deviceDisplayName.jsonValue()),
                profileTag.map { JSONObject.Member(key: "profile_tag", value: $0.jsonValue()) },
                JSONObject.Member(key: "lang", value: lang.jsonValue()),
                JSONObject.Member(key: "data", value: data.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["pushkey", "kind", "app_id", "app_display_name", "device_display_name", "profile_tag", "lang", "data"]
}

/// A JSON object defined by the specification (GetPushersResponse).
package struct GetPushersResponse: JSONCodable, Equatable {
    /// An array containing the current pushers for the user
    package let pushers: [GetPushersResponsePushers]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        pushers: [GetPushersResponsePushers]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.pushers = pushers
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        pushers = try json.decodeOptional([GetPushersResponsePushers].self, at: "pushers")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                pushers.map { JSONObject.Member(key: "pushers", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["pushers"]
}
