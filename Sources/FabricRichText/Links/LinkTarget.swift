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
    /// The visible text is not an address, or is one with the destination's host, and the address itself is plain.
    case consistent
    /// The visible text is itself an address (a URL, or a word that reads as a host name such as `yourbank.com`) whose
    /// host is not plainly the destination's: another host after normalising (`ComparableHost`), a host whose writing
    /// may deceive, or a destination that is not on a host at all. Opening the link confirms the real target; `shown`
    /// and `real` name the two hosts as the question says them.
    case destinationDiffers(shown: String, real: String)
    /// The address itself misleads, whatever the text says: it begins with a name before an `@`
    /// (`https://bank.example@evil.example/`, `reads` is that name), or its host is written to look like another
    /// (`reads` is nil). Opening the link confirms the real host first.
    case misleadingAddress(real: String, reads: String?)

    /// Whether opening the link confirms its real target first.
    package var differs: Bool {
        switch self {
        case .consistent: false
        case .destinationDiffers, .misleadingAddress: true
        }
    }

    /// The disclosure of a link to `url` showing `visibleText`.
    static func of(url: LinkURL, visibleText: String) -> LinkDisclosure {
        let shown = ShownHost.of(visibleText.trimmingASCIIWhitespace())
        guard case .web(_, let host) = url.destination, let real = ComparableHost(host.name) else {
            return shown.map { .destinationDiffers(shown: $0.display, real: url.rawValue) } ?? .consistent
        }
        if let shown, !shown.isPlainlySame(as: real) {
            return .destinationDiffers(shown: shown.display, real: real.display)
        }
        if let name = userName(of: url) {
            return .misleadingAddress(real: real.display, reads: ComparableHost(name)?.display ?? name)
        }
        return real.isDeceptive ? .misleadingAddress(real: real.display, reads: nil) : .consistent
    }

    /// The name before the `@` of a web URL's authority, without a password; nil without one.
    private static func userName(of url: LinkURL) -> String? {
        let raw = url.rawValue
        guard raw.utf8.contains(UInt8(ascii: "@")), let colon = raw.firstIndex(of: ":"), raw[raw.index(after: colon)...].hasPrefix("//") else {
            return nil
        }
        let authority = raw[raw.index(colon, offsetBy: 3)...].prefix { !"/?#".contains($0) }
        guard let at = authority.lastIndex(of: "@") else {
            return nil
        }
        let name = authority[..<at].prefix { $0 != ":" }
        return name.isEmpty ? nil : String(name)
    }
}

/// The host a link's visible text shows, when the text reads as an address: a web URL (`https://yourbank.com/login`),
/// or a single word that reads as a host name with a path or not (`yourbank.com`, `www.yourbank.com/login`,
/// `bücher.de`). An email address, a sentence, or a word without a letter-only top-level label (`e.g`, `v1.2`) shows no
/// host.
nonisolated enum ShownHost {
    /// The schemes whose URLs name a host after `//`.
    private static let webSchemes = ["https://", "http://", "ftp://"]

    /// The host `text` shows, nil when it is not an address.
    static func of(_ text: String) -> ComparableHost? {
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else {
            return nil
        }
        if text.utf8.contains(UInt8(ascii: ":")), let scheme = webScheme(of: text) {
            let rest = text.dropFirst(scheme.count)
            let authority = rest.prefix { !"/?#".contains($0) }
            let afterUser = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
            return ComparableHost(String(hostPart(of: afterUser)))
        }
        guard !text.contains("@"), !text.contains(":/") else {
            return nil
        }
        let authority = text.prefix { !"/?#".contains($0) }
        let host = String(hostPart(of: authority))
        guard readsAsHostName(host) else {
            return nil
        }
        return ComparableHost(host)
    }

    private static func webScheme(of text: String) -> String? {
        let lowered = text.lowercased()
        return webSchemes.first(where: { lowered.hasPrefix($0) })
    }

    /// The host of an authority without userinfo: up to the port, or the bracketed IPv6 address.
    private static func hostPart(of authority: Substring) -> Substring {
        if authority.first == "[", let close = authority.firstIndex(of: "]") {
            return authority[...close]
        }
        return authority.prefix { $0 != ":" }
    }

    /// Whether a word without a scheme reads as a host name: two labels or more of letters, digits, hyphens (and the
    /// formatting characters a look-alike hides in), the last of two letters or more, or Punycode.
    private static func readsAsHostName(_ host: String) -> Bool {
        let trimmed = host.hasSuffix(".") ? host.dropLast() : host[...]
        let labels = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }), let top = labels.last else {
            return false
        }
        // The same label rules without Unicode property lookups on plain ASCII.
        if trimmed.utf8.allSatisfy({ $0 < 128 }) {
            let allowed = labels.allSatisfy { label in
                label.utf8.allSatisfy { HTMLBytes.isASCIIAlphanumeric($0) || $0 == UInt8(ascii: "-") }
            }
            guard allowed else { return false }
            return top.lowercased().hasPrefix("xn--") || (top.utf8.count >= 2 && top.utf8.allSatisfy(HTMLBytes.isASCIIAlpha))
        }
        let allowed = labels.allSatisfy { label in
            label.unicodeScalars.allSatisfy { $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "-" || $0.properties.generalCategory == .format }
        }
        let topLetters = top.unicodeScalars.filter { $0.properties.generalCategory != .format }
        let topReads = top.lowercased().hasPrefix("xn--") || (topLetters.count >= 2 && topLetters.allSatisfy(\.properties.isAlphabetic))
        return allowed && topReads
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

    /// The address as a tooltip or a question shows it: as written, except that a direction or invisible formatting
    /// character is shown percent-encoded, as the browser sends it, so it cannot reorder or hide what a person reads.
    package var shownAddress: String {
        var out = ""
        for scalar in rawValue.unicodeScalars {
            if ComparableHost.isHiddenFormatting(scalar) {
                for byte in String(scalar).utf8 {
                    let hex = String(byte, radix: 16, uppercase: true)
                    out += "%" + (hex.count == 1 ? "0" + hex : hex)
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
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
        let authority = bytes.prefix { $0 != UInt8(ascii: "/") && $0 != UInt8(ascii: "?") && $0 != UInt8(ascii: "#") }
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
