/// Where a web link goes and whether its visible text tells the truth about it (ES 1.7.4).
///
/// Built only through `RichInline.link(_:_:)` or the sanitiser, which derive `disclosure` from the link's
/// visible text, so the same URL and children always give the same target.
package struct LinkTarget: Sendable, Hashable {
    /// The validated destination.
    package let url: LinkURL
    /// Whether the visible text names a different host than the destination.
    package let disclosure: LinkDisclosure

    /// The target of a link to `url` whose visible text is `visibleText`.
    init(url: LinkURL, visibleText: String) {
        self.url = url
        disclosure = LinkDisclosure.of(url: url, visibleText: visibleText)
    }
}

/// Whether opening a link needs to show its real destination first.
package enum LinkDisclosure: Sendable, Hashable {
    /// The visible text is not a URL, or is one with the destination's host.
    case consistent
    /// The visible text is itself a URL whose host differs from the destination's; opening the link
    /// confirms the real target.
    case destinationDiffers

    /// The disclosure of a link to `url` showing `visibleText`.
    static func of(url: LinkURL, visibleText: String) -> LinkDisclosure {
        let shown = LinkScanner.wholeTextLink(visibleText.trimmingASCIIWhitespace())
        guard case .some(.web(_, let shownHost)) = shown else {
            return .consistent
        }
        guard case .web(_, let host) = url.destination else {
            return .destinationDiffers
        }
        return shownHost.comparableName == host.comparableName ? .consistent : .destinationDiffers
    }
}

/// A link destination with an allowlisted scheme: `https`, `http`, `ftp`, `mailto` or `magnet` (spec
/// `instant_messaging.md`, `a href`). `matrix:` URIs and matrix.to permalinks become `MentionTarget`s instead.
///
/// The text is kept as given after trimming the ASCII whitespace HTML's URL parser strips; a URL with a
/// space or a control character inside, a relative URL, or a web URL without a host is refused.
package struct LinkURL: Sendable, Hashable {
    /// The URL text.
    package let rawValue: String
    /// What kind of destination the URL names.
    package let destination: LinkDestination

    /// Validates a link destination.
    package init(_ text: String) throws(LinkURLError) {
        let trimmed = text.trimmingASCIIWhitespace()
        let bytes = Array(trimmed.utf8)
        guard let colon = bytes.firstIndex(of: UInt8(ascii: ":")), colon > 0 else {
            throw .relative
        }
        guard bytes.allSatisfy({ $0 > 0x20 && $0 != 0x7F }) else {
            throw .containsWhitespaceOrControl
        }
        let schemeText = String(decoding: bytes[..<colon].map(HTMLBytes.asciiLowercased), as: UTF8.self)
        guard let scheme = LinkScheme(rawValue: schemeText) else {
            throw .schemeNotAllowed
        }
        destination = try LinkDestination(scheme: scheme, afterColon: bytes[(colon + 1)...])
        rawValue = trimmed
    }

    /// The scheme.
    package var scheme: LinkScheme {
        destination.scheme
    }
}

/// The kind of place a link goes to.
package enum LinkDestination: Sendable, Hashable {
    /// An `https`, `http` or `ftp` URL on a host.
    case web(WebScheme, LinkHost)
    /// A `mailto:` address.
    case mailto
    /// A `magnet:` link.
    case magnet

    /// The destination of a URL of `scheme` whose text after the colon is `rest`.
    init(scheme: LinkScheme, afterColon rest: ArraySlice<UInt8>) throws(LinkURLError) {
        switch scheme {
        case .https: self = .web(.https, try Self.host(of: rest))
        case .http: self = .web(.http, try Self.host(of: rest))
        case .ftp: self = .web(.ftp, try Self.host(of: rest))
        case .mailto:
            try Self.requireAddress(rest)
            self = .mailto
        case .magnet:
            try Self.requireAddress(rest)
            self = .magnet
        }
    }

    /// The host of `//authority...`; refused when the slashes or the host are missing.
    private static func host(of rest: ArraySlice<UInt8>) throws(LinkURLError) -> LinkHost {
        guard rest.starts(with: Array("//".utf8)), let host = LinkHost(authorityOf: rest.dropFirst(2)) else {
            throw .missingHost
        }
        return host
    }

    /// Refuses a `mailto:` or `magnet:` URL with nothing after the colon.
    private static func requireAddress(_ rest: ArraySlice<UInt8>) throws(LinkURLError) {
        guard !rest.isEmpty else {
            throw .missingHost
        }
    }

    /// The scheme of the destination.
    var scheme: LinkScheme {
        switch self {
        case .web(.https, _): .https
        case .web(.http, _): .http
        case .web(.ftp, _): .ftp
        case .mailto: .mailto
        case .magnet: .magnet
        }
    }
}

/// The schemes a link may use.
package enum LinkScheme: String, Sendable, Hashable, CaseIterable {
    /// `https`.
    case https
    /// `http`.
    case http
    /// `ftp`.
    case ftp
    /// `mailto`.
    case mailto
    /// `magnet`.
    case magnet
}

/// The schemes of links that name a host.
package enum WebScheme: Sendable, Hashable {
    /// `https`.
    case https
    /// `http`.
    case http
    /// `ftp`.
    case ftp
}

/// The host of a web URL, lower-cased ASCII as written (no IDNA conversion).
package struct LinkHost: Sendable, Hashable {
    /// The host name.
    package let name: String

    /// The host of an authority (`userinfo@host:port`), ending at the first `/`, `?` or `#`; `nil` when
    /// empty.
    init?(authorityOf bytes: ArraySlice<UInt8>) {
        let authority = bytes.prefix { !Array("/?#".utf8).contains($0) }
        let afterUser = authority.lastIndex(of: UInt8(ascii: "@")).map { authority[($0 + 1)...] } ?? authority
        let hostBytes =
            if afterUser.first == UInt8(ascii: "["), let close = afterUser.firstIndex(of: UInt8(ascii: "]")) {
                afterUser[...close]
            } else {
                afterUser.prefix { $0 != UInt8(ascii: ":") }
            }
        guard !hostBytes.isEmpty else {
            return nil
        }
        name = String(decoding: hostBytes.map(HTMLBytes.asciiLowercased), as: UTF8.self)
    }

    /// The name compared for the destination check: a leading `www.` is not a different owner.
    var comparableName: Substring {
        name.hasPrefix("www.") ? name.dropFirst(4) : name[...]
    }
}

/// Trimming of the whitespace HTML treats as insignificant.
extension String {
    /// The string without leading and trailing ASCII whitespace (space, tab, LF, FF, CR).
    func trimmingASCIIWhitespace() -> String {
        let bytes = utf8
        guard let first = bytes.firstIndex(where: { !HTMLBytes.isWhitespace($0) }),
            let last = bytes.lastIndex(where: { !HTMLBytes.isWhitespace($0) })
        else {
            return ""
        }
        return first == bytes.startIndex && bytes.index(after: last) == bytes.endIndex
            ? self : String(decoding: bytes[first...last], as: UTF8.self)
    }
}

/// Why a link destination was refused.
package enum LinkURLError: Error, Sendable, Equatable {
    /// The URL has no scheme.
    case relative
    /// The scheme is not on the allowlist.
    case schemeNotAllowed
    /// A web URL has no host, or a `mailto`/`magnet` URL has nothing after the scheme.
    case missingHost
    /// The URL contains a space or a control character after trimming.
    case containsWhitespaceOrControl
}
