package import FabricCore
package import FabricJSON

/// Gets information about the owner of an access token.
///
/// `GET /_matrix/client/v3/account/whoami`
package struct GetTokenOwner: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetTokenOwnerResponse
    /// The operation.
    package static let operation = OperationID.getTokenOwner
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.authentication
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/account/whoami"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("account"), .literal("whoami")])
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

/// A JSON object defined by the specification (GetTokenOwnerResponse).
package struct GetTokenOwnerResponse: JSONCodable, Equatable {
    /// The user ID that owns the access token.
    package let userId: UserId

    /// Device ID associated with the access token. If no device is associated with the access token (such as
    /// in the case of application services) then this field can be omitted. Otherwise this is required.
    package let deviceId: DeviceId?

    /// When true, the user is a Guest User. When not present or false, the user is presumed to be a non-guest
    /// user.
    package let isGuest: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        deviceId: DeviceId? = nil,
        isGuest: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.deviceId = deviceId
        self.isGuest = isGuest
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        deviceId = try json.decodeOptional(DeviceId.self, at: "device_id")
        isGuest = try json.decodeOptional(Bool.self, at: "is_guest")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_id", value: userId.jsonValue()),
                deviceId.map { JSONObject.Member(key: "device_id", value: $0.jsonValue()) },
                isGuest.map { JSONObject.Member(key: "is_guest", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "device_id", "is_guest"]
}
