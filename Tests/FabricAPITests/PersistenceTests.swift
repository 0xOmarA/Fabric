import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// What the account persists from FabricAPI's models, and the browser addresses it builds.
struct PersistenceTests {
    /// A profile and its sign-in methods decode from their persisted form to the same value, for OAuth with
    /// legacy flows, OAuth alone and legacy alone, with and without a declared identity server.
    @Test func homeserverProfilesSurviveTheirPersistedForm() throws {
        // Arrange
        let versions = SupportedVersions(versions: ["v1.1", "v1.11"], unstableFeatures: JSONMap(["org.example.x": true]))
        let flows = LoginFlows(flows: [LoginFlow(type: .password), LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "i", name: UserText("GitHub"))])])
        let metadata = AuthServerMetadata(
            issuer: "https://account.example.org/", authorizationEndpoint: try EndpointURL("https://account.example.org/auth"),
            tokenEndpoint: try EndpointURL("https://account.example.org/token"),
            registrationEndpoint: try EndpointURL("https://account.example.org/register"))
        let secure = try HomeserverURL(validating: "https://matrix.example.org")
        let local = try HomeserverURL(validating: "http://localhost:8008")
        let profiles = [
            HomeserverProfile(baseURL: secure, identityServer: .declared(try IdentityServerURL(validating: "https://vector.im")), versions: versions, auth: .oauth(metadata, legacy: .flows(flows))),
            HomeserverProfile(baseURL: secure, identityServer: .none, versions: versions, auth: .oauth(metadata, legacy: .none)),
            HomeserverProfile(baseURL: local, identityServer: .none, versions: versions, auth: .legacy(flows)),
        ]

        // Act
        let decoded = try profiles.map { try HomeserverProfile(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }

        // Assert
        #expect(decoded == profiles)
    }

    /// A profile whose sign-in kind is not one this build knows does not decode, instead of becoming a
    /// profile with no way to sign in.
    @Test func unknownAuthenticationKindFailsOnItsKey() throws {
        // Arrange
        let view = try JSONDocument.parse(Array("{\"kind\":\"passkey\"}".utf8)).root

        // Act
        let failure = #expect(throws: JSONDecodingError.self) { try AuthenticationOptions(json: view) }

        // Assert
        #expect(failure?.path == [.key("kind")])
    }

    /// Server facts persist with each fact's knowledge state: known values, confirmed absence, unknown and
    /// unavailable reasons, and a fact missing from an older document is unknown, never absent.
    @Test func serverFactsKeepEveryKnowledgeState() throws {
        // Arrange
        let versions = SupportedVersions(versions: ["v1.12"])
        let facts = ServerFacts(
            versions: .known(versions), capabilities: .confirmedAbsent, mediaConfig: .unknown(.notReportedByServer),
            authMetadata: .unavailable(.transient(code: -25_308)), refreshedAt: try CommitSeq(42))
        let older = try JSONDocument.parse(Array("{\"refreshed_at\":7,\"versions\":{\"state\":\"unavailable\",\"reason\":\"locked\"}}".utf8)).root

        // Act
        let decoded = try ServerFacts(json: try JSONDocument.parse(facts.jsonValue().encoded()).root)
        let fromOlder = try ServerFacts(json: older)

        // Assert
        #expect(decoded == facts)
        #expect(decoded.mediaEndpointGeneration == .authenticated)
        #expect(fromOlder.versions == .unavailable(.locked))
        #expect(fromOlder.capabilities == .unknown(.notYetLoaded))
        #expect(fromOlder.mediaEndpointGeneration == .unknown)
    }

    /// Every store failure class of an unavailable fact persists under its own name and decodes to the same
    /// class, so a store failure is never written or read back as an OS status code.
    @Test func storeFailureUnavailabilityKeepsItsClass() throws {
        // Arrange
        let reasons = StoreUnavailability.allCases.map { Unavailability.storeFailed($0) }
        let documents = try reasons.map { reason in
            ServerFacts(
                versions: .unavailable(reason), capabilities: .confirmedAbsent, mediaConfig: .unknown(.notYetLoaded),
                authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(1))
        }

        // Act
        let persisted = try documents.map { try JSONDocument.parse($0.jsonValue().encoded()).root }
        let names = try persisted.map { try $0["versions"]?.decode(String.self, at: "reason") }
        let decoded = try persisted.map { try ServerFacts(json: $0) }

        // Assert
        #expect(names == ["storeFailed:transient", "storeFailed:full", "storeFailed:fatal", "storeFailed:ownershipLost", "storeFailed:localFault"])
        #expect(decoded.map(\.versions) == reasons.map { Knowledge<SupportedVersions>.unavailable($0) })
    }

    /// A persisted state of a fact this build does not know fails on the state key.
    @Test func unknownKnowledgeStateFailsOnItsKey() throws {
        // Arrange
        let view = try JSONDocument.parse(Array("{\"refreshed_at\":1,\"versions\":{\"state\":\"maybe\"}}".utf8)).root

        // Act
        let failure = #expect(throws: JSONDecodingError.self) { try ServerFacts(json: view) }

        // Assert
        #expect(failure?.path == [.key("versions"), .key("state")])
    }

    /// The single sign-on address names the homeserver's redirect endpoint, the channel's one callback
    /// scheme with the attempt's identifier as `redirectUrl` (percent-encoded whole, so the identifier comes back
    /// in the callback's query) and, for a listed provider, its identifier as a path segment. The second address is the
    /// development channel's on purpose, to show the scheme follows the channel.
    @Test func ssoRedirectUrlCarriesTheCallbackSchemeAttemptAndProvider() throws {
        // Arrange
        let homeserver = try HomeserverURL(validating: "https://matrix.example.org")
        let first = SSOAttemptIdentifier.random()
        let second = SSOAttemptIdentifier.random()

        // Act
        let general = try SSORedirectLocator.url(
            on: homeserver, provider: .homeserverChoice, intent: .signIn, channel: .tests, attempt: first)
        let provider = try SSORedirectLocator.url(
            on: homeserver, provider: .identityProvider("com.example.idp/github"), intent: .signUp, channel: .development,
            attempt: second)

        // Assert
        #expect(
            general.absoluteString
                == "https://matrix.example.org/_matrix/client/v3/login/sso/redirect?redirectUrl=\(Channel.tests.bundleIdentifier)%3A%2Fsso%2Fcallback%3Fattempt%3D\(first.text)&action=login")
        #expect(
            provider.absoluteString
                == "https://matrix.example.org/_matrix/client/v3/login/sso/redirect/com.example.idp%2Fgithub?redirectUrl=app.fabric.mac.dev%3A%2Fsso%2Fcallback%3Fattempt%3D\(second.text)&action=register")
    }
}
