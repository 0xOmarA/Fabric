

/// Reverse-lookup third-party users given a Matrix User ID.
///
/// `GET /_matrix/client/v3/thirdparty/user`
package struct QueryUserByID: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = [ThirdPartyUser]
    /// The operation.
    package static let operation = OperationID.queryUserByID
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
    package static let pathTemplate = "/thirdparty/user"

    /// The Matrix User ID to look up.
    package let userid: String

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userid: String
    ) {
        self.userid = userid
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("thirdparty"), .literal("user")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "userid", value: userid)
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
