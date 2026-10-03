package import FabricCore
package import FabricJSON

/// Get all profile information for a user.
///
/// `GET /_matrix/client/v3/profile/{userId}`
package struct GetUserProfile: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetUserProfileResponse
    /// The operation.
    package static let operation = OperationID.getUserProfile
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.optionalToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/profile/{userId}"

    /// The user whose profile information to get.
    package let userId: UserId

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId
    ) {
        self.userId = userId
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("profile"), .parameter(userId.rawValue)])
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

/// A JSON object defined by the specification (GetUserProfileResponse).
package struct GetUserProfileResponse: JSONCodable, Equatable {
    /// The user's avatar URL if they have set one, otherwise not present.
    package let avatarUrl: MxcUri?

    /// The user's display name if they have set one, otherwise not present.
    package let displayname: String?

    /// The user's time zone.
    package let mTz: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        avatarUrl: MxcUri? = nil,
        displayname: String? = nil,
        mTz: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.avatarUrl = avatarUrl
        self.displayname = displayname
        self.mTz = mTz
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        avatarUrl = try json.decodeOptional(MxcUri.self, at: "avatar_url")
        displayname = try json.decodeOptional(String.self, at: "displayname")
        mTz = try json.decodeOptional(String.self, at: "m.tz")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                avatarUrl.map { JSONObject.Member(key: "avatar_url", value: $0.jsonValue()) },
                displayname.map { JSONObject.Member(key: "displayname", value: $0.jsonValue()) },
                mTz.map { JSONObject.Member(key: "m.tz", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["avatar_url", "displayname", "m.tz"]
}
