package import Foundation
internal import Synchronization

/// The browser of a test's sign-in sheet: it opens the address Fabric hands the system sheet, follows the homeserver's
/// redirects with its own cookies, makes the person's choice on the stand-in provider's account chooser
/// (`StandInIdentityProvider`) and on tuwunel's OAuth approval page, and returns where the flow ended: the app callback
/// a real sheet hands back to Fabric, or the page it stopped on.
///
/// It stands in for `ASWebAuthenticationSession` and the person in it, nothing else: every page and redirect is the
/// homeserver's or the provider's own, and the callback is what the server built. It is weaker than the sheet in two
/// ways a test names where they matter: it runs no script and it submits forms by their markup, so a page that needs
/// JavaScript would pass here and fail in the sheet; and it keeps tuwunel's `Secure` grant cookie over plain http on
/// loopback, as Chrome and Firefox do for a potentially trustworthy origin (whether the system sheet does is the
/// real-bundle row's to show).
///
/// ```swift
/// let browser = StandInBrowser()
/// guard case .callback(let url) = try await browser.run(request.url, choosing: .account(ada)) else { ... }
/// ```
package final class StandInBrowser: Sendable {
    /// The most navigations one run follows.
    private static let navigationLimit = 16
    /// The browser's session: no cookie handling, no redirects followed, nothing cached.
    private let session: URLSession
    /// The cookies kept, by host (any port, as browsers keep them) and path.
    private let cookies = Mutex<[KeptCookie]>([])
    /// Every address loaded, in order.
    private let visited = Mutex<[URL]>([])

    /// A browser with no cookies.
    package init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: RedirectsReturned(), delegateQueue: nil)
    }

    /// The addresses loaded so far, in order.
    package var history: [URL] {
        visited.withLock { $0 }
    }

    /// Opens `url` and goes through the pages as the person would: on the provider's account chooser `choice`, on
    /// tuwunel's approval page `approval`, then Continue. Returns the app callback the flow redirected to, or the page it
    /// stopped on (an error page, or the approval page's refusal).
    package func run(_ url: URL, choosing choice: ProviderChoice, approval: ApprovalChoice = .approve) async throws(BrowserFailure) -> BrowserLanding {
        var next = URLRequest(url: url)
        for _ in 0..<Self.navigationLimit {
            let landing = try await load(next)
            guard case .page(let status, let at, let body) = landing else {
                return landing
            }
            if body.contains(Self.standInMarker) {
                next = try Self.choose(choice, on: body, at: at)
            } else if Self.approvalMarkers.contains(where: body.contains), body.contains(#"value="approve""#) {
                next = try Self.approve(approval, on: body, at: at)
            } else if let link = Self.continueLink(in: body) {
                guard Self.isWeb(link) else {
                    return .callback(link)
                }
                next = URLRequest(url: link)
            } else {
                return .page(status: status, url: at, body: body)
            }
        }
        throw .tooManyNavigations(url)
    }

    /// Loads `first`, following redirects with the kept cookies, until a page answers or a redirect leaves the web.
    private func load(_ first: URLRequest) async throws(BrowserFailure) -> BrowserLanding {
        var request = first
        for _ in 0..<Self.navigationLimit {
            guard let url = request.url else {
                throw .noAddress
            }
            visited.withLock { $0.append(url) }
            if let header = cookieHeader(for: url) {
                request.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw .unreachable(url, "\(error)")
            }
            guard let http = response as? HTTPURLResponse else {
                throw .unreachable(url, "not an HTTP answer")
            }
            keep(cookiesOf: http, for: url)
            if (300..<400).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location") {
                guard let target = URL(string: location, relativeTo: url)?.absoluteURL else {
                    throw .badLocation(location)
                }
                guard Self.isWeb(target) else {
                    return .callback(target)
                }
                request = URLRequest(url: target)
                continue
            }
            return .page(status: http.statusCode, url: url, body: String(decoding: data, as: UTF8.self))
        }
        throw .tooManyNavigations(first.url)
    }

    // MARK: Pages

    /// The marker of the stand-in provider's pages.
    private static let standInMarker = #"<meta name="fabric-stand-in" content="identity-provider">"#
    /// The headings of tuwunel's approval pages: the OAuth authorisation's, and the device grant's (RFC 8628), which the
    /// person reaches from the code's verification address on their other device. Both are one form of hidden fields
    /// with an Approve and a Deny button named `action`.
    private static let approvalMarkers = ["<h1>Authorize application</h1>", "<h1>Authorize device</h1>"]

    /// The submission of the account chooser's form for `choice`.
    private static func choose(_ choice: ProviderChoice, on page: String, at url: URL) throws(BrowserFailure) -> URLRequest {
        let forms = forms(in: page)
        let chosen: PageForm? =
            switch choice {
            case .account(let account):
                forms.first { form in form.fields.contains { $0.name == "account" && $0.value == account.subject } }
            case .cancel:
                forms.first { $0.button?.value == "deny" }
            }
        guard let chosen, let button = chosen.button else {
            throw .noSuchChoice(String(describing: choice), page)
        }
        return submission(of: chosen.fields + [button], to: chosen.action, from: url)
    }

    /// The submission of tuwunel's approval form with `approval`'s button.
    private static func approve(_ approval: ApprovalChoice, on page: String, at url: URL) throws(BrowserFailure) -> URLRequest {
        guard let form = forms(in: page).first else {
            throw .noSuchChoice("approval form", page)
        }
        let action: String =
            switch approval {
            case .approve: "approve"
            case .deny: "deny"
            }
        return submission(of: form.fields + [FormField(name: "action", value: action)], to: form.action, from: url)
    }

    /// The forms of `page`: each one's action, hidden fields and submit button.
    private static func forms(in page: String) -> [PageForm] {
        var forms: [PageForm] = []
        for match in page.matches(of: formPattern) {
            let inner = String(match.output.2)
            forms.append(PageForm(action: unescape(String(match.output.1)), fields: hiddenFields(in: inner), button: submitButton(in: inner)))
        }
        return forms
    }

    /// A form: its action and its inner markup.
    private static var formPattern: Regex<(Substring, Substring, Substring)> { /<form method="(?:post|POST)" action="([^"]+)">(.*?)<\/form>/.dotMatchesNewlines() }
    /// A hidden input: its name and value.
    private static var hiddenPattern: Regex<(Substring, Substring, Substring)> { /<input type="hidden" name="([^"]+)" value="([^"]*)">/ }
    /// A submit button: its name and value.
    private static var buttonPattern: Regex<(Substring, Substring, Substring)> { /<button type="submit" name="([^"]+)" value="([^"]+)"/ }

    /// The hidden inputs of a form's markup, unescaped.
    private static func hiddenFields(in markup: String) -> [FormField] {
        var fields: [FormField] = []
        for match in markup.matches(of: hiddenPattern) {
            fields.append(FormField(name: String(match.output.1), value: unescape(String(match.output.2))))
        }
        return fields
    }

    /// The first submit button of a form's markup.
    private static func submitButton(in markup: String) -> FormField? {
        guard let match = markup.firstMatch(of: buttonPattern) else {
            return nil
        }
        return FormField(name: String(match.output.1), value: String(match.output.2))
    }

    /// The target of a page's Continue link (tuwunel's interstitial before a custom-scheme callback).
    private static func continueLink(in page: String) -> URL? {
        for anchor in page.matches(of: anchorPattern) where anchor.output.2.contains("Continue") {
            if let href = String(anchor.output.1).firstMatch(of: hrefPattern) {
                return URL(string: unescape(String(href.output.1)))
            }
        }
        return nil
    }

    /// A link: its attributes and its content (tuwunel writes `<a href="...">Continue</a>`; a homeserver's confirmation
    /// page may give the link more attributes or a button inside).
    private static var anchorPattern: Regex<(Substring, Substring, Substring)> { /<a\b([^>]*)>(.*?)<\/a>/.dotMatchesNewlines() }
    /// The `href` of a link's attributes.
    private static var hrefPattern: Regex<(Substring, Substring)> { /href="([^"]+)"/ }

    /// A form POST of `fields` to `action`, resolved against `page`.
    private static func submission(of fields: [FormField], to action: String, from page: URL) -> URLRequest {
        var request = URLRequest(url: URL(string: action, relativeTo: page)?.absoluteURL ?? page)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { "\(encode($0.name))=\(encode($0.value))" }.joined(separator: "&").utf8)
        return request
    }

    /// Form encoding of one value.
    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"))
            ?? text
    }

    /// Undoes HTML escaping of an attribute.
    private static func unescape(_ text: String) -> String {
        text.replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&quot;", with: "\"").replacing("&#x27;", with: "'")
            .replacing("&#39;", with: "'").replacing("&#x60;", with: "`").replacing("&amp;", with: "&")
    }

    /// Whether `url` is a web address the browser loads, rather than an app's callback.
    private static func isWeb(_ url: URL) -> Bool {
        url.scheme == "http" || url.scheme == "https"
    }

    // MARK: Cookies

    /// Keeps the cookies `response` sets for `url`; one set empty (tuwunel's removal of its grant cookie) is dropped.
    private func keep(cookiesOf response: HTTPURLResponse, for url: URL) {
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                fields[key] = value
            }
        }
        let received = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        cookies.withLock { kept in
            for cookie in received {
                let host = cookie.domain.trimmingPrefix(".").lowercased()
                kept.removeAll { $0.name == cookie.name && $0.host == host && $0.path == cookie.path }
                if cookie.value.isEmpty {
                    continue
                }
                kept.append(KeptCookie(name: cookie.name, value: cookie.value, host: host, path: cookie.path))
            }
        }
    }

    /// The `Cookie` header for `url`: every kept cookie of its host (any port) whose path prefixes the URL's.
    private func cookieHeader(for url: URL) -> String? {
        let host = url.host()?.lowercased() ?? ""
        let path = url.path().isEmpty ? "/" : url.path()
        let matching = cookies.withLock { kept in kept.filter { $0.host == host && path.hasPrefix($0.path) } }
        return matching.isEmpty ? nil : matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}

