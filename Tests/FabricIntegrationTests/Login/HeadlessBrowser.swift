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
struct HeadlessBrowser: Sendable {
    /// The browser's own session: cookies kept, redirects followed, nothing cached.
    private let session: URLSession

    /// A browser with a fresh cookie jar.
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = HTTPCookieStorage()
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    /// Completes the authorisation at `url` as `username` and returns the callback URL.
    func authorize(_ url: URL, username: String, password: String) async throws -> URL {
        let login = try await page(URLRequest(url: url))
        let origin = try Self.origin(of: url)
        let afterLogin = try await page(
            Self.form(
                to: origin.appending(path: "/_tuwunel/oidc/native"),
                fields: Self.hiddenFields(in: login) + [FormField("username", username), FormField("password", password)]))
        let final =
            afterLogin.contains(#"value="approve""#)
            ? try await page(
                Self.form(
                    to: origin.appending(path: "/_tuwunel/oidc/_complete"),
                    fields: Self.hiddenFields(in: afterLogin) + [FormField("action", "approve")]))
            : afterLogin
        guard let callback = Self.continueLink(in: final) else {
            throw BrowserFailure.noCallbackLink(final)
        }
        return callback
    }

    /// Loads `request` and returns the body of the page it ends on.
    private func page(_ request: URLRequest) async throws -> String {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BrowserFailure.status((response as? HTTPURLResponse)?.statusCode, String(decoding: data, as: UTF8.self))
        }
        return String(decoding: data, as: UTF8.self)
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
    /// The last page had no Continue link.
    case noCallbackLink(String)
    /// The URL has no origin.
    case noOrigin(URL)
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
