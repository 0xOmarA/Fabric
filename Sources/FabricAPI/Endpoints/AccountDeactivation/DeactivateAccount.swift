package import FabricJSON
package import FabricProtocol

/// Deactivate a user's account.
///
/// `POST /_matrix/client/v3/account/deactivate`
package struct DeactivateAccount: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = DeactivateAccountResponse
    /// The operation.
    package static let operation = OperationID.deactivateAccount
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.optionalToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/account/deactivate"

    /// The JSON request body.
    package let request: DeactivateAccountRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: DeactivateAccountRequest = DeactivateAccountRequest()
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("account"), .literal("deactivate")])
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

/// Additional authentication information for the user-interactive authentication API.
package struct DeactivateAccountRequestAuth: JSONCodable, Equatable {
    /// The authentication type that the client is attempting to complete. May be omitted if session is given,
    /// and the client is reissuing a request which it believes has been completed out-of-band (for example,
    /// via the fallback mechanism).
    package let type: String?

    /// The value of the session key given by the homeserver.
    package let session: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        type: String? = nil,
        session: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.type = type
        self.session = session
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        type = try json.decodeOptional(String.self, at: "type")
        session = try json.decodeOptional(String.self, at: "session")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                type.map { JSONObject.Member(key: "type", value: $0.jsonValue()) },
                session.map { JSONObject.Member(key: "session", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["type", "session"]
}

/// A JSON object defined by the specification (DeactivateAccountRequest).
package struct DeactivateAccountRequest: JSONCodable, Equatable {
    /// Additional authentication information for the user-interactive authentication API.
    package let authValue: DeactivateAccountRequestAuth?

    /// The identity server to unbind all of the user's 3PIDs from. If not provided, the homeserver MUST use
    /// the id_server that was originally use to bind each identifier. If the homeserver does not know which
    /// id_server that was, it must return an id_server_unbind_result of no-support.
    package let idServer: String?

    /// Whether the user would like their content to be erased as much as possible from the server.
    package let erase: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        authValue: DeactivateAccountRequestAuth? = nil,
        idServer: String? = nil,
        erase: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.authValue = authValue
        self.idServer = idServer
        self.erase = erase
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        authValue = try json.decodeOptional(DeactivateAccountRequestAuth.self, at: "auth")
        idServer = try json.decodeOptional(String.self, at: "id_server")
        erase = try json.decodeOptional(Bool.self, at: "erase")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                authValue.map { JSONObject.Member(key: "auth", value: $0.jsonValue()) },
                idServer.map { JSONObject.Member(key: "id_server", value: $0.jsonValue()) },
                erase.map { JSONObject.Member(key: "erase", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["auth", "id_server", "erase"]
}

/// A JSON object defined by the specification (DeactivateAccountResponse).
package struct DeactivateAccountResponse: JSONCodable, Equatable {
    /// An indicator as to whether or not the homeserver was able to unbind the user's 3PIDs from the identity
    /// server(s). success indicates that all identifiers have been unbound from the identity server while
    /// no-support indicates that one or more identifiers failed to unbind due to the identity server refusing
    /// the request or the homeserver being unable to...
    package let idServerUnbindResult: DeactivateAccountResponseIdServerUnbindResult

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        idServerUnbindResult: DeactivateAccountResponseIdServerUnbindResult,
        extensions: JSONObject = JSONObject()
    ) {
        self.idServerUnbindResult = idServerUnbindResult
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        idServerUnbindResult = try json.decode(DeactivateAccountResponseIdServerUnbindResult.self, at: "id_server_unbind_result")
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

/// An indicator as to whether or not the homeserver was able to unbind the user's 3PIDs from the identity
/// server(s). success indicates that all identifiers have been unbound from the identity server while
/// no-support indicates that one or more identifiers failed to unbind due to the identity server refusing the
/// request or the homeserver being unable to...
package enum DeactivateAccountResponseIdServerUnbindResult: OpenStringEnum {
    /// `success`.
    case success
    /// `no-support`.
    case noSupport
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [DeactivateAccountResponseIdServerUnbindResult] { [.success, .noSupport] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .success: "success"
        case .noSupport: "no-support"
        case .unknown(let value): value
        }
    }
}
