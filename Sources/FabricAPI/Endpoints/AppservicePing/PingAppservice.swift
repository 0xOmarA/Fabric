package import FabricJSON

/// Ask the homeserver to ping the application service to ensure the connection works.
///
/// `POST /_matrix/client/v1/appservice/{appserviceId}/ping`
///
/// Added in Matrix v1.7.
package struct PingAppservice: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = PingAppserviceResponse
    /// The operation.
    package static let operation = OperationID.pingAppservice
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/appservice/{appserviceId}/ping"

    /// The appservice ID of the appservice to ping. This must be the same as the appservice whose as_token is
    /// being used to authenticate the request.
    package let appserviceId: String

    /// The JSON request body.
    package let request: PingAppserviceRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        appserviceId: String,
        request: PingAppserviceRequest = PingAppserviceRequest()
    ) {
        self.appserviceId = appserviceId
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("appservice"),
                .parameter(appserviceId),
                .literal("ping"),
            ])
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

/// A JSON object defined by the specification (PingAppserviceRequest).
package struct PingAppserviceRequest: JSONCodable, Equatable {
    /// An optional transaction ID that is passed through to the /_matrix/app/v1/ping call.
    package let transactionId: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        transactionId: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.transactionId = transactionId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        transactionId = try json.decodeOptional(String.self, at: "transaction_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                transactionId.map { JSONObject.Member(key: "transaction_id", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["transaction_id"]
}

/// A JSON object defined by the specification (PingAppserviceResponse).
package struct PingAppserviceResponse: JSONCodable, Equatable {
    /// The duration in milliseconds that the /_matrix/app/v1/ping request took from the homeserver's point of
    /// view.
    package let durationMs: Int64

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        durationMs: Int64,
        extensions: JSONObject = JSONObject()
    ) {
        self.durationMs = durationMs
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        durationMs = try json.decode(Int64.self, at: "duration_ms")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "duration_ms", value: durationMs.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["duration_ms"]
}
