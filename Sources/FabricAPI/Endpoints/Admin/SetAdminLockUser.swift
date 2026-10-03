package import FabricCore
package import FabricJSON

/// Set the locked status of a particular user.
///
/// `PUT /_matrix/client/v1/admin/lock/{userId}`
///
/// Added in Matrix v1.18.
package struct SetAdminLockUser: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = SetAdminLockUserResponse
    /// The operation.
    package static let operation = OperationID.setAdminLockUser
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
    package static let pathTemplate = "/admin/lock/{userId}"

    /// The user to change the locked status of.
    package let userId: UserId

    /// The JSON request body.
    package let request: SetAdminLockUserRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        request: SetAdminLockUserRequest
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
                .literal("lock"),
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

/// A JSON object defined by the specification (SetAdminLockUserRequest).
package struct SetAdminLockUserRequest: JSONCodable, Equatable {
    /// Whether to lock the target account.
    package let locked: Bool

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        locked: Bool,
        extensions: JSONObject = JSONObject()
    ) {
        self.locked = locked
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        locked = try json.decode(Bool.self, at: "locked")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "locked", value: locked.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["locked"]
}

/// A JSON object defined by the specification (SetAdminLockUserResponse).
package struct SetAdminLockUserResponse: JSONCodable, Equatable {
    /// Whether the target account is locked.
    package let locked: Bool

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        locked: Bool,
        extensions: JSONObject = JSONObject()
    ) {
        self.locked = locked
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        locked = try json.decode(Bool.self, at: "locked")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "locked", value: locked.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["locked"]
}
