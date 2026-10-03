package import FabricJSON

/// Query if a given registration token is still valid.
///
/// `GET /_matrix/client/v1/register/m.login.registration_token/validity`
///
/// Added in Matrix v1.2.
package struct RegistrationTokenValidity: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = RegistrationTokenValidityResponse
    /// The operation.
    package static let operation = OperationID.registrationTokenValidity
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.authentication
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/register/m.login.registration_token/validity"

    /// The token to check validity of.
    package let token: String

    /// Creates the request; a missing required parameter does not compile.
    package init(
        token: String
    ) {
        self.token = token
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("register"),
                .literal("m.login.registration_token"),
                .literal("validity"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "token", value: token)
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

/// A JSON object defined by the specification (RegistrationTokenValidityResponse).
package struct RegistrationTokenValidityResponse: JSONCodable, Equatable {
    /// True if the token is still valid, false otherwise. This should additionally be false if the token is
    /// not a recognised token by the server.
    package let valid: Bool

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        valid: Bool,
        extensions: JSONObject = JSONObject()
    ) {
        self.valid = valid
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        valid = try json.decode(Bool.self, at: "valid")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "valid", value: valid.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["valid"]
}
