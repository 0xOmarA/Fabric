import FabricAPI
import FabricCore
@testable import FabricNet
import Foundation
import Synchronization
import Testing

/// The session delegate's redirect rule (ES 1.3.3): a hop within the request's origin keeps `Authorization`, the
/// scheme's default port filled in and host case ignored; a hop to another origin goes without it, the collector
/// records the removal and the finished response reports it, and no later hop carries the token again.
struct RedirectCredentialsTests {
    /// `https://h/a` redirected to `https://h:443/b` is one origin: the hop keeps the token and nothing is withheld.
    @Test func redirectToExplicitDefaultPortKeepsToken() throws {
        // Arrange
        let probe = try RedirectProbe(original: "https://h/a")

        // Act
        let hops = try probe.follow(["https://h:443/b"])

        // Assert
        #expect(hops.map(\.authorization) == [RedirectProbe.bearer])
        #expect(probe.collector.credentials == .asSent)
    }

    /// Hops that keep the origin keep the token; hops that change scheme, host or port lose it, and the collector
    /// records the removal.
    @Test(arguments: OriginCase.table)
    func redirectKeepsTokenOnlyWithinOrigin(_ row: OriginCase) throws {
        // Arrange
        let probe = try RedirectProbe(original: row.original)

        // Act
        let hops = try probe.follow([row.target])

        // Assert
        #expect(hops.map(\.authorization) == [row.keepsToken ? RedirectProbe.bearer : nil], "\(row.name)")
        #expect(probe.collector.credentials == (row.keepsToken ? .asSent : .withheldOnRedirect), "\(row.name)")
    }

    /// A hop to another origin offered with the original request's headers still goes without the token, so the
    /// strip holds even if URLSession ever stops dropping `Authorization` itself.
    @Test func crossOriginHopOfferedWithTokenLosesIt() throws {
        // Arrange
        let probe = try RedirectProbe(original: "https://matrix.example.org/_matrix/client/v1/media/thumbnail/s/m")

        // Act
        let hops = try probe.follow(["https://cdn.example.net/t"], offering: .allOriginal)

        // Assert
        #expect(hops.map(\.authorization) == [nil])
        #expect(probe.collector.credentials == .withheldOnRedirect)
    }

    /// A hop to a content delivery network followed by a hop back to the homeserver's origin never carries the token
    /// again, whether the hops are offered without `Authorization` (URLSession) or with the original request's headers.
    @Test(arguments: [OfferedHeaders.asURLSession, .allOriginal])
    func hopBackToOriginalOriginAfterStripStaysWithoutToken(offered: OfferedHeaders) throws {
        // Arrange
        let probe = try RedirectProbe(original: "https://matrix.example.org/_matrix/client/v1/media/download/s/m")

        // Act
        let hops = try probe.follow(
            ["https://cdn.example.net/m", "https://matrix.example.org/_matrix/client/v1/media/download/s/m2"], offering: offered)

        // Assert
        #expect(hops.map(\.authorization) == [nil, nil])
        #expect(probe.collector.credentials == .withheldOnRedirect)
    }

    /// The answer that follows a stripped hop reaches the classifier marked as withheld, so its 401 is a plain
    /// rejection rather than a rejected token.
    @Test func answerAfterStrippedHopReportsWithheldCredentials() throws {
        // Arrange
        let probe = try RedirectProbe(original: "https://matrix.example.org/_matrix/client/v1/media/thumbnail/s/m")
        _ = try probe.follow(["https://cdn.example.net/t"])
        let head = try RedirectProbe.response(to: "https://cdn.example.net/t", status: 401, fields: [:])

        // Act
        probe.collector.received(head: head)
        probe.collector.finished(error: nil)

        // Assert
        guard case .response(let response) = probe.observer.completion else {
            Issue.record("the collector reported \(String(describing: probe.observer.completion))")
            return
        }
        #expect(response.credentials == .withheldOnRedirect)
        #expect(
            FailureClassifier.classify(.response(response), context: ClassificationContext(effect: .read, authorization: .token(.initial), family: .matrix))
                .failure == .rejected(.noMatrixBody, status: 401))
    }

    /// A request sent without a token has nothing to withhold: a cross-origin hop changes nothing and the answer
    /// keeps the ordinary rows.
    @Test func unauthenticatedCrossOriginHopWithholdsNothing() throws {
        // Arrange
        let probe = try RedirectProbe(original: "https://matrix.example.org/_matrix/client/v1/login", authorized: false)

        // Act
        let hops = try probe.follow(["https://sso.example.net/start"])

        // Assert
        #expect(hops.map(\.authorization) == [nil])
        #expect(hops.map(\.url) == [URL(string: "https://sso.example.net/start")])
        #expect(probe.collector.credentials == .asSent)
    }
}

/// One origin comparison: the original URL, the redirect target and whether the token may go.
struct OriginCase: Sendable, CustomTestStringConvertible {
    /// What the row shows.
    let name: String
    /// The request's URL.
    let original: String
    /// Where the server redirects it.
    let target: String
    /// Whether the hop keeps `Authorization`.
    let keepsToken: Bool

    /// The row's name in the test report.
    var testDescription: String { name }

