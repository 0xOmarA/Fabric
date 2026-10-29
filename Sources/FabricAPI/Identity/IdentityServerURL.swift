package import FabricCore
package import FabricJSON
package import Foundation

/// An identity server's base URL (ES 1.2.8): an absolute `https` URL with a host and no query, fragment or
/// credentials, without a trailing slash.
///
/// identity-service-api.md:37-39 says "HTTPS is required for communication", so plain `http` is refused even for a
/// loopback or private host, which `HomeserverURL` admits for a homeserver (N11). Every identity request goes to
/// `baseText` plus its family prefix, and `serverName` (host and port) is what the homeserver requests that name the
/// identity server put in their `id_server` member (`bind3PID`, `invite_3pid`, `unbind3pidFromAccount`).
///
/// ```swift
/// let server = try IdentityServerURL(validating: "https://vector.im/")
/// server.baseText    // "https://vector.im"
/// server.serverName  // "vector.im"
/// ```
package struct IdentityServerURL: Sendable, Hashable {
    /// The normalised URL.
    package let url: URL
    /// The host, with the port when the URL names one: the `id_server` value.
    package let serverName: String

    /// Validates `text` as an identity server base URL: whitespace around it is dropped, the scheme and host are
    /// lower-cased, and a trailing slash is dropped.
    package init(validating text: String) throws(IdentityServerURLError) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased(),
            let host = components.host?.lowercased(), !host.isEmpty
        else {
            throw .malformed
        }
        guard components.query == nil, components.fragment == nil, components.user == nil, components.password == nil
        else {
            throw .malformed
        }
        guard scheme == "https" else {
            throw .notHTTPS
        }
        var normalised = components
        normalised.scheme = scheme
        normalised.host = host
        normalised.path = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        guard let url = normalised.url else {
            throw .malformed
        }
        self.url = url
        serverName = components.port.map { "\(host):\($0)" } ?? host
    }

    /// The URL text without a trailing slash: what identity request targets are appended to.
    package var baseText: String {
        let text = url.absoluteString
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }
}

/// Persisted and written to `m.identity_server` as the URL text (`base_url`).
extension IdentityServerURL: JSONCodable {
    /// Decodes the URL text, validating it again.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.string()
        do {
            try self.init(validating: text)
        } catch {
            throw JSONDecodingError(path: [], failure: .constraint(JSONConstraintViolation(rule: "identityServerUrl.\(error)")))
        }
    }

    /// Encodes the URL text.
    package func jsonValue() -> JSONValue {
        .string(baseText)
    }
}

/// Why an identity server URL was refused.
package enum IdentityServerURLError: Error, Sendable, Hashable {
    /// Not an absolute URL with a host, or it carries a query, fragment or credentials.
    case malformed
    /// A scheme other than `https`; identity servers are reached over HTTPS only.
    case notHTTPS
}

/// The target and credential of a request to an identity server (`RequestScope.identityServer`, ES 1.2.8, 1.3.7).
///
/// The requester is the account whose identity session made the request, or the sign-in sheet's discovery before any
/// account exists: pauses and slots are kept per scope, and the identity server is the one that account's selection
/// or that discovery names (A9: Fabric contacts only the user's homeserver, its identity server and its authorisation
/// server). Equality compares every member; the hash leaves the credential out, so the token never chooses a hash
/// bucket.
package struct IdentityServerScope: Sendable, Hashable {
    /// Who the request is made for.
    package let requester: IdentityRequester
    /// The identity server the request goes to.
    package let server: IdentityServerURL
    /// What authenticates the request at that server.
    package let credential: IdentityCredential

    /// A request of `requester` to `server` carrying `credential`.
    package init(requester: IdentityRequester, server: IdentityServerURL, credential: IdentityCredential) {
        self.requester = requester
        self.server = server
        self.credential = credential
    }

    /// Hashes the requester and the server only.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(requester)
        hasher.combine(server)
    }
}

/// Who an identity request is made for.
package enum IdentityRequester: Sendable, Hashable {
    /// Discovery before sign-in: the status check of the identity server a homeserver's `.well-known` declares.
    case discovery
    /// A signed-in account's identity session.
    case account(AccountKey)
    /// The logout journal's best-effort logout of an identity token after the account's store was wiped (EI 1.11).
    case logoutJournal
}

/// What authenticates an identity request.
package enum IdentityCredential: Sendable, Equatable {
    /// No token yet: the status check, `/versions`, `/terms` and `/account/register`, which need none.
    case anonymous
    /// The identity server's token, sent as `Authorization: Bearer` (never the deprecated `access_token` query).
    case token(IdentityAccessToken)
}
