internal import FabricCore
package import Foundation

/// The HTTP of a suite bundle's loopback browser (`AppBrowser.loopback`, the acceptance runner's stand-in for the
/// system browser session): one exchange with a loopback address, answered as it came, with redirects not followed
/// and no cookies stored, so the browser sees every hop and keeps its cookies itself, as a browser does. A request to
/// any host but 127.0.0.1, `localhost` or ::1 is refused before anything leaves, so the stand-in can never reach a real
/// identity provider or anything else off the Mac.
///
/// It is not the request coordinator's wire: a browser page is no Matrix request, and the system browser session it
/// stands in for does not go through the coordinator either.
///
/// ```swift
/// let fetcher = LoopbackPageFetcher()
/// guard case .answered(let page) = await fetcher.fetch(URLRequest(url: url)) else { return }
/// ```
package final class LoopbackPageFetcher: Sendable {
    /// The session: ephemeral, no cookies, no cache, redirects handed back.
    private let session: URLSession

    /// A fetcher with its own session.
    package init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: RedirectsHandedBack(), delegateQueue: nil)
    }

    /// Sends `request` when its URL is a loopback address, and returns the answer or why there is none.
    package func fetch(_ request: URLRequest) async -> LoopbackFetch {
        guard let url = request.url, Self.isLoopback(url) else {
            return .refused
        }
        return await ExternalWait.wait(on: "suite.loopbackBrowser") { (resumer: TrackedResumer<LoopbackFetch, Never>) in
            session.dataTask(with: request) { data, response, error in
                guard let http = response as? HTTPURLResponse else {
                    resumer.resume(returning: .failed(error.map { ($0 as NSError).code } ?? 0))
                    return
                }
                var fields: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    if let key = key as? String, let value = value as? String {
                        fields[key] = value
                    }
                }
                resumer.resume(returning: .answered(LoopbackAnswer(status: http.statusCode, headerFields: fields, body: data ?? Data())))
            }.resume()
        }
    }

    /// Whether `url` is http or https on a loopback host.
    package static func isLoopback(_ url: URL) -> Bool {
        guard url.scheme == "http" || url.scheme == "https", let host = url.host(percentEncoded: false)?.lowercased() else {
            return false
        }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }
}

/// What one loopback fetch gave.
package enum LoopbackFetch: Sendable, Equatable {
    /// The server answered.
    case answered(LoopbackAnswer)
    /// The URL is not a loopback address; nothing was sent.
    case refused
    /// The exchange failed with this URL loading error code.
    case failed(Int)
}

/// One answer, as the server wrote it.
package struct LoopbackAnswer: Sendable, Equatable {
    /// The status code.
    package let status: Int
    /// The header fields.
    package let headerFields: [String: String]
    /// The body.
    package let body: Data

    /// An answer of these parts.
    package init(status: Int, headerFields: [String: String], body: Data) {
        self.status = status
        self.headerFields = headerFields
        self.body = body
    }

    /// The header field `name`, compared without regard to case.
    package func field(_ name: String) -> String? {
        headerFields.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// Hands every redirect back instead of following it.
private final class RedirectsHandedBack: NSObject, URLSessionTaskDelegate, Sendable {
    /// Returns the redirect answer to the fetch.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
