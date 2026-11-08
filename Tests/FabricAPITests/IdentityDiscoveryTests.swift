import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// Discovery step 6 (client-server-api/_index.md:461-466): a declared identity server is validated like the
/// homeserver, with `/_matrix/identity/v2` as the endpoint to connect to, and an `https` base URL
/// (identity-service-api.md:37-39). Weaker oracle: the answers are scripted from the specification; the executor's
/// requests are checked by `SignInFlowsTests` and the wire by `IdentityScopeTests`.
struct IdentityDiscoveryTests {
    /// A declared `base_url` that is not a URL, or a plain `http` one even to a local host, fails discovery as
    /// `FAIL_ERROR` before anything is sent; an `https` one is checked with `GET /_matrix/identity/v2` sent together
    /// with `/versions`.
    @Test func identityServerIsValidatedLikeTheHomeserver() throws {
        // Arrange
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        let identity = try IdentityServerURL(validating: "https://id.example.org")

        // Act
        let notURL = try Self.afterWellKnown(identity: "not a url")
        let plain = try Self.afterWellKnown(identity: "http://id.example.org")
        let local = try Self.afterWellKnown(identity: "http://localhost:8090")
        let secure = try Self.afterWellKnown(identity: "https://id.example.org/")

        // Assert
        #expect(notURL == .finished(.failed(.identityServerInvalid)))
        #expect(plain == .finished(.failed(.identityServerInvalid)))
        #expect(local == .finished(.failed(.identityServerInvalid)))
        #expect(secure == .send([.versions(base), .identityStatus(identity)]))
    }

