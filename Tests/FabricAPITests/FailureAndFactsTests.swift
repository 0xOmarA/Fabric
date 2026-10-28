import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

/// Failure classes, deadlines, credential values and the server facts.
struct FailureAndFactsTests {
    /// Every failure maps to the class its policy row of backbone 5.1 names, and a cancellation, which no
    /// policy handles, has none.
    @Test func everyNetworkFailureMapsToItsPolicyClass() throws {
        // Arrange
        let generation = try CredentialGeneration(3)
        let challenge = UIAChallenge(session: nil, flows: [])
        let cases: [NetworkFailure] = [
            .connectivity(.noPath), .outcomeUnknown(.timedOutAfterSend), .rateLimited(retryAfter: .seconds(4)),
            .rateLimited(retryAfter: nil), .serverUnavailable(status: 502),
            .authentication(.tokenRejected(generation: generation, softLogout: .soft)), .authentication(.refreshRejected),
            .authentication(.accountRestricted(.locked, reason: nil)), .authentication(.notSignedIn), .interactiveAuthRequired(challenge),
            .rejected(.forbidden, status: 403), .protocolViolation(.unreadable(offset: 0)), .cancelled,
            .localFault(.unbuildableRequest(.invalidURL)),
        ]

        // Act
        let classes = cases.map(\.failureClass)

        // Assert
        #expect(
            classes == [
                .connectivity, .outcomeUnknown, .rateLimited(retryAfter: .seconds(4)), .rateLimited(retryAfter: nil),
                .serverTransient, .credentialsRejected, .sessionEnded, .needsUser, .sessionEnded, .needsUser, .permanent,
                .protocolViolation, nil, .localFault,
            ])
    }

    /// The first-byte deadlines of every profile follow the design: 30 s for standard and discovery probes,
    /// the server timeout plus 15 s for a first long poll and plus 120 s doubling, the whole deadline capped at
    /// 15 minutes, for each repeat, 120 s doubling for computed requests, and idle deadlines of 30 s or 60 s.
    @Test func timeoutProfilesGiveTheirDeadlines() {
        // Arrange
        let profiles: [TimeoutProfile] = [
            .standard, .discovery, .longPoll(serverTimeout: .seconds(30), attempt: 0),
            .longPoll(serverTimeout: .seconds(30), attempt: 1), .longPoll(serverTimeout: .seconds(30), attempt: 2),
            .longPoll(serverTimeout: .seconds(30), attempt: 40), .computed(attempt: 0), .computed(attempt: 2), .computed(attempt: 9),
            .computed(attempt: 1_000), .transfer,
        ]

        // Act
        let first = profiles.map(\.firstByteDeadline)
        let idle = profiles.map(\.idleDeadline)

        // Assert
        #expect(
            first == [
                .seconds(30), .seconds(30), .seconds(45), .seconds(150), .seconds(270), .seconds(900), .seconds(120), .seconds(480), .seconds(900),
                .seconds(900), .seconds(60),
            ])
        #expect(idle == [.seconds(30), .seconds(30), .seconds(60), .seconds(60), .seconds(60), .seconds(60), .seconds(60), .seconds(60), .seconds(60), .seconds(60), .seconds(60)])
    }

    /// A credential generation is never negative, and the next one is exactly one more.
    @Test func credentialGenerationRefusesNegativesAndAdvancesByOne() throws {
        // Arrange
        let generation = try CredentialGeneration(7)

        // Act
        let next = try generation.next()
        let negative = #expect(throws: CounterError.self) { try CredentialGeneration(-1) }

        // Assert
        #expect(next.value == 8)
        #expect(next > generation)
        #expect(negative == .negative(-1))
    }

    /// Versions parse in the `v1.x` spelling only, order by number, and decide the media endpoint family:
    /// authenticated from v1.11, legacy before, unknown while nothing was fetched.
    @Test func versionsDecideTheMediaEndpointGeneration() throws {
        // Arrange
        let modern = SupportedVersions(versions: ["r0.6.1", "v1.1", "v1.11", "v1.12.1"])
        let old = SupportedVersions(versions: ["r0.6.1", "v1.1", "v1.10"])
        let ancient = SupportedVersions(versions: ["r0.6.1"])

        // Act
        let parsed = modern.parsed
        let generations: [MediaEndpointGeneration] = [
            MediaEndpointGeneration(versions: .known(modern)), MediaEndpointGeneration(versions: .known(old)),
            MediaEndpointGeneration(versions: .unknown(.notYetLoaded)), MediaEndpointGeneration(versions: .unavailable(.locked)),
        ]

        // Assert
        #expect(parsed == [MatrixVersion(major: 1, minor: 1), MatrixVersion(major: 1, minor: 11), MatrixVersion(major: 1, minor: 12, patch: 1)])
        #expect(parsed.map(\.description) == ["v1.1", "v1.11", "v1.12.1"])
        #expect(MatrixVersion(major: 1, minor: 9) < MatrixVersion(major: 1, minor: 11))
        #expect(MatrixVersion(parsing: "v1") == nil)
        #expect(MatrixVersion(parsing: "r0.6.1") == nil)
        #expect(MatrixVersion(parsing: "v1.x") == nil)
        #expect(generations == [.authenticated, .legacy, .unknown, .unknown])
        #expect(modern.advertisesSupportedVersion && old.advertisesSupportedVersion && !ancient.advertisesSupportedVersion)
    }

    /// The capabilities of a server decode into the nine typed kinds and keep unknown ones raw.
    @Test func capabilitiesDecodeTypedKindsAndKeepCustomOnes() throws {
        // Arrange
        let text = """
            {"capabilities":{"m.change_password":{"enabled":false},"m.room_versions":{"default":"10","available":{"10":"stable","org.example.exp":"unstable","12":"other"}},
            "m.profile_fields":{"enabled":true,"disallowed":["org.example.managed"]},"m.account_moderation":{"suspend":true},
            "m.get_login_token":{"enabled":true},"com.example.custom":{"max":600}}}
            """

        // Act
        let capabilities = try ServerCapabilities(json: try JSONDocument.parse(Array(text.utf8)).root)

        // Assert
        #expect(capabilities.changePassword == BooleanCapability(enabled: false))
        #expect(capabilities.getLoginToken?.enabled == true)
        #expect(capabilities.roomVersions?.defaultVersion == (try RoomVersionId("10")))
        #expect(capabilities.roomVersions?.available.entries[JSONKey("12")] == .unknown("other"))
        #expect(capabilities.roomVersions?.available.entries[JSONKey("org.example.exp")] == .unstable)
        #expect(capabilities.profileFields == ProfileFieldsCapability(enabled: true, disallowed: ["org.example.managed"]))
        #expect(capabilities.accountModeration == AccountModerationCapability(suspend: true))
        #expect(capabilities.setDisplayName == nil)
        #expect(capabilities.custom["com.example.custom"] != nil)
    }

    /// The login flows and the well-known document decode what discovery needs and keep the rest.
    @Test func loginFlowsAndWellKnownDecode() throws {
        // Arrange
        let flows = "{\"flows\":[{\"type\":\"m.login.password\"},{\"type\":\"m.login.token\",\"get_login_token\":true},{\"type\":\"m.login.sso\",\"identity_providers\":[{\"id\":\"idp1\",\"name\":\"GitHub\",\"brand\":\"github\"}]}]}"
        let wellKnown = "{\"m.homeserver\":{\"base_url\":\"https://matrix.example.org\"},\"m.identity_server\":{\"base_url\":\"https://id.example.org\"},\"org.example.extra\":1}"

        // Act
        let login = try LoginFlows(json: try JSONDocument.parse(Array(flows.utf8)).root)
        let document = try ClientWellKnown(json: try JSONDocument.parse(Array(wellKnown.utf8)).root)

        // Assert
        #expect(login.flows.map(\.type) == [.password, .token, .sso])
        #expect(login.flow(of: .token)?.getLoginToken == true)
        #expect(login.flow(of: .sso)?.identityProviders?.first?.id == "idp1")
        #expect(login.flow(of: .applicationService) == nil)
        #expect(document.homeserverBaseURL == "https://matrix.example.org")
        #expect(document.identityServerBaseURL == "https://id.example.org")
        #expect(document.extensions["org.example.extra"] == .number(JSONNumber(1)))
    }

    /// A well-known document without `m.homeserver` does not decode, so discovery can ask the user.
    @Test func wellKnownWithoutHomeserverFails() throws {
        // Arrange
        let view = try JSONDocument.parse(Array("{\"m.identity_server\":{\"base_url\":\"https://id.example.org\"}}".utf8)).root

        // Act
        let failure = #expect(throws: JSONDecodingError.self) { try ClientWellKnown(json: view) }

        // Assert
        #expect(failure?.failure == .missingKey("m.homeserver"))
    }

    /// A malformed event in a response stays inert with its exact bytes instead of failing the response, and
    /// a valid one decodes into its typed envelope.
    @Test func receivedEventStaysInertWhenMalformed() throws {
        // Arrange
        let good = "{\"event_id\":\"$a:s\",\"room_id\":\"!r:s\",\"type\":\"m.room.message\",\"sender\":\"@u:s\",\"origin_server_ts\":1,\"content\":{\"body\":\"hi\"}}"
        let bad = "{\"event_id\":\"$a:s\",\"type\":\"m.room.message\"}"

        // Act
        let valid = try ReceivedEvent(json: try JSONDocument.parse(Array(good.utf8)).root)
        let inert = try ReceivedEvent(json: try JSONDocument.parse(Array(bad.utf8)).root)

        // Assert
        guard case .valid(let event, _) = valid.event else {
            Issue.record("the well-formed event did not decode")
            return
        }
        #expect(event.eventId.rawValue == "$a:s")
        #expect(event.room.rawValue == "!r:s")
        guard case .malformed(let raw, _) = inert.event else {
            Issue.record("the malformed event did not stay inert")
            return
        }
        #expect(String(decoding: raw.bytes, as: UTF8.self) == bad)
        #expect(inert.jsonValue() == (try JSONDocument.parse(Array(bad.utf8)).root.value()))
    }

    /// A 2xx body that is not JSON, or JSON the model refuses, is a decoding error with its reason, so the
    /// classifier can report `protocolViolation`.
    @Test func undecodableSuccessBodiesReportTheirReason() throws {
        // Arrange
        let html = HTTPResponse(status: 200, body: .memory(Array("<html>".utf8)))
        let missing = HTTPResponse(status: 200, body: .memory(Array("{}".utf8)))

        // Act
        let notJSON = #expect(throws: ResponseDecodingError.self) { try SendMessage.decode(html) }
        let malformed = #expect(throws: ResponseDecodingError.self) { try SendMessage.decode(missing) }

        // Assert
        #expect(notJSON == .notJSON(.unexpectedByte(UInt8(ascii: "<"), offset: 0)))
        #expect(malformed == .malformed(JSONDecodingError(path: [.key("event_id")], failure: .missingKey("event_id"))))
    }

    /// Response headers are looked up without regard to case, and the first field of a name wins.
    @Test func responseHeadersAreCaseInsensitive() {
        // Arrange
        let headers = ResponseHeaders(fields: [
            ResponseHeaders.Field(name: "Retry-After", value: "7"), ResponseHeaders.Field(name: "retry-after", value: "9"),
            ResponseHeaders.Field(name: "Date", value: "Wed, 21 Oct 2015 07:28:00 GMT"),
        ])

        // Act
        let retry = headers.value(of: "RETRY-AFTER")
        let missing = headers.value(of: "X-Missing")

        // Assert
        #expect(retry == "7")
        #expect(missing == nil)
        #expect(headers.value(of: "date") == "Wed, 21 Oct 2015 07:28:00 GMT")
    }

    /// Why an endpoint URL text is refused, or `nil` when it is accepted.
    private static func rejection(of text: String) -> EndpointURLError? {
        do throws(EndpointURLError) {
            _ = try EndpointURL(text)
            return nil
        } catch {
            return error
        }
    }

    /// An endpoint URL must be absolute http(s) with a host; a form body encodes each name and value.
    @Test func endpointUrlsAndFormBodiesAreValidatedAndEncoded() throws {
        // Arrange
        let valid = try EndpointURL("https://auth.example.org/token")
        let failures = ["/relative", "ftp://example.org", "https://", "https:///path"].map(Self.rejection)
        let form = FormBody(fields: [QueryItem(name: "redirect uri", value: "a&b=c d"), QueryItem(name: "n", value: "é")])

        // Act
        let bytes = String(decoding: form.bytes, as: UTF8.self)

        // Assert
        #expect(valid.text == "https://auth.example.org/token")
        #expect(failures == [.notAbsolute, .unsupportedScheme, .missingHost, .missingHost])
        #expect(bytes == "redirect%20uri=a%26b%3Dc%20d&n=%C3%A9")
    }
}
