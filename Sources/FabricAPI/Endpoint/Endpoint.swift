package import FabricJSON
package import Foundation

/// A Client-Server or OAuth operation with typed request and response.
///
/// Every operation of the specification is one conforming type whose stored properties are exactly its
/// path, query and body parameters, so a request missing a required parameter does not compile
/// (`scripts/gen-endpoints.rb` generates them; ES 1.2.1).
package protocol Endpoint: Sendable {
    /// Decoded success response.
    associatedtype Response: Sendable
    /// Spec operation.
    static var operation: OperationID { get }
    /// HTTP method.
    static var method: HTTPMethod { get }
    /// Authentication.
    static var auth: AuthRequirement { get }
    /// Server-side effect of repeating the request.
    static var effect: EffectClass { get }
    /// Coordinator pool.
    static var rateClass: RateClass { get }
    /// Where the request goes.
    var location: EndpointLocation { get }
    /// Query items; numbers formatted without a locale (C105).
    var query: [QueryItem] { get }
    /// Body.
    var body: RequestBody { get }
    /// Byte deadlines.
    var timeout: TimeoutProfile { get }
    /// Decodes a 2xx response; called off the main actor.
    static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response
}

/// An operation of the specification, addressed by a path under the homeserver's base URL.
package protocol SpecEndpoint: Endpoint {
    /// The prefix family of the path.
    static var base: APIBase { get }
    /// The path template as the spec spells it, with `{name}` for parameters, relative to the family prefix.
    static var pathTemplate: String { get }
    /// The path built from the stored parameters.
    var path: EndpointPath { get }
}

/// A spec request has a path. Only operations with query parameters, a payload or special deadlines
/// need to supply those parts. Even a required empty JSON object counts as a payload.
extension SpecEndpoint {
    /// The path under the homeserver's base URL.
    package var location: EndpointLocation { .path(path) }

    /// No query parameters.
    package var query: [QueryItem] { [] }

    /// No payload.
    package var body: RequestBody { .none }

    /// Ordinary first-byte and idle deadlines.
    package var timeout: TimeoutProfile { .standard }
}

/// The response type determines the JSON decoder. Raw bytes and empty responses supply their own.
extension SpecEndpoint where Response: JSONDecodable {
    /// Decodes a successful JSON response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// An operation of the Identity Service API (`data/api/identity`, ES 1.2.8): its path is under one of the identity
/// families (`/_matrix/identity`, `/_matrix/identity/v2`) of an identity server's base URL, never the homeserver's.
///
/// The coordinator sends such an endpoint only in an `identityServer` scope and refuses every other endpoint in
/// that scope, so an identity request never reaches the homeserver and never carries its token, and a
/// homeserver request never reaches an identity server (identity-service-api.md "Authentication").
package protocol IdentityServiceEndpoint: SpecEndpoint {}

/// Marker for operations whose effect is `.read`; generated conformances only, so a side effect can never
/// be deduplicated or silently retried by the coordinator.
package protocol ReadEndpoint: Endpoint {}

/// What a response head and body hold once the transport has finished with it.
package struct HTTPResponse: Sendable {
    /// The HTTP status code.
    package let status: Int
    /// The response headers.
    package let headers: ResponseHeaders
    /// The body bytes, in memory or readable by range (a spilled response).
    package let body: JSONBody

    /// A response of `status` with `headers` and `body`.
    package init(status: Int, headers: ResponseHeaders = ResponseHeaders(fields: []), body: JSONBody) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Response headers with case-insensitive lookup.
package struct ResponseHeaders: Sendable, Hashable {
    /// One header field as received.
    package struct Field: Sendable, Hashable {
        /// The header name as received.
        package let name: String
        /// The header value.
        package let value: String

        /// A field.
        package init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    /// The fields in the order received.
    package let fields: [Field]

    /// Headers made of `fields`.
    package init(fields: [Field]) {
        self.fields = fields
    }

    /// The value of the first field named `name`, compared ASCII case-insensitively.
    package func value(of name: String) -> String? {
        fields.first { $0.name.lowercased() == name.lowercased() }?.value
    }
}

/// Why a 2xx body did not become the endpoint's response.
package enum ResponseDecodingError: Error, Sendable, Equatable {
    /// The body is not JSON.
    case notJSON(JSONParseError)
    /// The body is JSON the response model refuses.
    case malformed(JSONDecodingError)
    /// The body could not be read from its file.
    case unreadable(offset: Int)
    /// The body passed this many bytes, the most its kind of request accepts (FabricNet's `ResponseBounds`), and was
    /// dropped unread.
    case tooLarge(limit: Int)
}

/// Turning response bodies into typed values.
package enum ResponseDecoding {
    /// Every byte of a body; spilled bodies are read whole, which only responses that were asked to be
    /// decoded as one value need.
    package static func bytes(of body: JSONBody) throws(ResponseDecodingError) -> [UInt8] {
        switch body {
        case .memory(let bytes):
            return bytes
        case .source(let source):
            do {
                return try source.read(0..<source.byteCount)
            } catch {
                switch error {
                case .unreadable(let offset): throw .unreadable(offset: offset)
                }
            }
        }
    }

    /// Parses the body of `response` and decodes it as `Value`.
    package static func decode<Value: JSONDecodable>(
        _ type: Value.Type, from response: HTTPResponse
    ) throws(ResponseDecodingError) -> Value {
        let text = try bytes(of: response.body)
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(text)
        } catch {
            throw .notJSON(error)
        }
        do {
            return try Value(json: document.root)
        } catch {
            throw .malformed(error)
        }
    }
}

/// The empty success response of operations that answer `{}` or nothing: the body is not inspected, so a
/// server that adds members later changes nothing.
package struct EmptyResponse: Sendable, Hashable {
    /// The empty response.
    package init() {}
}

/// A request that could not be turned into a URL: a Fabric bug (the base URL and the generated paths are
/// valid), reported as `NetworkFailure.localFault`.
package enum RequestBuildError: Error, Sendable, Equatable {
    /// The assembled text is not a URL.
    case invalidURL
}

/// Rendering an endpoint as a request target.
extension Endpoint {
    /// The path with its query string, as sent on the request line of a spec endpoint (`/_matrix/client/v3/…`)
    /// and the whole URL text of an absolute endpoint.
    package var target: String {
        let items = query
        let queryText = items.isEmpty ? "" : "?" + items.map(\.encoded).joined(separator: "&")
        switch location {
        case .path(let path): return path.encoded + queryText
        case .absolute(let url): return url.text + queryText
        }
    }

    /// The URL of the request on `homeserver` (absolute endpoints ignore it).
    package func url(on homeserver: HomeserverURL) throws(RequestBuildError) -> URL {
        let text =
            switch location {
            case .path: homeserver.baseText + target
            case .absolute: target
            }
        guard let url = URL(string: text) else {
            throw .invalidURL
        }
        return url
    }
}
