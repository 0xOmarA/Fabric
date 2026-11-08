/// Path prefix families; the media locator is the only producer of the media cases.
package enum APIBase: String, Sendable, Hashable, CaseIterable {
    /// `/_matrix/client` without version (`/versions`).
    case clientUnversioned
    /// `/_matrix/client/v1`.
    case clientV1
    /// `/_matrix/client/v3`.
    case clientV3
    /// `/_matrix/client/unstable`: MSC endpoints a server lists in `unstable_features` before it advertises the version
    /// that made them stable (only `GetRoomSummaryUnstable`).
    case clientUnstable
    /// The v1 media prefix (only `createContent`).
    case mediaV1
    /// The v3 media prefix (uploads, and legacy reads for pre-1.11 servers).
    case mediaV3
    /// `/.well-known/matrix`.
    case wellKnown
    /// `/_matrix/identity` without version on an identity server (`/versions` and the `/v2` status check).
    case identityUnversioned
    /// `/_matrix/identity/v2` on an identity server.
    case identityV2

    /// The literal prefix of every path of the family, without a trailing slash.
    package var prefix: String {
        switch self {
        case .clientUnversioned: "/_matrix/client"
        case .clientV1: "/_matrix/client/v1"
        case .clientV3: "/_matrix/client/v3"
        case .clientUnstable: "/_matrix/client/unstable"
        case .mediaV1: MediaPathPrefix.v1
        case .mediaV3: MediaPathPrefix.v3
        case .wellKnown: "/.well-known/matrix"
        case .identityUnversioned: "/_matrix/identity"
        case .identityV2: "/_matrix/identity/v2"
        }
    }

    /// Whether the family lives on an identity server rather than the homeserver (ES 1.2.8).
    package var isIdentityService: Bool {
        switch self {
        case .identityUnversioned, .identityV2: true
        case .clientUnversioned, .clientV1, .clientV3, .clientUnstable, .mediaV1, .mediaV3, .wellKnown: false
        }
    }
}

/// A path of literal and parameter segments. Parameters hold the raw value and are percent-encoded when
/// the path is rendered (RFC 3986 segment encoding), so `#`, `/`, `?`, `:` and non-ASCII characters in
/// identifiers never alter the path.
package struct EndpointPath: Sendable, Hashable {
    /// Prefix family.
    package let base: APIBase
    /// Segments after the prefix; an empty literal at the end renders the trailing slash some spec paths
    /// carry (`/pushrules/`).
    package let segments: [PathSegment]

    /// A path of `segments` under `base`.
    package init(base: APIBase, segments: [PathSegment]) {
        self.base = base
        self.segments = segments
    }

    /// The request-target path: the prefix, then every segment preceded by `/`, with parameters encoded.
    package var encoded: String {
        base.prefix + segments.map { "/" + $0.encoded }.joined()
    }
}

/// One path segment.
package enum PathSegment: Sendable, Hashable {
    /// A fixed segment from the spec.
    case literal(String)
    /// A parameter value, percent-encoded when the path is rendered.
    case parameter(String)

    /// The segment as it appears in the request target.
    package var encoded: String {
        switch self {
        case .literal(let text): text
        case .parameter(let value): PercentEncoding.encode(value)
        }
    }
}

/// An absolute endpoint address taken from persisted authorisation-server metadata (the four OAuth
/// endpoints, which are not under the homeserver's prefixes).
package struct EndpointURL: Sendable, Hashable {
    /// The absolute `http` or `https` URL with a host.
    package let text: String

    /// Validates an absolute URL text.
    package init(_ text: String) throws(EndpointURLError) {
        guard let separator = text.firstRange(of: "://") else {
            throw .notAbsolute
        }
        let scheme = text[..<separator.lowerBound].lowercased()
        guard scheme == "https" || scheme == "http" else {
            throw .unsupportedScheme
        }
        guard let first = text[separator.upperBound...].first, first != "/", first != "?", first != "#" else {
            throw .missingHost
        }
        self.text = text
    }
}

/// Why an endpoint URL was refused.
package enum EndpointURLError: Error, Sendable, Equatable {
    /// The text has no scheme separator.
    case notAbsolute
    /// The scheme is not `http` or `https`.
    case unsupportedScheme
    /// Nothing follows the scheme separator.
    case missingHost
}

/// Where a request goes: a path under the homeserver's base URL, or an absolute address.
package enum EndpointLocation: Sendable, Hashable {
    /// A path under the account's homeserver base URL.
    case path(EndpointPath)
    /// An absolute URL (OAuth server endpoints).
    case absolute(EndpointURL)
}

/// RFC 3986 percent-encoding that never consults a locale: UTF-8 bytes outside the unreserved set become
/// `%XX` with upper-case hex digits.
package enum PercentEncoding {
    /// The unreserved characters `A-Z a-z 0-9 - . _ ~` pass through; every other byte is escaped, so the
    /// result is valid as a path segment, a query name or value and a form field alike.
    package static func encode(_ text: String) -> String {
        String(
            decoding: text.utf8.flatMap { byte -> [UInt8] in
                isUnreserved(byte) ? [byte] : [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]]
            }, as: UTF8.self)
    }

    /// Upper-case hexadecimal digits.
    private static let digits = Array("0123456789ABCDEF".utf8)

    /// Whether RFC 3986 lists the byte as unreserved.
    private static func isUnreserved(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
            || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "~")
    }
}