    /// A status check answered 404 or 503, one that never reached the server, or one whose 200 body is not an
    /// object ends discovery with the identity server unreachable, whichever order the two answers take; a status
    /// check that answered an object lets discovery go on to the sign-in probes and the profile names the server.
    @Test func identityStatusFailuresEndDiscoveryAndAnObjectAnswerKeepsTheServer() throws {
        // Arrange
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        let identity = try IdentityServerURL(validating: "https://id.example.org")
        let notObject = Self.decodingFailure(body: Array("[]".utf8))

        // Act
        let missing = try Self.afterVersionsAndStatus(.failure(.rejected(.unrecognized, status: 404)), statusFirst: false)
        let unavailable = try Self.afterVersionsAndStatus(.failure(.serverUnavailable(status: 503)), statusFirst: true)
        let refused = try Self.afterVersionsAndStatus(.failure(.connectivity(.refused)), statusFirst: false)
        let wrongShape = try Self.afterVersionsAndStatus(.failure(notObject), statusFirst: true)
        let answered = try Self.afterVersionsAndStatus(.success(.identityStatus), statusFirst: true)
        var machine = try Self.machine(identity: "https://id.example.org")
        _ = machine.receive(.identityStatus(identity), .success(.identityStatus))
        _ = machine.receive(.versions(base), .success(.versions(Self.versions)))
        let profile = machine.receive(.loginFlows(base), .success(.loginFlows(Self.flows)))
        let ready = machine.receive(.authMetadata(base), .failure(.rejected(.unrecognized, status: 404)))

        // Assert
        #expect(missing == .finished(.failed(.identityServerUnreachable(.rejected(.unrecognized, status: 404)))))
        #expect(unavailable == .finished(.failed(.identityServerUnreachable(.serverUnavailable(status: 503)))))
        #expect(refused == .finished(.failed(.identityServerUnreachable(.connectivity(.refused)))))
        #expect(wrongShape == .finished(.failed(.identityServerUnreachable(notObject))))
        #expect(answered == .send([.authMetadata(base), .loginFlows(base)]))
        #expect(profile == .waiting)
        #expect(
            ready
                == .finished(
                    .ready(HomeserverProfile(baseURL: base, identityServer: .declared(identity), versions: Self.versions, auth: .legacy(Self.flows)))))
    }

    /// A `/versions` failure is reported before a failed status check: the homeserver is the server the user asked
    /// for, so its problem is the one the sheet names.
    @Test func versionsFailureWinsOverAFailedStatusCheck() throws {
        // Arrange
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        let identity = try IdentityServerURL(validating: "https://id.example.org")
        var machine = try Self.machine(identity: "https://id.example.org")

        // Act
        let first = machine.receive(.identityStatus(identity), .failure(.connectivity(.dns)))
        let last = machine.receive(.versions(base), .failure(.serverUnavailable(status: 502)))

        // Assert
        #expect(first == .waiting)
        #expect(last == .finished(.failed(.versionsUnreachable(.serverUnavailable(status: 502)))))
    }

    /// `m.identity_server` without `base_url` (absent or `null`) asks the user (step 6's `FAIL_PROMPT`), naming the
    /// homeserver the document gave, which Use Anyway goes on with and with no identity server (DESIGN 3.22.13): the
    /// document decodes and says the identity server lacks its address; an `m.identity_server` that is not an object,
    /// or whose `base_url` is not a string, still fails the decoding, which asks the user as an unusable document.
    @Test func identityServerWithoutBaseUrlPromptsWithTheHomeserver() throws {
        // Arrange
        let empty = "{\"m.homeserver\":{\"base_url\":\"https://matrix.example.org\"},\"m.identity_server\":{}}"
        let null = "{\"m.homeserver\":{\"base_url\":\"https://matrix.example.org\"},\"m.identity_server\":{\"base_url\":null}}"
        let notObject = "{\"m.homeserver\":{\"base_url\":\"https://matrix.example.org\"},\"m.identity_server\":\"id.example.org\"}"
        let homeserver = try HomeserverURL(validating: "https://matrix.example.org")
        let fallback = try HomeserverURL(validating: "https://example.org")
        let emptyValue = try JSONDocument.parse(Array(empty.utf8)).root.value()

        // Act
        let documents = try [empty, null].map { try ClientWellKnown(json: try JSONDocument.parse(Array($0.utf8)).root) }
        let steps = try documents.map { document in
            var machine = DiscoveryMachine(input: .serverName(try ServerName("example.org")))
            _ = machine.start()
            return machine.receive(.wellKnown(fallback), .success(.wellKnown(document)))
        }

        // Assert
        #expect(documents.allSatisfy { $0.identityServerLacksBaseURL && $0.identityServerBaseURL == nil && $0.homeserverBaseURL == "https://matrix.example.org" })
        #expect(steps == Array(repeating: .finished(.prompt(.identityServerBaseURLMissing(homeserver: homeserver))), count: 2))
        #expect(throws: JSONDecodingError.self) { try ClientWellKnown(json: try JSONDocument.parse(Array(notObject.utf8)).root) }
        #expect(documents[0].jsonValue() == emptyValue)
    }

    /// Without `m.identity_server`, or with a URL entered directly, discovery asks no identity server anything and the
    /// profile names none.
    @Test func noDeclaredIdentityServerAsksNoStatus() throws {
        // Arrange
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        var declared = DiscoveryMachine(input: .serverName(try ServerName("example.org")))
        _ = declared.start()
        var direct = DiscoveryMachine(input: .url(base))

        // Act
        let afterWellKnown = declared.receive(
            .wellKnown(try HomeserverURL(validating: "https://example.org")),
            .success(.wellKnown(ClientWellKnown(homeserverBaseURL: "https://matrix.example.org"))))
        let afterVersions = declared.receive(.versions(base), .success(.versions(Self.versions)))
        let directStart = direct.start()
        let directVersions = direct.receive(.versions(base), .success(.versions(Self.versions)))

        // Assert
        #expect(afterWellKnown == .send([.versions(base)]))
        #expect(afterVersions == .send([.authMetadata(base), .loginFlows(base)]))
        #expect(directStart == .send([.versions(base)]))
        #expect(directVersions == .send([.authMetadata(base), .loginFlows(base)]))
    }

    /// The machine after `.well-known` declared `identity` (base URL `https://matrix.example.org`).
    private static func machine(identity: String) throws -> DiscoveryMachine {
        var machine = DiscoveryMachine(input: .serverName(try ServerName("example.org")))
        _ = machine.start()
        _ = machine.receive(
            .wellKnown(try HomeserverURL(validating: "https://example.org")),
            .success(.wellKnown(ClientWellKnown(homeserverBaseURL: "https://matrix.example.org", identityServerBaseURL: identity))))
        return machine
    }

    /// The step after `.well-known` declared `identity`.
    private static func afterWellKnown(identity: String) throws -> DiscoveryStep {
        var machine = DiscoveryMachine(input: .serverName(try ServerName("example.org")))
        _ = machine.start()
        return machine.receive(
            .wellKnown(try HomeserverURL(validating: "https://example.org")),
            .success(.wellKnown(ClientWellKnown(homeserverBaseURL: "https://matrix.example.org", identityServerBaseURL: identity))))
    }

    /// The step after a usable `/versions` and the status check answered `status`, in the order `statusFirst` says.
    private static func afterVersionsAndStatus(_ status: Result<DiscoveryResponse, NetworkFailure>, statusFirst: Bool) throws -> DiscoveryStep {
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        let identity = try IdentityServerURL(validating: "https://id.example.org")
        var machine = try machine(identity: "https://id.example.org")
        if statusFirst {
            _ = machine.receive(.identityStatus(identity), status)
            return machine.receive(.versions(base), .success(.versions(versions)))
        }
        _ = machine.receive(.versions(base), .success(.versions(versions)))
        return machine.receive(.identityStatus(identity), status)
    }

    /// The failure the coordinator reports for a 200 of the status check carrying `body`.
    private static func decodingFailure(body: [UInt8]) -> NetworkFailure {
        decodingFailure(of: IdentityPingV2.self, body: body)
    }

    /// The failure the coordinator reports for a 200 of `endpoint` carrying `body`: the decoder's error as a protocol
    /// violation; a body that decodes gives a local fault, which no scenario expects.
    private static func decodingFailure<E: Endpoint>(of endpoint: E.Type, body: [UInt8]) -> NetworkFailure {
        do throws(ResponseDecodingError) {
            _ = try E.decode(HTTPResponse(status: 200, body: .memory(body)))
            return .localFault(.unclassifiedTransportOutcome)
        } catch {
            return .protocolViolation(error)
        }
    }

    /// The versions every scenario advertises.
    private static let versions = SupportedVersions(versions: ["v1.1", "v1.11", "v1.13"])

    /// Legacy flows with a password.
    private static let flows = LoginFlows(flows: [LoginFlow(type: .password)])
}
