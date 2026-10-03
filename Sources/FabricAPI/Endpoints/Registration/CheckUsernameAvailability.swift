package import FabricJSON

/// Checks to see if a username is available on the server.
///
/// `GET /_matrix/client/v3/register/available`
package struct CheckUsernameAvailability: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = CheckUsernameAvailabilityResponse
    /// The operation.
    package static let operation = OperationID.checkUsernameAvailability
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.authentication
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/register/available"

    /// The username to check the availability of.
    package let username: String

    /// Creates the request; a missing required parameter does not compile.
    package init(
        username: String
    ) {
        self.username = username
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("register"), .literal("available")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "username", value: username)
        ] as [QueryItem?]).compactMap(\.self)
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

/// A JSON object defined by the specification (CheckUsernameAvailabilityResponse).
package struct CheckUsernameAvailabilityResponse: JSONCodable, Equatable {
    /// A flag to indicate that the username is available. This should always be true when the server replies
    /// with 200 OK.
    package let available: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        available: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.available = available
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        available = try json.decodeOptional(Bool.self, at: "available")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                available.map { JSONObject.Member(key: "available", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["available"]
}
