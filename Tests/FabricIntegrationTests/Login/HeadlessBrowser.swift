import FabricAccount
import FabricTestHarness
import Foundation
import Synchronization

/// The browser stand-in of ES 1.13.4 for tuwunel's native OAuth pages: it opens an authorisation URL, submits
/// the native login form as a registered user, approves the client on the approval page, and returns the
/// callback URL the final page links to (the custom-scheme redirect a real browser would hand to Fabric).
///
/// The harness's own `HeadlessBrowser` and FabricTestDoubles' `TestBrowser` are not written yet, so this suite
/// carries both. It follows tuwunel's documented flow (`docs/authentication/oidc-server.md`): `authorize`
/// redirects to `/_tuwunel/oidc/native`, whose form posts back and redirects (303) to `/_tuwunel/oidc/_complete`,
/// whose approval form's `approve` button mints the code.
///
/// Legacy SSO runs the same pages one hop further (ES 1.13.1, two instances): the broker's
/// `/login/sso/redirect` redirects to the upstream's `authorize`, the upstream's final page links to the broker's
/// callback, and that callback redirects to `<bundle id>:/sso/callback?loginToken=`. So the browser follows
/// redirects itself, posts the forms to the origin of the page that shows them, and keeps its own cookie jar:
/// tuwunel's grant cookie is `Secure`, and like a real browser on a loopback address (a potentially trustworthy
/// origin) it is kept and sent over plain HTTP, which URLSession's jar would not do.
struct HeadlessBrowser: Sendable {
    /// The most redirects one navigation follows.
    private static let redirectLimit = 10
    /// The browser's own session: no cookie handling, no redirects followed, nothing cached.
    private let session: URLSession
    /// The browser's cookies.
    private let jar = CookieJar()

    /// A browser with a fresh cookie jar.
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: RedirectRefusal(), delegateQueue: nil)
    }

    /// Completes the authorisation at `url` as `username` and returns the callback URL.
    func authorize(_ url: URL, username: String, password: String) async throws -> URL {
        let login = try await page(URLRequest(url: url))
        let origin = try Self.origin(of: login.url)
        let afterLogin = try await page(
            Self.form(
                to: origin.appending(path: "/_tuwunel/oidc/native"),
                fields: Self.hiddenFields(in: login.body) + [FormField("username", username), FormField("password", password)]))
        let final =
            afterLogin.body.contains(#"value="approve""#)
            ? try await page(
                Self.form(
                    to: origin.appending(path: "/_tuwunel/oidc/_complete"),
                    fields: Self.hiddenFields(in: afterLogin.body) + [FormField("action", "approve")]))
            : afterLogin
        guard let link = Self.continueLink(in: final.body) else {
            throw BrowserFailure.noCallbackLink(final.body)
        }
        return try await callback(behind: link)
    }

    /// The app callback `link` leads to: the link itself when it already names the app (OAuth), else where loading
    /// it ends (legacy SSO: the broker's callback redirects to the app).
    private func callback(behind link: URL) async throws -> URL {
        guard Self.isWeb(link) else {
            return link
        }
        switch try await load(URLRequest(url: link)) {
        case .appCallback(let callback): return callback
        case .page(let page): throw BrowserFailure.noCallbackLink(page.body)
        }
    }

    /// Loads `request` and returns the page it ends on.
    private func page(_ request: URLRequest) async throws -> LoadedPage {
        switch try await load(request) {
        case .page(let page): return page
        case .appCallback(let callback): throw BrowserFailure.unexpectedCallback(callback)
        }
    }

    /// Loads `first`, following redirects with the jar's cookies until a page answers or a redirect leaves the web
    /// for the app.
    private func load(_ first: URLRequest) async throws -> Landing {
        var request = first
        for _ in 0..<Self.redirectLimit {
            guard let url = request.url else {
                throw BrowserFailure.noURL
            }
            if let cookies = jar.header(for: url) {
                request.setValue(cookies, forHTTPHeaderField: "Cookie")
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw BrowserFailure.status(nil, String(decoding: data, as: UTF8.self))
            }
            jar.store(from: http, for: url)
            if (300..<400).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location") {
                guard let next = URL(string: location, relativeTo: url)?.absoluteURL else {
                    throw BrowserFailure.badLocation(location)
                }
                guard Self.isWeb(next) else {
                    return .appCallback(next)
                }
                request = Self.redirected(request, to: next, status: http.statusCode)
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw BrowserFailure.status(http.statusCode, String(decoding: data, as: UTF8.self))
            }
            return .page(LoadedPage(url: url, body: String(decoding: data, as: UTF8.self)))
        }
        throw BrowserFailure.tooManyRedirects(first.url)
    }

    /// The request a redirect asks for: 307 and 308 repeat the method and body, the others become a plain `GET`.
    private static func redirected(_ request: URLRequest, to url: URL, status: Int) -> URLRequest {
        guard status == 307 || status == 308 else {
            return URLRequest(url: url)
        }
        var repeated = request
        repeated.url = url
        repeated.setValue(nil, forHTTPHeaderField: "Cookie")
        return repeated
    }

    /// Whether `url` is a web address the browser loads, rather than the app's callback.
    private static func isWeb(_ url: URL) -> Bool {
        url.scheme == "http" || url.scheme == "https"
    }

    /// A form submission of `fields` to `url`.
    private static func form(to url: URL, fields: [FormField]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { "\(encode($0.name))=\(encode($0.value))" }.joined(separator: "&").utf8)
        return request
    }

    /// Form encoding of one value.
    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? text
    }

    /// The hidden inputs of the page's form, unescaped.
    private static func hiddenFields(in page: String) -> [FormField] {
        page.matches(of: /<input type="hidden" name="([^"]+)" value="([^"]*)">/).map {
            FormField(String($0.output.1), unescape(String($0.output.2)))
        }
    }

    /// The target of the page's "Continue" link: the callback.
    private static func continueLink(in page: String) -> URL? {
        page.firstMatch(of: /<a href="([^"]+)">Continue<\/a>/).flatMap { URL(string: unescape(String($0.output.1))) }
    }

    /// Undoes tuwunel's HTML escaping (`&`, `<`, `>`, `"`, `'`, backtick).
    private static func unescape(_ text: String) -> String {
        text.replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&quot;", with: "\"")
            .replacing("&#x27;", with: "'").replacing("&#x60;", with: "`").replacing("&amp;", with: "&")
    }

    /// `scheme://host:port` of `url`.
    private static func origin(of url: URL) throws -> URL {
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host()
        components.port = url.port
        guard let origin = components.url else {
            throw BrowserFailure.noOrigin(url)
        }
        return origin
    }
}

