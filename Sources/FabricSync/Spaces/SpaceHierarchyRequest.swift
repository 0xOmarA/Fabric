internal import FabricAPI
internal import FabricCore
internal import FabricJSON

/// One `GET /rooms/{roomId}/hierarchy` page request whose response keeps the exact bytes the server sent, so
/// `space_hierarchy_cache.body` stores the response as received (DC 9.6; the schema calls the column "exact
/// response bytes") rather than a re-encoding.
///
/// It describes the same request as the generated `GetSpaceHierarchy` (operation, rate class, path, query and
/// deadlines are forwarded), so the coordinator treats it exactly like that endpoint: a `fetch`-class read
/// with single flight. Only the decoding differs: the decoded page travels together with its bytes.
///
/// ```swift
/// let received = try await sender.read(SpaceHierarchyRequest(space: space, limit: size, from: token), scope: scope, options: options)
/// received.value.bytes      // stored verbatim
/// received.value.response   // read for `next_batch` and the rooms
/// ```
struct SpaceHierarchyRequest: SpecEndpoint, ReadEndpoint {
    /// The decoded page with its bytes.
    typealias Response = SpaceHierarchyResponseBytes
    /// `getSpaceHierarchy`.
    static let operation = GetSpaceHierarchy.operation
    /// `GET`.
    static let method = GetSpaceHierarchy.method
    /// An access token.
    static let auth = GetSpaceHierarchy.auth
    /// A read.
    static let effect = GetSpaceHierarchy.effect
    /// The `fetch` pool (ES 1.3.3: reads by ID, hierarchy, profiles).
    static let rateClass = GetSpaceHierarchy.rateClass
    /// `/_matrix/client/v1`.
    static let base = GetSpaceHierarchy.base
    /// The spec's template.
    static let pathTemplate = GetSpaceHierarchy.pathTemplate

    /// The generated request this one forwards to.
    private let request: GetSpaceHierarchy

    /// The page of `space` after `from` (the first page without it), at most `limit` rooms. `max_depth` and
    /// `suggested_only` are never sent, so every page of one pagination asks with the same values, which the
    /// spec requires of a request that carries `from`.
    init(space: RoomId, limit: SpaceHierarchyPageSize, from: PaginationToken?) {
        request = GetSpaceHierarchy(roomId: space, limit: limit.value, from: from)
    }

    /// The generated endpoint's path.
    var path: EndpointPath { request.path }
    /// The generated endpoint's query.
    var query: [QueryItem] { request.query }
    /// No body.
    var body: RequestBody { request.body }
    /// The generated endpoint's deadlines.
    var timeout: TimeoutProfile { request.timeout }

    /// Decodes the page as the generated endpoint does and keeps the bytes it was decoded from.
    static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> SpaceHierarchyResponseBytes {
        let bytes = try ResponseDecoding.bytes(of: response.body)
        return SpaceHierarchyResponseBytes(
            bytes: bytes, response: try GetSpaceHierarchy.decode(HTTPResponse(status: response.status, body: .memory(bytes))))
    }
}

/// A hierarchy page as received: the exact bytes and their decoded form.
struct SpaceHierarchyResponseBytes: Sendable {
    /// The response body as the server sent it.
    let bytes: [UInt8]
    /// The decoded body.
    let response: GetSpaceHierarchyResponse
}
