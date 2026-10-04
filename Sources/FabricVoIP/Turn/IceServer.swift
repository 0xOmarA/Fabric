package import FabricCore

/// One ICE server entry for the media engine: validated URIs and, for TURN, the homeserver's credentials.
package struct IceServer: Sendable, Equatable {
    /// The URIs, each validated alone.
    package let uris: [IceServerURI]
    /// The TURN credentials, or none for STUN-only entries.
    package let credential: IceServerCredential

    /// An entry.
    package init(uris: [IceServerURI], credential: IceServerCredential) {
        self.uris = uris
        self.credential = credential
    }
}

/// Credentials of an ICE server entry.
package enum IceServerCredential: Sendable, Equatable {
    /// STUN needs none.
    case none
    /// TURN's time-limited username and password from `/voip/turnServer`.
    case turn(IceCredential)
}

/// A TURN username and password from `/voip/turnServer` (ES 1.11).
///
/// The password stays a `Passphrase`, unloggable under backbone 7.3, all the way to the media engine, which
/// reveals it when it builds WebRTC's `RTCIceServer` in a file on the reveal allowlist (lint L5). The username
/// (`<expiry>:<user>` on tuwunel, E11) names the user, so the value reflects as an empty mirror too.
package struct IceCredential: Sendable, Equatable, CustomReflectable {
    /// The username.
    package let username: String
    /// The password (an HMAC of the username on tuwunel).
    package let password: Passphrase

    /// Wraps credentials received from the homeserver.
    package init(username: String, password: Passphrase) {
        self.username = username
        self.password = password
    }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// One STUN or TURN URI that WebRTC accepts (RFC 7064, RFC 7065), checked alone so one bad URI cannot make
/// WebRTC reject the whole configuration (V8).
///
/// Accepted: scheme `stun`, `stuns`, `turn` or `turns` (any case, written lower-case); a host that is an IPv4
/// address, a bracketed IPv6 address or a DNS name; an optional port from 1 to 65535; and, on `turn` and
/// `turns` only, the query `transport=udp` or `transport=tcp`. A `transport` query on `stun` or `stuns` is
/// stripped, as WebRTC refuses it there (tuwunel's default configuration sends one, E11). Anything else (an
/// authority `//`, user information, another query, an empty host, a fragment) is refused.
///
/// ```swift
/// let uri = try IceServerURI(validating: "turn:turn.example.org:3478?transport=udp")
/// ```
package struct IceServerURI: Sendable, Hashable, CustomStringConvertible {
    /// The scheme.
    package let scheme: IceScheme
    /// The host, IPv6 addresses in brackets.
    package let host: String
    /// The port, when given.
    package let port: UInt16?
    /// The transport, on TURN URIs only.
    package let transport: TurnTransport?

    /// Validates one URI from a `/voip/turnServer` response.
    package init(validating text: String) throws(IceURIRejection) {
        guard let colon = text.firstIndex(of: ":"),
            let scheme = IceScheme(rawValue: text[..<colon].lowercased())
        else {
            throw .unsupportedScheme
        }
        let rest = text[text.index(after: colon)...]
        guard !rest.hasPrefix("//") else {
            throw .authorityForm
        }
        guard !rest.contains("#"), !rest.contains("@") else {
            throw .malformedHost
        }
        let parts = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let authority = HostPort(parts.first ?? "")
        self.scheme = scheme
        host = try authority.host()
        port = try authority.port()
        transport = try Self.transport(parts.count > 1 ? parts[1] : nil, for: scheme)
    }

    /// The URI as written for WebRTC: lower-case scheme, host, port and transport.
    package var description: String {
        let port = port.map { ":\($0)" } ?? ""
        let transport = transport.map { "?transport=\($0.rawValue)" } ?? ""
        return "\(scheme.rawValue):\(host)\(port)\(transport)"
    }

    /// The transport of a query, refusing every query but `transport=udp|tcp`, which TURN keeps and STUN drops.
    private static func transport(_ query: Substring?, for scheme: IceScheme) throws(IceURIRejection) -> TurnTransport? {
        guard let query else {
            return nil
        }
        guard query.hasPrefix("transport="), let transport = TurnTransport(rawValue: String(query.dropFirst(10)).lowercased())
        else {
            throw .unsupportedQuery
        }
        return switch scheme {
        case .turn, .turns: transport
        case .stun, .stuns: nil
        }
    }
}

/// ICE URI schemes WebRTC supports.
package enum IceScheme: String, Sendable, Hashable, CaseIterable {
    /// STUN over UDP or TCP.
    case stun
    /// STUN over TLS.
    case stuns
    /// TURN.
    case turn
    /// TURN over TLS.
    case turns
}

/// The `transport` of a TURN URI.
package enum TurnTransport: String, Sendable, Hashable {
    /// UDP.
    case udp
    /// TCP.
    case tcp
}

/// Why one URI was dropped; logged at `notice` with the server-supplied text kept private (ES 1.6.4).
package enum IceURIRejection: Error, Sendable, Equatable {
    /// Not `stun`, `stuns`, `turn` or `turns`.
    case unsupportedScheme
    /// `turn://host` style, which RFC 7065 does not define.
    case authorityForm
    /// No host, a bad character, user information or a fragment.
    case malformedHost
    /// A port that is not a number from 1 to 65535.
    case invalidPort
    /// A query other than `transport=udp` or `transport=tcp`.
    case unsupportedQuery
}

/// The host and port part of an ICE URI.
private struct HostPort {
    /// The text between the scheme and the query.
    let text: Substring

    /// The part to read.
    init(_ text: Substring) {
        self.text = text
    }

    /// The host: a bracketed IPv6 address, or letters, digits, `-` and `.` (DNS names and IPv4).
    func host() throws(IceURIRejection) -> String {
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else {
                throw .malformedHost
            }
            let inner = text[text.index(after: text.startIndex)..<close]
            guard !inner.isEmpty, inner.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) else {
                throw .malformedHost
            }
            return String(text[...close])
        }
        let host = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        guard !host.isEmpty, !host.hasPrefix("."), !host.hasPrefix("-"),
            host.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" || $0 == "." })
        else {
            throw .malformedHost
        }
        return host.lowercased()
    }

    /// The port after the host, when present.
    func port() throws(IceURIRejection) -> UInt16? {
        let afterHost: Substring =
            if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
                text[text.index(after: close)...]
            } else {
                text.firstIndex(of: ":").map { text[$0...] } ?? ""
            }
        guard !afterHost.isEmpty else {
            return nil
        }
        guard afterHost.hasPrefix(":") else {
            throw .malformedHost
        }
        let digits = afterHost.dropFirst()
        guard !digits.isEmpty, digits.count <= 5, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
            let value = UInt16(digits), value >= 1
        else {
            throw .invalidPort
        }
        return value
    }
}
