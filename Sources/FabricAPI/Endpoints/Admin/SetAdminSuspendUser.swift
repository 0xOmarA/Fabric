package import FabricCore
package import FabricJSON

/// Set the suspended status of a particular user.
///
/// `PUT /_matrix/client/v1/admin/suspend/{userId}`
///
/// Added in Matrix v1.18.
package struct SetAdminSuspendUser: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = SetAdminSuspendUserResponse
    /// The operation.
    package static let operation = OperationID.setAdminSuspendUser
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/admin/suspend/{userId}"

    /// The user to change the suspended status of.
    package let userId: UserId

    /// The JSON request body.
    package let request: SetAdminSuspendUserRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        request: SetAdminSuspendUserRequest
    ) {
        self.userId = userId
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("admin"),
                .literal("suspend"),
                .parameter(userId.rawValue),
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

/// A JSON object defined by the specification (SetAdminSuspendUserRequest).
package struct SetAdminSuspendUserRequest: JSONCodable, Equatable {
    /// Whether to suspend the target account.
    package let suspended: Bool

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        suspended: Bool,
        extensions: JSONObject = JSONObject()
    ) {
        self.suspended = suspended
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        suspended = try json.decode(Bool.self, at: "suspended")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "suspended", value: suspended.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["suspended"]
}

/// A JSON object defined by the specification (SetAdminSuspendUserResponse).
package struct SetAdminSuspendUserResponse: JSONCodable, Equatable {
    /// Whether the target account is suspended.
    package let suspended: Bool

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        suspended: Bool,
        extensions: JSONObject = JSONObject()
    ) {
        self.suspended = suspended
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        suspended = try json.decode(Bool.self, at: "suspended")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "suspended", value: suspended.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["suspended"]
}
