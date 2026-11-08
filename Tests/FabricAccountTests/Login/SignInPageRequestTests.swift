import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestTime
import Testing

/// The requests the sign-in page sends before anyone signs in (DESIGN 3.22.5): the registration probe, `POST /register`
/// with `{}` and no credential, whose answers decide Create Account…, and the identity provider picture, read from the
/// unauthenticated thumbnail. Weaker oracle: answers are scripted from the specification; the integration suite sends
/// both to tuwunel through the fault proxy.
struct SignInPageRequestTests {
    /// The homeserver of every scenario.
    private static let homeserver = try! HomeserverURL(validating: "https://matrix.example.org")

    /// The executor over `sender`; its browser, which these requests never open, is built on the main actor.
    @MainActor
    private static func flows(_ sender: ScriptedSender) -> SignInFlows {
        let time = ManualTimeSource()
        return SignInFlows(
            sender: sender, authenticator: ScriptedBrowser { _, _ in .failure(.cancelledByUser) }, channel: .release,
            estimate: ServerClockEstimate(time: time.timeSource), time: time.timeSource)
    }

    /// The probe is `POST /register` with the body `{}`, no `kind`, and the anonymous scope of the homeserver, so no
    /// access token and no `auth` go out.
    @Test func registrationProbeSendsAnEmptyBodyWithoutACredential() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.register, .failure(.interactiveAuthRequired(UIAChallenge(session: nil, flows: [UIAFlow(stages: [.dummy])]))))

        // Act
        let answer = await Self.flows(sender).probeRegistration(on: Self.homeserver, whenOffline: .failImmediately)

        // Assert
        let sent = try #require(sender.requests(.register).first)
        #expect(answer == .offered(RegistrationOffer(flows: [UIAFlow(stages: [.dummy])])))
        #expect(sender.requests(.register).count == 1)
        #expect(sent.text == "{}")
        #expect(sent.query.isEmpty)
        #expect(sent.scope == .anonymous(Self.homeserver))
    }

    /// A 401 with flows is open registration with those flows; a 401 without flows, a 403, a 404, a 400 and a request
    /// that could not be sent are closed; a 429, a 5xx, an unknown outcome and an offline Mac are temporary, each with
    /// what decides the retry under the probe rule the reset probe shares.
    @Test func registrationProbeAnswersAreOpenClosedOrTemporary() async throws {
        // Arrange
        let sender = ScriptedSender()
        let flows = [UIAFlow(stages: [.registrationToken]), UIAFlow(stages: [.emailIdentity, .terms])]
        let failures: [NetworkFailure] = [
            .interactiveAuthRequired(UIAChallenge(session: try UIASessionID("s1"), flows: flows)),
            .interactiveAuthRequired(UIAChallenge(session: nil, flows: [])),
            .rejected(.forbidden, status: 403), .rejected(.missingToken, status: 401), .rejected(.unrecognized, status: 404),
            .rejected(.badJson, status: 400), .rateLimited(retryAfter: .seconds(9)), .rateLimited(retryAfter: nil),
            .serverUnavailable(status: 503), .outcomeUnknown(.timedOutAfterSend), .connectivity(.noPath),
        ]
        for failure in failures {
            sender.script(.register, .failure(failure))
        }
        let executor = await Self.flows(sender)

        // Act
        var answers: [RegistrationProbeAnswer] = []
        for _ in 0...failures.count {
            answers.append(await executor.probeRegistration(on: Self.homeserver, whenOffline: .failImmediately))
        }

        // Assert
        #expect(
            answers == [
                .offered(RegistrationOffer(flows: flows)), .notOffered, .notOffered, .notOffered, .notOffered, .notOffered,
                .temporary(.rateLimited(retryAfter: .seconds(9))), .temporary(.rateLimited(retryAfter: nil)), .temporary(.unavailable),
                .temporary(.unavailable), .temporary(.offline), .notOffered,
            ])
    }

    /// The picture of a provider is read from the unauthenticated `/_matrix/media/v3/thumbnail` at 32 by 32 pixels,
    /// scaled, in the anonymous scope; its bytes come back as fetched, and a failed or empty read is no picture.
    @Test func identityProviderIconIsReadAnonymouslyFromTheUnauthenticatedThumbnail() async throws {
        // Arrange
        let sender = ScriptedSender()
        let icon = try MxcUri("mxc://example.org/forge-icon")
        let bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        sender.script(.getContentThumbnail, .value(MediaContent(response: HTTPResponse(status: 200, body: .memory(bytes)))))
        sender.script(.getContentThumbnail, .failure(.rejected(.notFound, status: 404)))
        sender.script(.getContentThumbnail, .value(MediaContent(response: HTTPResponse(status: 200, body: .memory([])))))
        let executor = await Self.flows(sender)

        // Act
        let fetched = await executor.identityProviderIcon(icon, on: Self.homeserver)
        let missing = await executor.identityProviderIcon(icon, on: Self.homeserver)
        let empty = await executor.identityProviderIcon(icon, on: Self.homeserver)

        // Assert
        let sent = sender.requests(.getContentThumbnail)
        #expect(fetched == .fetched(bytes))
        #expect(missing == .unavailable)
        #expect(empty == .unavailable)
        #expect(sent.count == 3)
        #expect(sent.allSatisfy { $0.scope == .anonymous(Self.homeserver) })
        #expect(sent.first?.target.hasPrefix("/_matrix/media/v3/thumbnail/example.org/forge-icon") == true)
        #expect(sent.first?.query == [QueryItem(name: "width", value: "32"), QueryItem(name: "height", value: "32"), QueryItem(name: "method", value: "scale")])
    }
}
