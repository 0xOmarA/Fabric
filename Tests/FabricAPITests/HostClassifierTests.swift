import Foundation
import Testing

import FabricAPI

/// Which hosts a plain-`http` homeserver URL may name (N11): a host is local exactly when the system's numeric
/// address parser reads it as a loopback, private or link-local address, in any spelling it accepts.
///
/// Oracles: the ranges of RFC 1122, RFC 1918, RFC 3927, RFC 4193 and RFC 4291, and for the spellings macOS's own
/// parser, `getaddrinfo` with `AI_NUMERICHOST`, which on 2026-11-13 read `127.1`, `127.0.1`, `0x7f.0.0.1`, `0x7f.1`,
/// `0x7f000001`, `2130706433` and `127.000.000.001` as 127.0.0.1, `0177.0.0.1` as 177.0.0.1, `010.0.0.1` as 10.0.0.1,
/// `10` as 0.0.0.10, refused `127.0.0.256` and `1.2.3.4.5`, and read `0:0:0:0:0:0:0:1`, `0000:0000::0001` and `::0:1`
/// as `::1` and `::ffff:7f00:1` as `::ffff:127.0.0.1`.
struct HostClassifierTests {
    /// One host and whether plain `http` to it is allowed.
    struct HostCase: Sendable, CustomTestStringConvertible {
        /// The host as written between `http://` and `/`.
        let host: String
        /// Whether it is local.
        let local: Bool
        /// The host, as the case's name.
        var testDescription: String { host }
    }

    /// Local hosts, each spelling the system accepts, and hosts that are not, including ones that look local.
    static let cases: [HostCase] = [
        // Names.
        HostCase(host: "localhost", local: true), HostCase(host: "matrix.local", local: true),
        HostCase(host: "a.localhost", local: true), HostCase(host: "example.org", local: false),
        HostCase(host: "fdexample.org", local: false), HostCase(host: "127.0.0.1.nip.io", local: false),
        // IPv4 loopback in every spelling the parser reads as 127.0.0.1.
        HostCase(host: "127.0.0.1", local: true), HostCase(host: "127.1", local: true), HostCase(host: "127.0.1", local: true),
        HostCase(host: "0x7f.0.0.1", local: true), HostCase(host: "0x7f.1", local: true), HostCase(host: "0x7f000001", local: true),
        HostCase(host: "2130706433", local: true), HostCase(host: "127.000.000.001", local: true),
        // Leading zeros are decimal: 0177.0.0.1 is 177.0.0.1, a public address; 010.0.0.1 is 10.0.0.1.
        HostCase(host: "0177.0.0.1", local: false), HostCase(host: "010.0.0.1", local: true),
        // IPv4 private and link-local ranges, and their neighbours.
        HostCase(host: "10.1.2.3", local: true), HostCase(host: "172.16.0.1", local: true), HostCase(host: "172.31.255.255", local: true),
        HostCase(host: "172.32.0.1", local: false), HostCase(host: "192.168.1.1", local: true), HostCase(host: "169.254.1.1", local: true),
        HostCase(host: "100.64.0.1", local: false), HostCase(host: "8.8.8.8", local: false), HostCase(host: "128.0.0.1", local: false),
        HostCase(host: "0.0.0.0", local: false), HostCase(host: "10", local: false),
        // Not addresses at all.
        HostCase(host: "127.0.0.256", local: false), HostCase(host: "1.2.3.4.5", local: false),
        // IPv6 loopback in every spelling.
        HostCase(host: "[::1]", local: true), HostCase(host: "[0:0:0:0:0:0:0:1]", local: true),
        HostCase(host: "[0000:0000::0001]", local: true), HostCase(host: "[::0:1]", local: true),
        // IPv4-mapped addresses carry the IPv4 address's answer.
        HostCase(host: "[::ffff:127.0.0.1]", local: true), HostCase(host: "[::ffff:7f00:1]", local: true),
        HostCase(host: "[::FFFF:10.0.0.1]", local: true), HostCase(host: "[::ffff:8.8.8.8]", local: false),
        // Link-local fe80::/10 to its end, with a zone, and unique-local fc00::/7.
        HostCase(host: "[fe80::1]", local: true), HostCase(host: "[febf::1]", local: true), HostCase(host: "[fe80::1%25en0]", local: true),
        HostCase(host: "[fc00::1]", local: true), HostCase(host: "[fdff::1]", local: true),
        // Look local, are not: deprecated site-local, IPv4-compatible, NAT64, unspecified, documentation, and 00fc::1.
        HostCase(host: "[fec0::1]", local: false), HostCase(host: "[::127.0.0.1]", local: false),
        HostCase(host: "[64:ff9b::7f00:1]", local: false), HostCase(host: "[::]", local: false),
        HostCase(host: "[2001:db8::1]", local: false), HostCase(host: "[fc::1]", local: false), HostCase(host: "[fd::1]", local: false),
    ]

    /// Plain `http` is allowed to exactly the local hosts; every other host is refused as public.
    @Test(arguments: cases)
    func plainHTTPIsAllowedOnlyToLocalHosts(input host: HostCase) throws {
        // Arrange
        let text = "http://\(host.host)/"

        // Act
        let result = Result { () throws(HomeserverURLError) in try HomeserverURL(validating: text) }

        // Assert
        switch result {
        case .success(.insecureLocal):
            #expect(host.local, "\(text) was allowed as local")
        case .failure(.insecurePublicHost):
            #expect(!host.local, "\(text) was refused as public")
        case .success(.secure), .failure:
            Issue.record("\(text): unexpected \(result)")
        }
    }
}
