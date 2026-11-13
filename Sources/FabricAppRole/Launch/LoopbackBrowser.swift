package import FabricAccount
internal import FabricCore
internal import FabricNet
internal import FabricPresentation
package import FabricUI
package import Foundation
internal import os

/// A suite bundle's stand-in for the system browser session (`AppBrowser.loopback`): the acceptance runner's way to
/// sign in through OAuth and single sign-on without opening a browser, which on a Mac opens the default browser in the
/// person's own profile. Only a suite bundle selects it (`AppLaunchOptions`); production always opens the system's.
///
/// It is a `WebAuthSessionStarting`, the seam under the shipping `SystemWebAuthenticator`, so everything on both sides of
/// it is the shipping code: the methods offered, the address built (attempt identifier, state, PKCE), the callback's
/// reading and the token exchange. It stands in for the session and the person in it: it loads the address over HTTP
/// (`LoopbackPageFetcher`, loopback hosts only), follows the redirects with its own cookies (kept by host on any port,
/// `Secure` ones over plain http too, as browsers keep them for loopback), continues as `account` on the stand-in
/// identity provider's account chooser (`Tests/Peers/sso/identity_provider.py`), approves on tuwunel's OAuth approval
/// page, follows its Continue link, and hands back the first address of the request's callback scheme, as the system
/// session does. A page it cannot go on from (an error, a provider without the account) ends the session as the person
/// closing it would; a session whose completion is the dismissal ends that way at once.
///
/// ```swift
/// let parts = InterfaceParts.production(recording: recording, frames: frames, time: time, devices: options.devices, browser: options.browser)
/// ```
package final class LoopbackBrowser: WebAuthSessionStarting {
    /// The most loads one session makes.
    private static let loadLimit = 24
    /// The account to continue as on the provider's chooser.
    private let account: String
    /// The HTTP.
    private let fetcher = LoopbackPageFetcher()
    /// The session's walk.
    private let tasks = ModelTasks()
    /// The cookies of the browser's life, by host and path.
    private var cookies: [LoopbackCookie] = []

    /// A browser that continues as `account`.
    package init(account: String) {
        self.account = account
    }

    /// Starts walking `request`'s pages; `ended` gets the callback, or the person's close.
    package func start(_ request: WebAuthRequest, ended: @escaping @MainActor (WebAuthSessionEnd) -> Void) -> Bool {
        tasks.cancelAll()
        guard case .callback(let scheme, _) = request.completion else {
            tasks.spawn {
                ended(.closedByUser)
            }
            return true
        }
        tasks.spawn { [weak self] in
            guard let self else {
                return
            }
            let end = await self.walk(from: request.url, until: scheme)
            if !Task.isCancelled {
                ended(end)
            }
        }
        return true
    }

    /// Stops the walk; nothing more is reported.
    package func cancel() {
        tasks.cancelAll()
    }

    /// Loads pages from `start` until an address of `scheme`.
    private func walk(from start: URL, until scheme: String) async -> WebAuthSessionEnd {
        var next = URLRequest(url: start)
        for _ in 0..<Self.loadLimit {
            guard !Task.isCancelled, let url = next.url else {
                return .closedByUser
            }
            if url.scheme?.lowercased() == scheme.lowercased() {
                return .callback(url)
            }
            if let header = cookieHeader(for: url) {
                next.setValue(header, forHTTPHeaderField: "Cookie")
            }
            let page: LoopbackAnswer
            switch await fetcher.fetch(next) {
            case .answered(let answer):
                page = answer
            case .refused:
                Log.identity.error("the loopback browser refused a page that is not on loopback")
                return .closedByUser
            case .failed(let code):
                Log.identity.error("the loopback browser could not load a page: \(code, privacy: .public)")
                return .closedByUser
            }
            keep(cookiesOf: page, for: url)
            if (300..<400).contains(page.status), let location = page.field("Location"),
                let target = URL(string: location, relativeTo: url)?.absoluteURL
            {
                next = URLRequest(url: target)
                continue
            }
            let body = String(decoding: page.body, as: UTF8.self)
            guard (200..<300).contains(page.status), let following = following(body, at: url) else {
                Log.identity.notice("the loopback browser stopped on a page: status \(page.status, privacy: .public)")
                return .closedByUser
            }
            next = following
        }
        return .closedByUser
    }

    /// What the person does on `body`: the account's button on the provider's chooser, Approve on tuwunel's approval
    /// page, or the Continue link; `nil` on any other page.
    private func following(_ body: String, at url: URL) -> URLRequest? {
        if body.contains(#"<meta name="fabric-stand-in" content="identity-provider">"#) {
            guard let form = LoopbackForms.forms(in: body).first(where: { $0.fields.contains(LoopbackFormField(name: "account", value: account)) }),
                let button = form.button
            else {
                return nil
            }
            return LoopbackForms.submission(of: form.fields + [button], to: form.action, from: url)
        }
        if body.contains("<h1>Authorize application</h1>"), let form = LoopbackForms.forms(in: body).first {
            return LoopbackForms.submission(of: form.fields + [LoopbackFormField(name: "action", value: "approve")], to: form.action, from: url)
        }
        return LoopbackForms.continueLink(in: body).map { URLRequest(url: $0) }
    }

    /// Keeps the cookies `page` sets for `url`; one set empty (tuwunel's removal of its grant cookie) is dropped.
    private func keep(cookiesOf page: LoopbackAnswer, for url: URL) {
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: page.headerFields, for: url) {
            let host = String(cookie.domain.trimmingPrefix(".")).lowercased()
            cookies.removeAll { $0.name == cookie.name && $0.host == host && $0.path == cookie.path }
            if cookie.value.isEmpty {
                continue
            }
            cookies.append(LoopbackCookie(name: cookie.name, value: cookie.value, host: host, path: cookie.path))
        }
    }

    /// The `Cookie` header for `url`.
    private func cookieHeader(for url: URL) -> String? {
        let host = url.host(percentEncoded: false)?.lowercased() ?? ""
        let path = url.path().isEmpty ? "/" : url.path()
        let matching = cookies.filter { $0.host == host && path.hasPrefix($0.path) }
        return matching.isEmpty ? nil : matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}

