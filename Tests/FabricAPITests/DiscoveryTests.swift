import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The discovery algorithm as a pure state machine, and the base URLs it works with.
struct DiscoveryTests {
    /// A server name with a `.well-known` that names another base URL and an identity server, a `/versions` that
    /// advertises v1.x, the identity server's status check and both sign-in probes answering: the machine asks for
    /// `/versions` and the status check together, then the probes, and ends with an OAuth profile whose legacy flows
    /// are present, naming the declared identity server.
    @Test func wellKnownThenVersionsAndIdentityStatusThenParallelProbesYieldProfile() throws {
        // Arrange
        var machine = DiscoveryMachine(input: .serverName(try ServerName("example.org")))
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        let identity = try IdentityServerURL(validating: "https://vector.im")

        // Act
        let start = machine.start()
        let afterWellKnown = machine.receive(
            .wellKnown(try HomeserverURL(validating: "https://example.org")),
            .success(
                .wellKnown(
                    ClientWellKnown(
                        homeserverBaseURL: "https://matrix.example.org/", identityServerBaseURL: "https://vector.im"))))
        let afterVersions = machine.receive(.versions(base), .success(.versions(Self.versions)))
        let afterStatus = machine.receive(.identityStatus(identity), .success(.identityStatus))
        let afterAuth = machine.receive(.authMetadata(base), .success(.authMetadata(try Self.metadata())))
        let afterLogin = machine.receive(.loginFlows(base), .success(.loginFlows(Self.flows)))

        // Assert
        #expect(start == .send([.wellKnown(try HomeserverURL(validating: "https://example.org"))]))
        #expect(afterWellKnown == .send([.versions(base), .identityStatus(identity)]))
        #expect(afterVersions == .waiting)
        #expect(afterStatus == .send([.authMetadata(base), .loginFlows(base)]))
        #expect(afterAuth == .waiting)
        #expect(
            afterLogin
                == .finished(
                    .ready(
                        HomeserverProfile(
                            baseURL: base, identityServer: .declared(identity),
                            versions: Self.versions, auth: .oauth(try Self.metadata(), legacy: .flows(Self.flows))))))
    }

    /// The two sign-in probes may answer in either order; the profile is the same.
    @Test func probeAnswersMayArriveInEitherOrder() throws {
        // Arrange
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        var machine = DiscoveryMachine(input: .url(base))
        _ = machine.start()
        _ = machine.receive(.versions(base), .success(.versions(Self.versions)))

        // Act
        let first = machine.receive(.loginFlows(base), .success(.loginFlows(Self.flows)))
        let second = machine.receive(
            .authMetadata(base), .failure(.rejected(.unrecognized, status: 404)))

        // Assert
        #expect(first == .waiting)
        #expect(
            second
                == .finished(
                    .ready(
                        HomeserverProfile(baseURL: base, identityServer: .none, versions: Self.versions, auth: .legacy(Self.flows)))))
    }

    /// A 404 or a lost connection for `.well-known` means no information: discovery continues with
    /// `https://<server>`; an undecodable document asks the user; an unusable `base_url` fails with its
    /// own problem.
    @Test func wellKnownProblemsMapToTheSpecOutcomes() throws {
        // Arrange
        let fallback = try HomeserverURL(validating: "https://example.org")
        let name = try ServerName("example.org")
        func answer(_ result: Result<DiscoveryResponse, NetworkFailure>) -> DiscoveryStep {
            var machine = DiscoveryMachine(input: .serverName(name))
            _ = machine.start()
            return machine.receive(.wellKnown(fallback), result)
        }

        // Act
        let notFound = answer(.failure(.rejected(.unrecognized, status: 404)))
        let offline = answer(.failure(.connectivity(.dns)))
        let garbage = answer(.failure(.protocolViolation(.malformed(JSONDecodingError(.missingKey("m.homeserver"))))))
        let badURL = answer(.success(.wellKnown(ClientWellKnown(homeserverBaseURL: "not a url"))))
        let publicHTTP = answer(.success(.wellKnown(ClientWellKnown(homeserverBaseURL: "http://matrix.example.org"))))
        let cancelled = answer(.failure(.cancelled))

        // Assert
        #expect(notFound == .send([.versions(fallback)]))
        #expect(offline == .send([.versions(fallback)]))
        #expect(garbage == .finished(.prompt(.wellKnownInvalid)))
        #expect(badURL == .finished(.failed(.baseURLInvalid)))
        #expect(publicHTTP == .finished(.failed(.insecurePublicHost)))
        #expect(cancelled == .finished(.failed(.cancelled)))
    }

    /// `.well-known` is asked of the server name's hostname, its port dropped (spec "Server discovery" steps 2
    /// and 3), for a server name and for a user ID alike; after a 404 the fallback base keeps the port, since
    /// the name says where the server listens. A bracketed IPv6 literal stays whole, and a name without a port
    /// is asked as it is.
    @Test func wellKnownIsFetchedFromTheHostnameWithoutThePort() throws {
        // Arrange
        let hostname = try HomeserverURL(validating: "https://example.org")
        let ported = try HomeserverURL(validating: "https://example.org:8448")
        var byName = DiscoveryMachine(input: .serverName(try ServerName("example.org:8448")))
        var byUser = DiscoveryMachine(input: .userId(try UserId("@ada:example.org:8448")))
        var byAddress = DiscoveryMachine(input: .serverName(try ServerName("[::1]:8448")))
        var plain = DiscoveryMachine(input: .serverName(try ServerName("example.org")))

        // Act
        let nameStart = byName.start()
        let userStart = byUser.start()
        let afterNotFound = byUser.receive(.wellKnown(hostname), .failure(.rejected(.unrecognized, status: 404)))
        let addressStart = byAddress.start()
        let plainStart = plain.start()

        // Assert
        #expect(nameStart == .send([.wellKnown(hostname)]))
        #expect(userStart == .send([.wellKnown(hostname)]))
        #expect(afterNotFound == .send([.versions(ported)]))
        #expect(addressStart == .send([.wellKnown(try HomeserverURL(validating: "https://[::1]"))]))
        #expect(plainStart == .send([.wellKnown(hostname)]))
    }

    /// Only a 404 is the spec's `IGNORE`, and a request that got no HTTP answer is "no information" too (ES
    /// 1.4.3): both go on to `/versions`. Any other non-200 answer (5xx, 403, 400, 401, 429) is `FAIL_PROMPT`
    /// with the failure kept, never a silent fallback. A 200 with an empty body does not decode, which the
    /// coordinator reports as a protocol violation, and asks the user too.
    @Test func wellKnownNon404StatusesPrompt() throws {
        // Arrange
        let wellKnown = try HomeserverURL(validating: "https://example.org")
        let name = try ServerName("example.org")
        func answer(_ failure: NetworkFailure) -> DiscoveryStep {
            var machine = DiscoveryMachine(input: .serverName(name))
            _ = machine.start()
            return machine.receive(.wellKnown(wellKnown), .failure(failure))
        }
        let prompting: [NetworkFailure] = [
            .serverUnavailable(status: 500), .serverUnavailable(status: 502), .serverUnavailable(status: 503),
            .rejected(.forbidden, status: 403), .rejected(.noMatrixBody, status: 400), .rejected(.noMatrixBody, status: 401),
            .rejected(.unrecognized, status: 405), .rateLimited(retryAfter: .seconds(2)), .localFault(.unclassifiedTransportOutcome),
        ]
        let ignoring: [NetworkFailure] = [
            .rejected(.notFound, status: 404), .rejected(.noMatrixBody, status: 404), .rejected(.unrecognized, status: 404),
            .connectivity(.dns), .connectivity(.connectTimeout), .outcomeUnknown(.timedOutAfterSend),
        ]

        // Act
        let prompted = prompting.map(answer)
        let ignored = ignoring.map(answer)
        let emptyBody = answer(Self.decodingFailure(of: GetWellknown.self, body: []))

        // Assert
        #expect(prompted == prompting.map { .finished(.prompt(.wellKnownUnavailable($0))) })
        #expect(ignored == Array(repeating: .send([.versions(wellKnown)]), count: ignoring.count))
        #expect(emptyBody == .finished(.prompt(.wellKnownInvalid)))
    }

    /// A server whose `/versions` fails, or advertises only legacy versions, is not a usable homeserver and
    /// the problem says which.
    @Test func versionsProblemsEndDiscovery() throws {
        // Arrange
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        let legacyOnly = SupportedVersions(versions: ["r0.5.0", "r0.6.1"])
        func answer(_ result: Result<DiscoveryResponse, NetworkFailure>) -> DiscoveryStep {
            var machine = DiscoveryMachine(input: .url(base))
            _ = machine.start()
            return machine.receive(.versions(base), result)
        }

        // Act
        let unreachable = answer(.failure(.serverUnavailable(status: 502)))
        let unsupported = answer(.success(.versions(legacyOnly)))

        // Assert
        #expect(unreachable == .finished(.failed(.versionsUnreachable(.serverUnavailable(status: 502)))))
        #expect(unsupported == .finished(.failed(.unsupportedVersions(legacyOnly))))
    }

    /// With neither OAuth nor legacy flows the server offers no sign-in; a transient failure of a probe is
    /// reported as such instead of being read as "not offered".
    @Test func signInProbeOutcomesAreNeverConfused() throws {
        // Arrange
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        func conclude(auth: Result<DiscoveryResponse, NetworkFailure>, login: Result<DiscoveryResponse, NetworkFailure>) throws -> DiscoveryStep {
            var machine = DiscoveryMachine(input: .url(base))
            _ = machine.start()
            _ = machine.receive(.versions(base), .success(.versions(Self.versions)))
            _ = machine.receive(.authMetadata(base), auth)
            return machine.receive(.loginFlows(base), login)
        }
        let missing = NetworkFailure.rejected(.unrecognized, status: 404)

        // Act
        let none = try conclude(auth: .failure(missing), login: .failure(missing))
        let transient = try conclude(auth: .failure(.connectivity(.refused)), login: .success(.loginFlows(Self.flows)))
        let oauthOnly = try conclude(auth: .success(.authMetadata(try Self.metadata())), login: .failure(.serverUnavailable(status: 500)))

        // Assert
        #expect(none == .finished(.failed(.noSignInMethods)))
        #expect(transient == .finished(.failed(.signInMethodsUnreachable(.connectivity(.refused)))))
        #expect(
            oauthOnly
                == .finished(
                    .ready(
                        HomeserverProfile(
                            baseURL: base, identityServer: .none, versions: Self.versions,
                            auth: .oauth(try Self.metadata(), legacy: .none)))))
    }

    /// Plain http is allowed only to hosts that stay on the local network: loopback, private ranges,
    /// link-local and `.local` names; a trailing slash is dropped; a query, credentials or a scheme other
    /// than http(s) make the text malformed.
    @Test func homeserverUrlValidationDecidesTransportSecurityOnce() throws {
        // Arrange
        let local = ["http://localhost:8008", "http://127.0.0.1:8008", "http://192.168.1.20", "http://10.0.0.5:6167", "http://172.20.1.1", "http://[::1]:8008", "http://mac.local"]
        let publicHosts = ["http://example.org", "http://172.32.0.1", "http://8.8.8.8"]

        // Act
        let localURLs = try local.map { try HomeserverURL(validating: $0) }
        let publicFailures = publicHosts.map(Self.rejection)
        let secure = try HomeserverURL(validating: "https://matrix.example.org/base/")
        let malformed = ["ftp://example.org", "https://", "https://user:pass@example.org", "https://example.org?x=1", "example.org"]
        let malformedErrors = malformed.map(Self.rejection)

        // Assert
        #expect(localURLs.allSatisfy { if case .insecureLocal = $0 { true } else { false } })
        #expect(publicFailures == Array(repeating: HomeserverURLError.insecurePublicHost, count: 3))
        #expect(secure == .secure(try #require(URL(string: "https://matrix.example.org/base"))))
        #expect(secure.baseText == "https://matrix.example.org/base")
        #expect(malformedErrors == [.unsupportedScheme("ftp"), .malformed, .malformed, .malformed, .malformed])
    }

    /// A profile as persisted at login decodes to the same value: the base URL with its security kind, the
    /// declared identity server, the versions and the sign-in methods.
    @Test func homeserverUrlPersistsItsSecurityKind() throws {
        // Arrange
        let secure = try HomeserverURL(validating: "https://matrix.example.org")
        let local = try HomeserverURL(validating: "http://localhost:8008")

        // Act
        let decodedSecure = try HomeserverURL(json: try JSONDocument.parse(secure.jsonValue().encoded()).root)
        let decodedLocal = try HomeserverURL(json: try JSONDocument.parse(local.jsonValue().encoded()).root)
        let forged = try JSONDocument.parse(Array("{\"kind\":\"secure\",\"url\":\"http://localhost:8008\"}".utf8)).root

        // Assert
        #expect(decodedSecure == secure)
        #expect(decodedLocal == local)
        #expect(throws: JSONDecodingError.self) { try HomeserverURL(json: forged) }
    }

    /// Why a base URL text is refused, or `nil` when it is accepted.
    private static func rejection(of text: String) -> HomeserverURLError? {
        do throws(HomeserverURLError) {
            _ = try HomeserverURL(validating: text)
            return nil
        } catch {
            return error
        }
    }

    /// The failure the coordinator reports for a 200 of `endpoint` carrying `body`: the decoder's error as a
    /// protocol violation, as `RequestCoordinator` wraps it; a body that decodes gives a local fault, which no
    /// scenario expects.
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

    /// Authorisation server metadata.
    private static func metadata() throws -> AuthServerMetadata {
        AuthServerMetadata(
            issuer: "https://account.example.org/", authorizationEndpoint: try EndpointURL("https://account.example.org/auth"),
            tokenEndpoint: try EndpointURL("https://account.example.org/token"))
    }
}
