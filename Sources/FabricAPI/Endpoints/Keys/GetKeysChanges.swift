package import FabricCore
package import FabricJSON

/// Query users with recent device key updates.
///
/// `GET /_matrix/client/v3/keys/changes`
package struct GetKeysChanges: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetKeysChangesResponse
    /// The operation.
    package static let operation = OperationID.getKeysChanges
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/keys/changes"

    /// The desired start point of the list. Should be the next_batch field from a response to an earlier call
    /// to /sync. Users who have not uploaded new device identity keys since this point, nor deleted existing
    /// devices with identity keys since then, will be excluded from the results.
    package let from: SyncToken

    /// The desired end point of the list. Should be the next_batch field from a recent call to /sync -
    /// typically the most recent such call. This may be used by the server as a hint to check its caches are
    /// up to date.
    package let to: SyncToken

    /// Creates the request; a missing required parameter does not compile.
    package init(
        from: SyncToken,
        to: SyncToken
    ) {
        self.from = from
        self.to = to
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("keys"), .literal("changes")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "from", value: from.rawValue),
            QueryItem(name: "to", value: to.rawValue)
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

/// A JSON object defined by the specification (GetKeysChangesResponse).
package struct GetKeysChangesResponse: JSONCodable, Equatable {
    /// The Matrix User IDs of all users who updated their device identity keys.
    package let changed: [String]?

    /// The Matrix User IDs of all users who may have left all the end-to-end encrypted rooms they previously
    /// shared with the user.
    package let left: [String]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        changed: [String]? = nil,
        left: [String]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.changed = changed
        self.left = left
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        changed = try json.decodeOptional([String].self, at: "changed")
        left = try json.decodeOptional([String].self, at: "left")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                changed.map { JSONObject.Member(key: "changed", value: $0.jsonValue()) },
                left.map { JSONObject.Member(key: "left", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["changed", "left"]
}
