package import Foundation
internal import Security

/// Which certificate authorities the transport's sessions trust for a server's certificate.
///
/// Every production process trusts the system's settings alone (`system`): the sessions then answer a server's trust
/// challenge with the system's default handling, exactly as they would without answering it at all. A test copy of the
/// app may be given the certificate of a test's own certificate authority (`AppLaunchOptions`, `FABRIC_SUITE_TRUST`),
/// read only behind the suite gate; it is then trusted beside the system's anchors, and only for a server on this Mac's
/// loopback addresses, so a test copy never trusts that authority for any other host. Nothing here ever reads or
/// changes the Mac's trust settings or a keychain: the certificate lives in the test's own folder and is handed to the
/// one evaluation that needs it.
///
/// ```swift
/// let trust = try ServerTrust(loopbackAuthority: pem)
/// let transport = URLSessionTransport(appVersion: "1.0", trust: trust)
/// ```
package enum ServerTrust: Sendable, Equatable {
    /// The system's trust settings alone.
    case system
    /// The system's trust settings, and for a loopback server also these certificate authorities (DER bytes).
    case loopbackAlsoTrusting([Data])

    /// A trust of the system's settings and, for loopback servers, the certificate authorities in `bytes`: one or more
    /// PEM blocks (`-----BEGIN CERTIFICATE-----`), or the DER bytes of one certificate.
    package init(loopbackAuthority bytes: Data) throws(ServerTrustRefusal) {
        let certificates = Self.certificates(in: bytes)
        guard !certificates.isEmpty else {
            throw .noCertificate
        }
        for der in certificates where SecCertificateCreateWithData(nil, der as CFData) == nil {
            throw .notACertificate
        }
        self = .loopbackAlsoTrusting(certificates)
    }

    /// The DER bytes of each certificate `bytes` holds: its PEM blocks, else `bytes` itself when it parses as DER.
    static func certificates(in bytes: Data) -> [Data] {
        let text = String(decoding: bytes, as: UTF8.self)
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        guard text.contains(begin) else {
            return SecCertificateCreateWithData(nil, bytes as CFData) == nil ? [] : [bytes]
        }
        var found: [Data] = []
        var rest = Substring(text)
        while let start = rest.range(of: begin), let stop = rest.range(of: end, range: start.upperBound..<rest.endIndex) {
            let body = rest[start.upperBound..<stop.lowerBound].filter { !$0.isWhitespace }
            if let der = Data(base64Encoded: String(body)) {
                found.append(der)
            }
            rest = rest[stop.upperBound...]
        }
        return found
    }

    /// Whether `host` (a URL host as URLSession names it in a protection space) is one of this Mac's loopback addresses:
    /// `localhost`, an address of 127.0.0.0/8, or `::1`.
    package static func isLoopback(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if name == "localhost" || name == "::1" || name == "0:0:0:0:0:0:0:1" {
            return true
        }
        let octets = name.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }

    /// The authorities (DER bytes) trusted for `host` beside the system's anchors: this trust's for a loopback host,
    /// none for any other host and none under the system's settings alone.
    package func authorities(for host: String) -> [Data] {
        guard case .loopbackAlsoTrusting(let authorities) = self, Self.isLoopback(host) else {
            return []
        }
        return authorities
    }

    /// How a session answers a server trust challenge for `host` whose chain the server presented as `presented`: the
    /// system's default handling unless this trust names authorities for the host (`authorities(for:)`); then the
    /// presented chain is evaluated with those authorities beside the system's anchors, and a trusted chain is the
    /// credential. A chain that is not trusted even so is left to the system's handling, which cannot trust what failed
    /// with the system's anchors and more.
    package func answer(host: String, presented: SecTrust) -> ServerTrustAnswer {
        let anchors = authorities(for: host).compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard !anchors.isEmpty, SecTrustSetAnchorCertificates(presented, anchors as CFArray) == errSecSuccess,
            SecTrustSetAnchorCertificatesOnly(presented, false) == errSecSuccess
        else {
            return .systemDecides
        }
        return SecTrustEvaluateWithError(presented, nil) ? .trusted(presented) : .systemDecides
    }
}

/// Why a certificate authority file was refused.
package enum ServerTrustRefusal: Error, Sendable, Equatable {
    /// It holds no PEM block and is not one DER certificate.
    case noCertificate
    /// A block does not parse as a certificate.
    case notACertificate
}

/// A session's answer to a server trust challenge.
package enum ServerTrustAnswer {
    /// The system's default handling (`.performDefaultHandling`): what a session that answers no challenge gets.
    case systemDecides
    /// The chain is trusted through a test's authority: use this evaluated trust as the credential.
    case trusted(SecTrust)
}
