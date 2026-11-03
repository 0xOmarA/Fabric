import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A bare HTTP executor for the generated endpoints, used only by these tests: it renders the request an
/// endpoint describes (method, URL, token, body), sends it with `URLSession` and hands the answer to the
/// endpoint's decoder. FabricNet's coordinator is the real transport (W3.1); this one exists so the
/// requests FabricAPI builds are judged by a real tuwunel instead of by FabricAPI itself.
struct EndpointExecutor: Sendable {
    /// The homeserver the paths of endpoints are resolved against.
    let homeserver: HomeserverURL
    /// The session; ephemeral, so no cookies or caches leak between tests.
    private let session: URLSession

    /// An executor for the instance.
    init(instance: TuwunelInstance) throws {
        try self.init(base: instance.baseURL)
    }

    /// An executor for a scenario's server, straight at its own address.
    init(server: ScenarioServer) throws {
        try self.init(base: server.serverURL)
    }

    /// An executor for the homeserver at `base`, such as a fault proxy in front of an instance.
    init(base: URL) throws {
        homeserver = try HomeserverURL(validating: base.absoluteString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration)
    }

    /// Sends `endpoint` as `account` (or without a token) and returns the answer whatever its status.
    func send<E: Endpoint>(_ endpoint: E, as account: TestAccount? = nil) async throws -> Exchange<E> {
        var request = URLRequest(url: try endpoint.url(on: homeserver))
        request.httpMethod = E.method.rawValue
        if let account, E.auth != .none {
            request.setValue("Bearer \(AccessToken(account.accessToken).revealForAuthorizationHeader())", forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let response: URLResponse
        switch endpoint.body {
        case .none:
            (data, response) = try await session.data(for: request)
        case .json(let json):
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            (data, response) = try await session.upload(for: request, from: Data(json.bytes))
        case .form(let form):
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            (data, response) = try await session.upload(for: request, from: Data(form.bytes))
        case .file(let file):
            request.setValue(file.contentType, forHTTPHeaderField: "Content-Type")
            (data, response) = try await session.upload(for: request, fromFile: file.url)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ExecutorFailure.notHTTP
        }
        let fields = http.allHeaderFields.compactMap { key, value -> ResponseHeaders.Field? in
            guard let key = key as? String, let value = value as? String else {
                return nil
            }
            return ResponseHeaders.Field(name: key, value: value)
        }
        return Exchange(
            response: HTTPResponse(status: http.statusCode, headers: ResponseHeaders(fields: fields), body: .memory([UInt8](data))))
    }

    /// Sends `endpoint` and returns its decoded response; any status outside 2xx fails the test with the body.
    func expect<E: Endpoint>(_ endpoint: E, as account: TestAccount? = nil) async throws -> E.Response {
        let exchange = try await send(endpoint, as: account)
        guard (200..<300).contains(exchange.response.status) else {
            throw ExecutorFailure.status(exchange.response.status, exchange.text)
        }
        return try E.decode(exchange.response)
    }
}

/// A request outside the endpoint model, for the authorisation page a browser would open.
extension EndpointExecutor {
    /// The status of a `GET` of `url` that does not follow redirects, so a redirect to the app's callback
    /// scheme is a 3xx and not a failure to connect.
    static func status(of url: URL) async throws -> Int {
        let session = URLSession(configuration: .ephemeral, delegate: RedirectRefusal(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw ExecutorFailure.notHTTP
        }
        return http.statusCode
    }
}

/// Answers every redirect with "do not follow".
private final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    /// Stops at the redirect so its status is the answer.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// One answer of the server.
struct Exchange<E: Endpoint>: Sendable {
    /// The answer as the endpoint's decoder takes it.
    let response: HTTPResponse

    /// The body as text, for failure messages.
    var text: String {
        guard case .memory(let bytes) = response.body else {
            return ""
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The body as a Matrix error.
    func errorBody() throws -> MatrixErrorBody {
        guard case .memory(let bytes) = response.body else {
            throw ExecutorFailure.notHTTP
        }
        return try MatrixErrorBody(json: try JSONDocument.parse(bytes).root)
    }

    /// The body as a UIA challenge.
    func challenge() throws -> UIAChallenge {
        guard case .memory(let bytes) = response.body else {
            throw ExecutorFailure.notHTTP
        }
        return try UIAChallenge(json: try JSONDocument.parse(bytes).root)
    }
}

/// Why an exchange did not go as a test expected.
enum ExecutorFailure: Error {
    /// The answer was not an HTTP answer.
    case notHTTP
    /// The status was outside 2xx; the body follows.
    case status(Int, String)
}
