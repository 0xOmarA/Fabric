@testable import FabricNet
import Foundation
import Synchronization
import Testing

/// A test copy's trust of its own certificate authority (`ServerTrust`, `FABRIC_SUITE_TRUST`): the system's settings
/// alone unless an authority is named, that authority only for loopback servers, the authority file read as PEM or
/// DER, and every challenge that is not a server's chain left to the system. A real handshake with the authority's
/// server is `ServerTrustIntegrationTests`.
struct ServerTrustTests {
    /// Under the system's settings alone no host has an authority of the test's: the system decides every chain.
    @Test(arguments: ["127.0.0.1", "localhost", "id.example.org"])
    func systemTrustNamesNoAuthority(_ host: String) {
        // Arrange
        let trust = ServerTrust.system

        // Act
        let authorities = trust.authorities(for: host)

        // Assert
        #expect(authorities.isEmpty)
    }

    /// A named authority is trusted for loopback hosts, and for no other host, whatever it looks like.
    @Test func namedAuthorityIsTrustedForLoopbackHostsOnly() throws {
        // Arrange
        let trust = try ServerTrust(loopbackAuthority: Data(Fixture.authority.utf8))
        let der = try #require(ServerTrust.certificates(in: Data(Fixture.authority.utf8)).first)
        let loopback = ["127.0.0.1", "localhost", "::1"]
        let others = ["id.example.org", "192.168.1.20", "127.0.0.1.example.org", "10.0.0.1", "localhost.example.org"]

        // Act
        let forLoopback = loopback.map { trust.authorities(for: $0) }
        let forOthers = others.map { trust.authorities(for: $0) }

        // Assert
        #expect(forLoopback == loopback.map { _ in [der] })
        #expect(forOthers == others.map { _ in [] })
    }

    /// The authority file holds PEM blocks (every one is taken) or one DER certificate; a file with no certificate, or
    /// a block that is not one, is refused.
    @Test func authorityFileIsReadAsPEMOrDER() throws {
        // Arrange
        let both = Data((Fixture.authority + "\n" + Fixture.otherAuthority).utf8)
        let der = try #require(ServerTrust.certificates(in: Data(Fixture.authority.utf8)).first)
        let notACertificate = Data("-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----\n".utf8)

        // Act
        let fromPEM = try ServerTrust(loopbackAuthority: both)
        let fromDER = try ServerTrust(loopbackAuthority: der)

        // Assert
        guard case .loopbackAlsoTrusting(let pemAuthorities) = fromPEM else {
            Issue.record("PEM read as \(fromPEM)")
            return
        }
        #expect(pemAuthorities.count == 2)
        #expect(fromDER == .loopbackAlsoTrusting([der]))
        #expect(throws: ServerTrustRefusal.noCertificate) { try ServerTrust(loopbackAuthority: Data("no certificate here".utf8)) }
        #expect(throws: ServerTrustRefusal.notACertificate) { try ServerTrust(loopbackAuthority: notACertificate) }
    }

    /// Loopback is localhost, 127.0.0.0/8 and ::1, and nothing that only looks like them.
    @Test func loopbackHostsAreOnlyThisMacsOwnAddresses() {
        // Arrange
        let loopback = ["localhost", "LOCALHOST", "127.0.0.1", "127.8.9.10", "::1", "[::1]"]
        let others = ["127.0.0.1.example.org", "localhost.example.org", "128.0.0.1", "127.0.0", "127.0.0.256", "::2", "example.org", ""]

        // Act
        let read = (loopback + others).map(ServerTrust.isLoopback)

        // Assert
        #expect(read == loopback.map { _ in true } + others.map { _ in false })
    }

    /// The session delegate leaves every challenge that is not a server trust it was handed a chain for to the system,
    /// whatever its trust: a password challenge, and a server trust challenge without a chain.
    @Test(arguments: [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodServerTrust])
    func delegateLeavesOtherChallengesToTheSystem(_ method: String) throws {
        // Arrange
        let delegate = SessionDelegate(trust: try ServerTrust(loopbackAuthority: Data(Fixture.authority.utf8)))
        let space = URLProtectionSpace(host: "127.0.0.1", port: 8448, protocol: NSURLProtectionSpaceHTTPS, realm: nil, authenticationMethod: method)
        let challenge = URLAuthenticationChallenge(
            protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: Fixture.Sender())
        let task = URLSession(configuration: .ephemeral).dataTask(with: try #require(URL(string: "https://127.0.0.1:8448/")))
        let answered = Mutex<[URLSession.AuthChallengeDisposition]>([])

        // Act
        delegate.urlSession(URLSession.shared, task: task, didReceive: challenge) { disposition, _ in answered.withLock { $0.append(disposition) } }

        // Assert
        #expect(answered.withLock { $0 } == [.performDefaultHandling])
    }
}

/// Two certificate authorities made once with openssl for this file (their certificates only; parsing them does not
/// depend on the date).
private enum Fixture {
    /// A challenge sender that is never asked anything (the delegate answers through its completion handler).
    final class Sender: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
    }

