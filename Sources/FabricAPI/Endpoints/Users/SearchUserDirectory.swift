package import FabricCore
package import FabricJSON

/// Searches the user directory.
///
/// `POST /_matrix/client/v3/user_directory/search`
package struct SearchUserDirectory: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = SearchUserDirectoryResponse
    /// The operation.
    package static let operation = OperationID.searchUserDirectory
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/user_directory/search"

    /// The JSON request body.
    package let request: SearchUserDirectoryRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: SearchUserDirectoryRequest
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("user_directory"), .literal("search")])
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

/// A JSON object defined by the specification (SearchUserDirectoryRequest).
package struct SearchUserDirectoryRequest: JSONCodable, Equatable {
    /// The term to search for
    package let searchTerm: String

    /// The maximum number of results to return. Defaults to 10.
    package let limit: Int64?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        searchTerm: String,
        limit: Int64? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.searchTerm = searchTerm
        self.limit = limit
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        searchTerm = try json.decode(String.self, at: "search_term")
        limit = try json.decodeOptional(Int64.self, at: "limit")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "search_term", value: searchTerm.jsonValue()),
                limit.map { JSONObject.Member(key: "limit", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["search_term", "limit"]
}

/// A JSON object defined by the specification (SearchUserDirectoryResponseResults).
package struct SearchUserDirectoryResponseResults: JSONCodable, Equatable {
    /// The user's matrix user ID.
    package let userId: UserId

    /// The display name of the user, if one exists.
    package let displayName: String?

    /// The avatar url, as an mxc:// URI, if one exists.
    package let avatarUrl: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId,
        displayName: String? = nil,
        avatarUrl: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decode(UserId.self, at: "user_id")
        displayName = try json.decodeOptional(String.self, at: "display_name")
        avatarUrl = try json.decodeOptional(String.self, at: "avatar_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "user_id", value: userId.jsonValue()),
                displayName.map { JSONObject.Member(key: "display_name", value: $0.jsonValue()) },
                avatarUrl.map { JSONObject.Member(key: "avatar_url", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "display_name", "avatar_url"]
}

/// A JSON object defined by the specification (SearchUserDirectoryResponse).
package struct SearchUserDirectoryResponse: JSONCodable, Equatable {
    /// Ordered by rank and then whether or not profile info is available.
    package let results: [SearchUserDirectoryResponseResults]

    /// Indicates if the result list has been truncated by the limit.
    package let limited: Bool

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        results: [SearchUserDirectoryResponseResults],
        limited: Bool,
        extensions: JSONObject = JSONObject()
    ) {
        self.results = results
        self.limited = limited
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        results = try json.decode([SearchUserDirectoryResponseResults].self, at: "results")
        limited = try json.decode(Bool.self, at: "limited")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "results", value: results.jsonValue()),
                JSONObject.Member(key: "limited", value: limited.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["results", "limited"]
}