/// The person's choice on the stand-in provider's account chooser.
package enum ProviderChoice: Sendable, Equatable {
    /// Continue as this account.
    case account(StandInAccount)
    /// Cancel: the provider redirects back with `access_denied`.
    case cancel
}

/// The person's choice on tuwunel's OAuth approval page.
package enum ApprovalChoice: Sendable, Equatable {
    /// Approve.
    case approve
    /// Deny: tuwunel shows its refusal page and never redirects to the app.
    case deny
}

/// Where a browser run ended.
package enum BrowserLanding: Sendable, Equatable {
    /// The flow redirected to this app callback, which the sheet hands to Fabric.
    case callback(URL)
    /// The flow stopped on this page.
    case page(status: Int, url: URL, body: String)
}

/// Why a browser run could not go on.
package enum BrowserFailure: Error, Sendable, Equatable {
    /// A request had no address.
    case noAddress
    /// An address could not be loaded.
    case unreachable(URL, String)
    /// A redirect named an address that is not a URL.
    case badLocation(String)
    /// The run followed too many navigations from this address.
    case tooManyNavigations(URL?)
    /// The page offered no form or button for the choice.
    case noSuchChoice(String, String)
}

/// One field of a form submission.
private struct FormField: Sendable {
    /// Its name.
    let name: String
    /// Its value.
    let value: String
}

/// One form of a page.
private struct PageForm: Sendable {
    /// Where it posts.
    let action: String
    /// Its hidden fields.
    let fields: [FormField]
    /// Its submit button's name and value.
    let button: FormField?
}

/// One kept cookie.
private struct KeptCookie: Sendable {
    /// The name.
    let name: String
    /// The value.
    let value: String
    /// The host, without port.
    let host: String
    /// The path prefix.
    let path: String
}

/// Hands every redirect back instead of following it, so the browser follows it with its own cookies.
private final class RedirectsReturned: NSObject, URLSessionTaskDelegate, Sendable {
    /// Returns the redirect answer.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
