package import FabricJSON
package import Foundation

/// A request the harness sends without any Fabric code: registration, admin calls, oracle reads.
///
/// The harness never goes through `FabricAPI`: a test that used the code under test to set up its own
/// preconditions would share its bugs with the oracle.
package struct RawAdminRequest: Sendable, Equatable {
    /// The HTTP method.
    package var method: HTTPMethod
    /// The path, starting with `/_matrix`.
    package var path: String
    /// Query items appended to the path.
    package var query: [String: String]
    /// The JSON body, if any.
    package var body: JSONValue?
    /// A binary body such as a media upload; used when `body` is `nil`.
    package var upload: Upload?

    /// A request; `query`, `body` and `upload` default to none.
    package init(
        method: HTTPMethod, path: String, query: [String: String] = [:], body: JSONValue? = nil, upload: Upload? = nil
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.upload = upload
    }

    /// Bytes with their content type.
    package struct Upload: Sendable, Equatable {
        /// The bytes.
        package let data: Data
        /// The `Content-Type`.
        package let contentType: String

        /// An upload.
        package init(data: Data, contentType: String) {
            self.data = data
            self.contentType = contentType
        }
    }
}

/// The HTTP methods of the Matrix client API.
package enum HTTPMethod: String, Sendable, Equatable {
    /// `GET`.
    case get = "GET"
    /// `POST`.
    case post = "POST"
    /// `PUT`.
    case put = "PUT"
    /// `DELETE`.
    case delete = "DELETE"
}

/// What a server answered: the status, the headers and the undecoded body.
package struct RawJSONResponse: Sendable, Equatable {
    /// The HTTP status code.
    package let status: Int
    /// The response headers, names lower-cased.
    package let headers: [String: String]
    /// The body bytes.
    package let body: Data

    /// A response.
    package init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// The body as text, for failure messages.
    package var text: String {
        String(decoding: body, as: UTF8.self)
    }

    /// The body parsed as a JSON document.
    package func document() throws(HarnessFailure) -> JSONDocument {
        do {
            return try JSONDocument.parse(body)
        } catch {
            throw .malformed(what: "response body", reason: "\(error) in \(text.prefix(200))")
        }
    }

    /// The response itself when its status is in `statuses`, else the failure naming the unexpected status.
    package func requiring(status statuses: Range<Int>, path: String) throws(HarnessFailure) -> RawJSONResponse {
        guard statuses.contains(status) else {
            throw .unexpectedStatus(status: status, path: path, body: String(text.prefix(500)))
        }
        return self
    }
}

/// The HTTP client of the harness, bound to one server.
///
/// Every request goes on a connection of its own, never on one an earlier request left open: tuwunel closes a
/// kept-alive connection that carries no request for 30 seconds (hyper's header-read timeout), and a pooled connection
/// taken at that moment is lost under the request, which the system's client does not send again when it is a `POST`
/// (2026-11-15: about twenty registrations of one integration run failed with -1005 together). A request has a session
/// of its own, ended once it is answered. Fabric's own networking is not this client and keeps its connections.
package struct HarnessHTTP: Sendable {
    /// The server the paths of requests are resolved against.
    package let baseURL: URL
    /// How long a request may wait for its answer.
    private let timeout: Duration
    /// The `User-Agent` that replaces the system's, if any.
    private let userAgent: String?

    /// A client for `baseURL`; a request fails when nothing arrives for `timeout` (long polls and delayed answers
    /// need minutes, so the default is five). `userAgent` replaces the system's `User-Agent`, so a test can
    /// present itself as another client to a proxy whose profiles are scoped by it (`ProfileClients`).
    package init(baseURL: URL, timeout: Duration = .seconds(300), userAgent: String? = nil) {
        self.baseURL = baseURL
        self.timeout = timeout
        self.userAgent = userAgent
    }

    /// A session for one request: ephemeral, so no cookies or caches leak between tests, and with a connection pool of
    /// its own, so the request never goes on a connection another request left open.
    private func oneRequestSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout.fractionalSeconds
        configuration.waitsForConnectivity = false
        if let userAgent {
            configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        }
        return URLSession(configuration: configuration)
    }

    /// Sends `request`, authenticated with `bearer` when given, and returns the answer whatever its status.
    package func send(_ request: RawAdminRequest, bearer: String? = nil) async throws(HarnessFailure) -> RawJSONResponse {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw .transport(reason: "\(baseURL) is not a URL")
        }
        components.percentEncodedPath = request.path
        components.queryItems =
            request.query.isEmpty
            ? nil : request.query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else {
            throw .transport(reason: "\(request.path) does not form a URL")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method.rawValue
        if let bearer {
            urlRequest.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if let body = request.body {
            urlRequest.httpBody = Data(body.encoded())
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let upload = request.upload {
            urlRequest.httpBody = upload.data
            urlRequest.setValue(upload.contentType, forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        let session = oneRequestSession()
        defer { session.finishTasksAndInvalidate() }
        do {
            (data, response) = try await session.data(for: urlRequest)
        } catch {
            /* URLSession throws URLError; its text is the reason. */
            throw .transport(reason: "\(request.method.rawValue) \(request.path): \(error)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw .transport(reason: "\(request.path) did not answer with HTTP")
        }
        let headers = Dictionary(
            http.allHeaderFields.compactMap { key, value in
                (key as? String).flatMap { name in (value as? String).map { (name.lowercased(), $0) } }
            },
            uniquingKeysWith: { first, _ in first })
        return RawJSONResponse(status: http.statusCode, headers: headers, body: data)
    }
}
