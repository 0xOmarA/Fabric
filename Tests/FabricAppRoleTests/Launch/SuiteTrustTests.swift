import FabricAppRole
import FabricCore
import FabricNet
import Foundation
import Testing

/// A test copy's own certificate authority (`FABRIC_SUITE_TRUST`, `SuiteTrust`): a production bundle never reads it, a
/// suite bundle takes it only from a file strictly inside its own data root that holds a certificate, and the system's
/// settings alone stand for anything else.
struct SuiteTrustTests {
    /// The data root of the run.
    static let root = "/Volumes/Scratch/acceptance/3/B21/root"

    /// A production bundle ignores the setting even when it names a certificate inside the data root the same
    /// environment gives: the app trusts the system's settings alone.
    @Test func productionBundleNeverTrustsATestAuthority() throws {
        // Arrange
        let environment = ["FABRIC_DATA_ROOT": Self.root, "FABRIC_KEYCHAIN_RUN": "suite", SuiteTrust.variable: Self.root + "/trust/authority.pem"]

        // Act
        let options = try AppLaunchOptions.read(bundle: Bundle(for: TrustMarker.self), arguments: ["Fabric"], environment: environment, benchmarks: .excluded)

        // Assert
        #expect(options.trust == .system)
        #expect(options == .production)
    }

    /// A suite bundle on its data root trusts the authority of a file inside it, as `ServerTrust` reads it.
    @Test func suiteBundleTrustsTheAuthorityOfAFileInsideItsDataRoot() throws {
        // Arrange
        let file = Self.root + "/trust/authority.pem"
        var asked: [String] = []

        // Act
        let trust = SuiteTrust.trust(file, root: .folder(URL(filePath: Self.root, directoryHint: .isDirectory))) { url in
            asked.append(url.path(percentEncoded: false))
            return Data(Self.authority.utf8)
        }

        // Assert
        #expect(asked == [file])
        #expect(trust == (try ServerTrust(loopbackAuthority: Data(Self.authority.utf8))))
    }

    /// Anything but a readable certificate strictly inside the data root leaves the system's settings alone, and a path
    /// outside the root is never even read: no root of its own, another root, the root itself, a relative path, `.` or
    /// `..` parts, an empty part, an unreadable file and a file without a certificate.
    @Test func suiteBundleTrustsNothingElse() {
        // Arrange
        let root = AppDataRoot.folder(URL(filePath: Self.root, directoryHint: .isDirectory))
        let refused: [(String?, AppDataRoot)] = [
            (nil, root), (Self.root + "/authority.pem", .channel), ("/Volumes/Scratch/acceptance/3/B21/other/authority.pem", root),
            (Self.root, root), (Self.root + "/", root), ("trust/authority.pem", root), (Self.root + "/../other/authority.pem", root),
            (Self.root + "/./authority.pem", root), (Self.root + "//authority.pem", root), (Self.root + "2/authority.pem", root),
        ]
        var asked: [String] = []

        // Act
        let trusts = refused.map { value, root in
            SuiteTrust.trust(value, root: root) { url in
                asked.append(url.path(percentEncoded: false))
                return Data(Self.authority.utf8)
            }
        }
        let unreadable = SuiteTrust.trust(Self.root + "/authority.pem", root: root) { _ in nil }
        let notACertificate = SuiteTrust.trust(Self.root + "/authority.pem", root: root) { _ in Data("not a certificate".utf8) }

        // Assert
        #expect(trusts == Array(repeating: ServerTrust.system, count: refused.count))
        #expect(asked.isEmpty)
        #expect(unreadable == .system)
        #expect(notACertificate == .system)
    }

    /// The fixture authority (made with openssl for `ServerTrustTests`).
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
}

/// A class of the test bundle, whose bundle carries no suite mark.
private final class TrustMarker {}