    static let authority = """
-----BEGIN CERTIFICATE-----
MIIDMzCCAhugAwIBAgIUR6WJfEmd+n2Yzh3/t86Ppb0wBkYwDQYJKoZIhvcNAQEL
BQAwIDEeMBwGA1UEAwwVRmFicmljIFRlc3QgQXV0aG9yaXR5MCAXDTI2MTExNjEz
MTY1MFoYDzIxMjYxMDIzMTMxNjUwWjAgMR4wHAYDVQQDDBVGYWJyaWMgVGVzdCBB
dXRob3JpdHkwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQC+toezL/Pe
b5R7/SiBNkOKiigwKV8FE6JznuDNDzVrhbrqwqxwpuPystMUbahSz3z7NziqCCkO
FeuP73nVHXvmHnNajpcKdhMb1EfNqzrd/AIeTKGzH77PORRFbcSRyFjpTYnbd8Np
9QfVoIB5ErAhYtmcsvp1uq68lpA09u+U9BdNDNVpYnptdk9/2I6CO6A3jwMq2keD
RO57nL5iYeokrRlcNoErFWMRSlO+rQ2V7/gbKGf2opzAep0GxkpIMWWc2CizLZa8
yKDOtMR7S0tg+8BceRnpRL8Lj3LrEvrYWkN+I8K6Xo7b3yN8B4MwtsqAMNuTu3Ih
PnpMS28rdnFVAgMBAAGjYzBhMB0GA1UdDgQWBBSJiWidYyNjc7OhaROPXvHqYVPk
8DAfBgNVHSMEGDAWgBSJiWidYyNjc7OhaROPXvHqYVPk8DAPBgNVHRMBAf8EBTAD
AQH/MA4GA1UdDwEB/wQEAwIBBjANBgkqhkiG9w0BAQsFAAOCAQEAgRXlP2tKN2z9
7SqOrGUOPudBMWOBvZoiLLbs3b3PA+xG4bcBaVNqtg3hxEtff8DcbgJwU27Y1od+
+Cj4yriLh722BiRYOEiZ4rtTcVq9nxbJszILz/PWNGacLLy64DFTnT0YzxnT52E6
5GOedI8cjWKHy3wS4F5Ocby5UEo0+Y61weRUTtcntWoLbUrwG5gjekpfnuWvvAo4
rM/G9INQB+Y0XlapqiUF2nwYKPXwikg2pCB1zLh3ROD98hvTdg5+X0hpOSuRYqYQ
kAJoX40GqJhfpbxjT956RvnkdtBa9aI4iCK1DS2vRWQi5XRcQVcDVlJvXD0d/J3V
yt7MIrvQpQ==
-----END CERTIFICATE-----
"""

    static let otherAuthority = """
-----BEGIN CERTIFICATE-----
MIIDJzCCAg+gAwIBAgIUVGssUxezorZSfDAY4cVuiQ82S2EwDQYJKoZIhvcNAQEL
BQAwGjEYMBYGA1UEAwwPT3RoZXIgQXV0aG9yaXR5MCAXDTI2MTExNjEzMTY1MVoY
DzIxMjYxMDIzMTMxNjUxWjAaMRgwFgYDVQQDDA9PdGhlciBBdXRob3JpdHkwggEi
MA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQCPYzEXksdCkI39OsDg7ClzXN2f
BHDgdgIp7CpFwdsgY47ePFy9mi6qqrVmHf+RM6jDLnj4A67ua2Q0G/wiTKzrZtD1
gM5q7nr0BcpH12BpYV6sn/HttvO7R+KpjToO1+dzFJwVHgyA5TKmuiu6pncWo6Tn
/Pc8JMUFNx+INJR/3VJY868FXo+zjk64xQ3rxCPBwFGHIB0DaRT/VpM7oC4Mx/Mc
1g6d4iaUjqr49YpLKyd30z93EjVmSbtg6wUD31mAKlpOualgn+R1dBJpo28P0heR
+2BKkAw5VXYJEgSea/9+KdnOdYF3qK/TBn9r7g/JrgfOF4IlD8cWQq2k7FHFAgMB
AAGjYzBhMB0GA1UdDgQWBBSzkUwM0O0bAkwbRFkujFOcKEOQpjAfBgNVHSMEGDAW
gBSzkUwM0O0bAkwbRFkujFOcKEOQpjAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB
/wQEAwIBBjANBgkqhkiG9w0BAQsFAAOCAQEATs73TXl6c6DJz6KAmqZEG9ppmFg8
59Y3VtrtFIgYqXTmOk2ArcrHnErG33vAAW0nDIqrWfcOB7cu8hmRHZyt5Z4Od/WC
4RUDWhPPHugJSasU4ihThI+5pEf0cwE3bHyNQ0IXM+xdVMirUtDKG09gLf3HYjBJ
Yj2Odtdn0mB94GuOU+GQol6bTX9d0LtwMT3gk5GJ7nK9L8cRwO595q8geZXNSA1j
cP9WCC+zNVJsIU7PWnx0rm66W0ST+QR+lImMhLX3p6TRtGVsR7cYpkpXZ6aBbowp
oVin1aC5BAd/i1Jc8yh7QeTx1YwxVdZp5XjSUIboOHDDQV4PGviZC4IwNQ==
-----END CERTIFICATE-----
"""
}
