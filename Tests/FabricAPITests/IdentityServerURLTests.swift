import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// Identity server base URLs (ES 1.2.8): HTTPS only (identity-service-api.md:37-39), normalised once, with the
/// `id_server` name homeserver requests carry; and the stored profile's identity server, which an older or now
/// invalid form never lets fail the profile.
struct IdentityServerURLTests {
    /// Plain `http` is refused for every host, the loopback, private and `.local` ones a homeserver may use included;
    /// a text that is not an absolute URL with a host, or that carries a query, fragment or credentials, is malformed.
    @Test func identityUrlRejectsHttpEvenForLocalHosts() throws {
        // Arrange
        let plain = ["http://localhost:8090", "http://127.0.0.1", "http://192.168.1.20", "http://[::1]:8090", "http://mac.local", "http://id.example.org"]
        let malformed = ["not a url", "https://", "https://user:pass@id.example.org", "https://id.example.org?x=1", "https://id.example.org#f", "id.example.org"]

        // Act
        let plainErrors = plain.map(Self.rejection)
        let malformedErrors = malformed.map(Self.rejection)
        let homeserverAccepts = try HomeserverURL(validating: "http://localhost:8090")

        // Assert
        #expect(plainErrors == Array(repeating: IdentityServerURLError.notHTTPS, count: plain.count))
        #expect(malformedErrors == Array(repeating: IdentityServerURLError.malformed, count: malformed.count))
        #expect(homeserverAccepts == .insecureLocal(try #require(URL(string: "http://localhost:8090"))))
    }

    /// An accepted URL loses its trailing slash and the case of its scheme and host; its `id_server` name is the host
    /// with the port when one is named; and the URL text round-trips through its JSON form.
    @Test func identityUrlNormalisesAndNamesItsServer() throws {
        // Arrange
        let texts = [" HTTPS://ID.Example.org/ ", "https://id.example.org:8443/path/", "https://vector.im"]

        // Act
        let urls = try texts.map { try IdentityServerURL(validating: $0) }
        let decoded = try urls.map { try IdentityServerURL(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }

        // Assert
        #expect(urls.map(\.baseText) == ["https://id.example.org", "https://id.example.org:8443/path", "https://vector.im"])
        #expect(urls.map(\.serverName) == ["id.example.org", "id.example.org:8443", "vector.im"])
        #expect(decoded == urls)
    }

    /// A stored profile whose identity server is the `{"kind", "url"}` object earlier builds wrote, an `http` URL or a
    /// malformed text decodes with no identity server instead of failing; an `https` text decodes as declared.
    @Test func storedProfileKeepsOnlyAValidIdentityServer() throws {
        // Arrange
        let valid = try IdentityServerURL(validating: "https://vector.im")
        let stored = [
            "{\"kind\":\"secure\",\"url\":\"https://vector.im\"}", "\"http://localhost:8090\"", #""not a url""#, "\"https://vector.im\"",
        ]

        // Act
        let profiles = try stored.map { identity in
            try HomeserverProfile(json: try JSONDocument.parse(Array(Self.profile(identity: identity).utf8)).root)
        }

        // Assert
        #expect(profiles.map(\.identityServer) == [.none, .none, .none, .declared(valid)])
        #expect(profiles.map(\.baseURL) == Array(repeating: try HomeserverURL(validating: "https://matrix.example.org"), count: 4))
    }

    /// A persisted profile whose `identity_server` member is `identity`.
    private static func profile(identity: String) -> String {
        "{\"base_url\":{\"kind\":\"secure\",\"url\":\"https://matrix.example.org\"},\"identity_server\":"
            + identity + #","versions":{"versions":["v1.11"]},"auth":{"kind":"legacy","flows":{"flows":[{"type":"m.login.password"}]}}}"#
    }

    /// Why `text` is refused, or `nil` when it is accepted.
    private static func rejection(of text: String) -> IdentityServerURLError? {
        do throws(IdentityServerURLError) {
            _ = try IdentityServerURL(validating: text)
            return nil
        } catch {
            return error
        }
    }
}
