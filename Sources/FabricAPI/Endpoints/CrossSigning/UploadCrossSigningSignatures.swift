package import FabricJSON

/// Upload cross-signing signatures.
///
/// `POST /_matrix/client/v3/keys/signatures/upload`
///
/// Added in Matrix v1.1.
package struct UploadCrossSigningSignatures: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = UploadCrossSigningSignaturesResponse
    /// The operation.
    package static let operation = OperationID.uploadCrossSigningSignatures
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/keys/signatures/upload"

    /// The JSON request body, kept as the caller built it.
    package let content: JSONMap<JSONMap<JSONObject>>

    /// Creates the request; a missing required parameter does not compile.
    package init(
        content: JSONMap<JSONMap<JSONObject>>
    ) {
        self.content = content
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("keys"),
                .literal("signatures"),
                .literal("upload"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .json(EncodedJSON(content.jsonValue()))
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

/// A JSON object defined by the specification (UploadCrossSigningSignaturesResponse).
package struct UploadCrossSigningSignaturesResponse: JSONCodable, Equatable {
    /// A map from user ID to key ID to an error for any signatures that failed. If a signature was invalid,
    /// the errcode will be set to M_INVALID_SIGNATURE.
    package let failures: JSONMap<JSONMap<JSONObject>>?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        failures: JSONMap<JSONMap<JSONObject>>? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.failures = failures
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        failures = try json.decodeOptional(JSONMap<JSONMap<JSONObject>>.self, at: "failures")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                failures.map { JSONObject.Member(key: "failures", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["failures"]
}