    /// The rows.
    static let table: [OriginCase] = [
        OriginCase(name: "same origin, another path", original: "https://h/a", target: "https://h/b", keepsToken: true),
        OriginCase(name: "explicit default port to implicit", original: "https://h:443/a", target: "https://h/b", keepsToken: true),
        OriginCase(name: "http default port", original: "http://h/a", target: "http://h:80/b", keepsToken: true),
        OriginCase(name: "host case differs", original: "https://Matrix.Example.org/a", target: "https://matrix.example.org/b", keepsToken: true),
        OriginCase(name: "another port", original: "https://h/a", target: "https://h:8443/b", keepsToken: false),
        OriginCase(name: "another host", original: "https://h/a", target: "https://cdn.h/b", keepsToken: false),
        OriginCase(name: "https to http", original: "https://h/a", target: "http://h/b", keepsToken: false),
        OriginCase(name: "http port 443 is not https", original: "https://h/a", target: "http://h:443/b", keepsToken: false),
        OriginCase(name: "loopback ports", original: "http://127.0.0.1:8008/a", target: "http://127.0.0.1:8009/a", keepsToken: false),
    ]
}

/// A data task that is never resumed, with the production session delegate and a collector registered for it, whose
/// redirect callback a test drives hop by hop.
struct RedirectProbe {
    /// The header value the original request carries.
    static let bearer = "Bearer syt_redirect_probe"

    /// The delegate under test.
    let delegate = SessionDelegate()
    /// The task's collector.
    let collector: ResponseCollector
    /// What the collector reports.
    let observer = RecordingObserver()
    /// The original request's URL.
    private let original: String
    /// The original request.
    private let request: URLRequest
    /// The session that owns the task; nothing ever runs on it.
    private let session = URLSession(configuration: .ephemeral)
    /// The task whose `originalRequest` the delegate compares with.
    private let task: URLSessionDataTask

    /// A probe for a request to `original`, carrying a token when `authorized`.
    init(original: String, authorized: Bool = true) throws {
        var request = URLRequest(url: try Self.url(original))
        if authorized {
            request.setValue(Self.bearer, forHTTPHeaderField: "Authorization")
        }
        self.original = original
        self.request = request
        task = session.dataTask(with: request)
        collector = ResponseCollector(observer: observer, destination: .memory)
        delegate.register(collector, for: task)
    }

    /// Redirects the task to each of `targets` in turn, offering each hop with `offered` headers, and returns the
    /// request the delegate let each hop go with.
    func follow(_ targets: [String], offering offered: OfferedHeaders = .asURLSession) throws -> [ForwardedHop] {
        defer { session.invalidateAndCancel() }
        var from = original
        var hops: [ForwardedHop] = []
        for target in targets {
            let url = try Self.url(target)
            let response = try Self.response(to: from, status: 307, fields: ["Location": target])
            var hop = request
            hop.url = url
            if offered == .asURLSession {
                hop.setValue(nil, forHTTPHeaderField: "Authorization")
            }
            let forwarded = ForwardedRequest()
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: hop) { next in
                forwarded.keep(next)
            }
            guard let next = forwarded.request else {
                throw RedirectProbeError.hopRefused(target)
            }
            hops.append(ForwardedHop(url: next.url, authorization: next.value(forHTTPHeaderField: "Authorization")))
            from = target
        }
        return hops
    }

    /// The URL `text` names.
    static func url(_ text: String) throws(RedirectProbeError) -> URL {
        guard let url = URL(string: text) else {
            throw .unbuildable(text)
        }
        return url
    }

    /// A response from `text` with `status` and header `fields`.
    static func response(to text: String, status: Int, fields: [String: String]) throws(RedirectProbeError) -> HTTPURLResponse {
        guard let response = HTTPURLResponse(url: try url(text), statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields) else {
            throw .unbuildable(text)
        }
        return response
    }
}

/// The headers a redirect hop is offered to the delegate with.
enum OfferedHeaders: Sendable, Equatable {
    /// The original request's headers without `Authorization`, as URLSession offers every hop.
    case asURLSession
    /// Every header of the original request, `Authorization` included, as a URLSession that kept it would.
    case allOriginal
}

/// Why a probe could not run.
enum RedirectProbeError: Error {
    /// A URL or response could not be built from the text.
    case unbuildable(String)
    /// The delegate handed no request on for a hop to the target.
    case hopRefused(String)
}

/// The request the delegate hands to its completion handler.
final class ForwardedRequest: Sendable {
    /// The request, once handed over; `nil` until then and when the delegate refused the hop.
    private let state = Mutex<URLRequest?>(nil)

    /// The request handed over.
    var request: URLRequest? { state.withLock { $0 } }

    /// Keeps `request`.
    func keep(_ request: URLRequest?) {
        state.withLock { $0 = request }
    }
}

/// The request one hop went out with.
struct ForwardedHop: Equatable {
    /// Its URL.
    let url: URL?
    /// Its `Authorization` header.
    let authorization: String?
}

/// The failure of a verdict.
extension Classified {
    /// The failure, `nil` for a success.
    var failure: NetworkFailure? {
        switch self {
        case .success: nil
        case .failure(let failure): failure
        }
    }
}
