package import FabricJSON
package import FabricProtocol

/// Deletes a third-party identifier from the user's account
///
/// `POST /_matrix/client/v3/account/3pid/delete`
package struct Delete3pidFromAccount: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = Delete3pidFromAccountResponse
    /// The operation.
    package static let operation = OperationID.delete3pidFromAccount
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
    package static let pathTemplate = "/account/3pid/delete"

    /// The JSON request body.
    package let request: Delete3pidFromAccountRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: Delete3pidFromAccountRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("account"), .literal("3pid"), .literal("delete")])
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

/// A JSON object defined by the specification (Delete3pidFromAccountRequest).
package struct Delete3pidFromAccountRequest: JSONCodable, Equatable {
    /// The identity server to unbind from. If not provided, the homeserver MUST use the id_server the
    /// identifier was added through. If the homeserver does not know the original id_server, it MUST return a
    /// id_server_unbind_result of no-support.
    package let idServer: String?

    /// The medium of the third-party identifier being removed.
    package let medium: Delete3pidFromAccountRequestMedium

    /// The third-party address being removed.
    package let address: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        idServer: String? = nil,
        medium: Delete3pidFromAccountRequestMedium,
        address: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.idServer = idServer
        self.medium = medium
        self.address = address
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        idServer = try json.decodeOptional(String.self, at: "id_server")
        medium = try json.decode(Delete3pidFromAccountRequestMedium.self, at: "medium")
        address = try json.decode(String.self, at: "address")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                idServer.map { JSONObject.Member(key: "id_server", value: $0.jsonValue()) },
                JSONObject.Member(key: "medium", value: medium.jsonValue()),
                JSONObject.Member(key: "address", value: address.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["id_server", "medium", "address"]
}

/// A JSON object defined by the specification (Delete3pidFromAccountResponse).
package struct Delete3pidFromAccountResponse: JSONCodable, Equatable {
    /// An indicator as to whether or not the homeserver was able to unbind the 3PID from the identity server.
    /// success indicates that the identity server has unbound the identifier whereas no-support indicates
    /// that the identity server refuses to support the request or the homeserver was not able to determine an
    /// identity server to unbind from.
    package let idServerUnbindResult: Delete3pidFromAccountResponseIdServerUnbindResult

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        idServerUnbindResult: Delete3pidFromAccountResponseIdServerUnbindResult,
        extensions: JSONObject = JSONObject()
    ) {
        self.idServerUnbindResult = idServerUnbindResult
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        idServerUnbindResult = try json.decode(Delete3pidFromAccountResponseIdServerUnbindResult.self, at: "id_server_unbind_result")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "id_server_unbind_result", value: idServerUnbindResult.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["id_server_unbind_result"]
}

/// The medium of the third-party identifier being removed.
package enum Delete3pidFromAccountRequestMedium: OpenStringEnum {
    /// `email`.
    case email
    /// `msisdn`.
    case msisdn
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [Delete3pidFromAccountRequestMedium] { [.email, .msisdn] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .email: "email"
        case .msisdn: "msisdn"
        case .unknown(let value): value
        }
    }
}

/// An indicator as to whether or not the homeserver was able to unbind the 3PID from the identity server.
/// success indicates that the identity server has unbound the identifier whereas no-support indicates that
/// the identity server refuses to support the request or the homeserver was not able to determine an identity
/// server to unbind from.
package enum Delete3pidFromAccountResponseIdServerUnbindResult: OpenStringEnum {
    /// `no-support`.
    case noSupport
    /// `success`.
    case success
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [Delete3pidFromAccountResponseIdServerUnbindResult] { [.noSupport, .success] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .noSupport: "no-support"
        case .success: "success"
        case .unknown(let value): value
        }
    }
}