/// Where a navigation ended.
private enum Landing {
    /// A page answered.
    case page(LoadedPage)
    /// A redirect left the web for the app: the callback a real browser hands to Fabric.
    case appCallback(URL)
}

/// A page the browser shows.
private struct LoadedPage {
    /// The address it was loaded from, after redirects.
    let url: URL
    /// Its HTML.
    let body: String
}

/// Refuses every redirect, so the browser sees each answer and follows it with its own cookies.
private final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    /// Hands the redirect answer back instead of following it.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// The browser's cookies, matched by host and path (never by port, like a browser) and sent whether or not they are
/// `Secure`, since the instances answer on loopback.
private final class CookieJar: Sendable {
    /// The cookies kept.
    private let cookies = Mutex<[StoredCookie]>([])

    /// Keeps the cookies `response` sets and drops those it expires.
    func store(from response: HTTPURLResponse, for url: URL) {
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { fields, field in
            if let name = field.key as? String, let value = field.value as? String {
                fields[name] = value
            }
        }
        let now = Date.now
        let received = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        cookies.withLock { kept in
            for cookie in received {
                let stored = StoredCookie(
                    name: cookie.name, value: cookie.value, host: cookie.domain.trimmingPrefix(".").lowercased(), path: cookie.path)
                kept.removeAll { $0.name == stored.name && $0.host == stored.host && $0.path == stored.path }
                if let expiry = cookie.expiresDate, expiry <= now {
                    continue
                }
                kept.append(stored)
            }
        }
    }

    /// The `Cookie` header for a request to `url`, or `nil` when no cookie applies.
    func header(for url: URL) -> String? {
        let host = url.host()?.lowercased() ?? ""
        let path = url.path().isEmpty ? "/" : url.path()
        let matching = cookies.withLock { kept in
            kept.filter { $0.host == host && path.hasPrefix($0.path) }
        }
        return matching.isEmpty ? nil : matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}

/// One kept cookie.
private struct StoredCookie: Sendable {
    /// The name.
    let name: String
    /// The value.
    let value: String
    /// The host it belongs to.
    let host: String
    /// The path prefix it applies to.
    let path: String
}

/// One field of a submitted form.
private struct FormField {
    /// The field name.
    let name: String
    /// The value.
    let value: String

    /// A field.
    init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

/// Why the headless browser could not finish.
enum BrowserFailure: Error {
    /// A page answered with this status.
    case status(Int?, String)
    /// The last page had no Continue link, or the link led to a page instead of the app.
    case noCallbackLink(String)
    /// The URL has no origin.
    case noOrigin(URL)
    /// A request had no URL.
    case noURL
    /// A redirect named a location that is not a URL.
    case badLocation(String)
    /// A navigation that should show a page went to the app.
    case unexpectedCallback(URL)
    /// A navigation from this URL redirected more often than any of tuwunel's flows does.
    case tooManyRedirects(URL?)
}

/// FabricAccount's `WebAuthenticator` over the headless browser, signing in as one user. A test can queue
/// callbacks to hand back before the real flow runs (a stale or duplicated redirect), and reads every request
/// presented and every callback the real flow produced.
@MainActor
final class TestBrowser: WebAuthenticator {
    /// The browser.
    private let browser = HeadlessBrowser()
    /// The user's local part.
    private let username: String
    /// The user's password.
    private let password: String
    /// Callbacks handed back, one per presentation, before the real flow runs.
    private var queued: [URL] = []
    /// The requests presented.
    private(set) var presented: [WebAuthRequest] = []
    /// The callbacks the real flow produced.
    private(set) var produced: [URL] = []
    /// Why real flows failed, for a test's failure message.
    private(set) var failures: [String] = []

    /// A browser signing in as `username` with `password`.
    init(username: String, password: String) {
        self.username = username
        self.password = password
    }

    /// Hands `callback` back for the next presentation instead of running the flow.
    func queue(_ callback: URL) {
        queued.append(callback)
    }

    /// Presents the request: a queued callback, or the real authorisation as the user.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        presented.append(request)
        guard queued.isEmpty else {
            return .callback(queued.removeFirst())
        }
        do {
            let callback = try await browser.authorize(request.url, username: username, password: password)
            produced.append(callback)
            return .callback(callback)
        } catch {
            failures.append(String(describing: error))
            throw .systemFailure(code: -1)
        }
    }
}