extension AppBrowser {
    /// The browser session this choice opens.
    func sessionStarter() -> any WebAuthSessionStarting {
        switch self {
        case .system: SystemWebAuthSessionStarter()
        case .loopback(let account): LoopbackBrowser(account: account)
        }
    }
}

/// One cookie the loopback browser keeps.
nonisolated struct LoopbackCookie: Sendable, Equatable {
    /// The name.
    let name: String
    /// The value.
    let value: String
    /// The host, without a port.
    let host: String
    /// The path prefix.
    let path: String
}

/// One field of a form submission.
nonisolated package struct LoopbackFormField: Sendable, Equatable {
    /// The name.
    package let name: String
    /// The value.
    package let value: String

    /// A field of these parts.
    package init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// One form of a page.
nonisolated package struct LoopbackForm: Sendable, Equatable {
    /// Where it posts.
    package let action: String
    /// Its hidden fields.
    package let fields: [LoopbackFormField]
    /// Its first submit button.
    package let button: LoopbackFormField?
}

/// The markup the loopback browser reads: the stand-in provider's and tuwunel's forms and tuwunel's Continue link.
nonisolated package enum LoopbackForms {
    /// The `post` forms of `page`.
    package static func forms(in page: String) -> [LoopbackForm] {
        var forms: [LoopbackForm] = []
        for match in page.matches(of: formPattern) {
            let inner = String(match.output.2)
            forms.append(LoopbackForm(action: unescape(String(match.output.1)), fields: hiddenFields(in: inner), button: submitButton(in: inner)))
        }
        return forms
    }

    /// The target of the page's Continue link.
    package static func continueLink(in page: String) -> URL? {
        for anchor in page.matches(of: anchorPattern) where anchor.output.2.contains("Continue") {
            if let href = String(anchor.output.1).firstMatch(of: hrefPattern) {
                return URL(string: unescape(String(href.output.1)))
            }
        }
        return nil
    }

    /// A form POST of `fields` to `action`, resolved against `page`.
    static func submission(of fields: [LoopbackFormField], to action: String, from page: URL) -> URLRequest {
        var request = URLRequest(url: URL(string: action, relativeTo: page)?.absoluteURL ?? page)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { "\(encode($0.name))=\(encode($0.value))" }.joined(separator: "&").utf8)
        return request
    }

    /// A form: its action and inner markup.
    private static var formPattern: Regex<(Substring, Substring, Substring)> {
        /<form method="(?:post|POST)" action="([^"]+)">(.*?)<\/form>/.dotMatchesNewlines()
    }

    /// A hidden input.
    private static var hiddenPattern: Regex<(Substring, Substring, Substring)> {
        /<input type="hidden" name="([^"]+)" value="([^"]*)">/
    }

    /// A submit button.
    private static var buttonPattern: Regex<(Substring, Substring, Substring)> {
        /<button type="submit" name="([^"]+)" value="([^"]+)"/
    }

    /// A link: its attributes and its content (tuwunel writes `<a href="...">Continue</a>`; a homeserver's confirmation
    /// page may give the link more attributes or a button inside).
    private static var anchorPattern: Regex<(Substring, Substring, Substring)> {
        /<a\b([^>]*)>(.*?)<\/a>/.dotMatchesNewlines()
    }

    /// The `href` of a link's attributes.
    private static var hrefPattern: Regex<(Substring, Substring)> {
        /href="([^"]+)"/
    }

    /// The hidden inputs of a form's markup.
    private static func hiddenFields(in markup: String) -> [LoopbackFormField] {
        var fields: [LoopbackFormField] = []
        for match in markup.matches(of: hiddenPattern) {
            fields.append(LoopbackFormField(name: String(match.output.1), value: unescape(String(match.output.2))))
        }
        return fields
    }

    /// The first submit button of a form's markup.
    private static func submitButton(in markup: String) -> LoopbackFormField? {
        guard let match = markup.firstMatch(of: buttonPattern) else {
            return nil
        }
        return LoopbackFormField(name: String(match.output.1), value: String(match.output.2))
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
}
