package import FabricJSON
package import FabricProtocol

/// Gets a list of a user's third-party identifiers.
///
/// `GET /_matrix/client/v3/account/3pid`
package struct GetAccount3PIDs: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetAccount3PIDsResponse
    /// The operation.
    package static let operation = OperationID.getAccount3PIDs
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
    package static let pathTemplate = "/account/3pid"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("account"), .literal("3pid")])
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

/// A JSON object defined by the specification (GetAccount3PIDsResponseThreepids).
package struct GetAccount3PIDsResponseThreepids: JSONCodable, Equatable {
    /// The medium of the third-party identifier.
    package let medium: GetAccount3PIDsResponseThreepidsMedium

    /// The third-party identifier address.
    package let address: String

    /// The timestamp, in milliseconds, when the identifier was validated by the identity server.
    package let validatedAt: Int64

    /// The timestamp, in milliseconds, when the homeserver associated the third-party identifier with the
    /// user.
    package let addedAt: Int64

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        medium: GetAccount3PIDsResponseThreepidsMedium,
        address: String,
        validatedAt: Int64,
        addedAt: Int64,
        extensions: JSONObject = JSONObject()
    ) {
        self.medium = medium
        self.address = address
        self.validatedAt = validatedAt
        self.addedAt = addedAt
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        medium = try json.decode(GetAccount3PIDsResponseThreepidsMedium.self, at: "medium")
        address = try json.decode(String.self, at: "address")
        validatedAt = try json.decode(Int64.self, at: "validated_at")
        addedAt = try json.decode(Int64.self, at: "added_at")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "medium", value: medium.jsonValue()),
                JSONObject.Member(key: "address", value: address.jsonValue()),
                JSONObject.Member(key: "validated_at", value: validatedAt.jsonValue()),
                JSONObject.Member(key: "added_at", value: addedAt.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["medium", "address", "validated_at", "added_at"]
}

/// A JSON object defined by the specification (GetAccount3PIDsResponse).
package struct GetAccount3PIDsResponse: JSONCodable, Equatable {
    /// The threepids member.
    package let threepids: [GetAccount3PIDsResponseThreepids]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        threepids: [GetAccount3PIDsResponseThreepids]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.threepids = threepids
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        threepids = try json.decodeOptional([GetAccount3PIDsResponseThreepids].self, at: "threepids")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                threepids.map { JSONObject.Member(key: "threepids", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["threepids"]
}

/// The medium of the third-party identifier.
package enum GetAccount3PIDsResponseThreepidsMedium: OpenStringEnum {
    /// `email`.
    case email
    /// `msisdn`.
    case msisdn
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetAccount3PIDsResponseThreepidsMedium] { [.email, .msisdn] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .email: "email"
        case .msisdn: "msisdn"
        case .unknown(let value): value
        }
    }
}
