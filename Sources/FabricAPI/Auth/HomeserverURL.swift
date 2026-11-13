package import FabricJSON
package import Foundation

/// A homeserver base URL with its transport security decided once (N11): `https`, or `http` to a host that
/// never leaves the local network, which the UI shows with a warning and the bundle allows through
/// `NSAllowsLocalNetworking`.
package enum HomeserverURL: Sendable, Hashable {
    /// `https`.
    case secure(URL)
    /// `http` to a loopback, private-range or `.local` host.
    case insecureLocal(URL)

    /// Validates a base URL typed by the user or named by `.well-known`: an absolute `http` or `https` URL
    /// with a host and no query or fragment. A trailing slash is dropped. Plain `http` to a public host is
    /// refused.
    package init(validating text: String) throws(HomeserverURLError) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased(),
            let host = components.host, !host.isEmpty
        else {
            throw .malformed
        }
        guard components.query == nil, components.fragment == nil, components.user == nil, components.password == nil
        else {
            throw .malformed
        }
        let path = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        var normalised = components
        normalised.path = path
        normalised.scheme = scheme
        guard let url = normalised.url else {
            throw .malformed
        }
        switch scheme {
        case "https":
            self = .secure(url)
        case "http":
            guard HostClassifier.isLocal(host: host) else {
                throw .insecurePublicHost
            }
            self = .insecureLocal(url)
        default:
            throw .unsupportedScheme(scheme)
        }
    }

    /// The URL.
    package var url: URL {
        switch self {
        case .secure(let url), .insecureLocal(let url): url
        }
    }

    /// The URL text without a trailing slash: what endpoint targets are appended to.
    package var baseText: String {
        let text = url.absoluteString
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }
}

/// Persisted as `{"kind": "secure" | "insecureLocal", "url": "<text>"}` in the account's profile (C58).
extension HomeserverURL: JSONCodable {
    /// Decodes the persisted form, validating the URL again.
    package init(json: JSONView) throws(JSONDecodingError) {
        let kind = try json.decode(String.self, at: "kind")
        let text = try json.decode(String.self, at: "url")
        let validated: HomeserverURL
        do {
            validated = try HomeserverURL(validating: text)
        } catch {
            throw JSONDecodingError(
                path: [.key("url")], failure: .constraint(JSONConstraintViolation(rule: "homeserverUrl.\(error)")))
        }
        switch (kind, validated) {
        case ("secure", .secure), ("insecureLocal", .insecureLocal):
            self = validated
        default:
            throw JSONDecodingError(
                path: [.key("kind")], failure: .constraint(JSONConstraintViolation(rule: "homeserverUrl.kind")))
        }
    }

    /// Encodes the persisted form.
    package func jsonValue() -> JSONValue {
        let kind =
            switch self {
            case .secure: "secure"
            case .insecureLocal: "insecureLocal"
            }
        return .object(
            JSONObject(members: [
                JSONObject.Member(key: "kind", value: .string(kind)),
                JSONObject.Member(key: "url", value: .string(url.absoluteString)),
            ]))
    }
}

/// Why a base URL was refused.
package enum HomeserverURLError: Error, Sendable, Hashable {
    /// Not an absolute URL with a host, or it carries a query, fragment or credentials.
    case malformed
    /// A scheme other than `http` and `https`.
    case unsupportedScheme(String)
    /// Plain `http` to a host outside the local network.
    case insecurePublicHost
}
