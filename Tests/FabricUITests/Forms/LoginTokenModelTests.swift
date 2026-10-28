import FabricAPI
import FabricAccount
import FabricCore
import Synchronization
import Testing

@testable import FabricUI

/// A login-token issuer whose availability the test reports and whose request answers as scripted.
final class ScriptedLoginTokenIssuer: LoginTokenIssuing, Sendable {
    /// The availabilities `followAvailability` reports, in order.
    private let reports: AsyncStream<LoginTokenAvailability>
    /// Adds a report.
    private let reporter: AsyncStream<LoginTokenAvailability>.Continuation
    /// What a request answers; it may ask the responder first.
    private let answer: @Sendable (any UIAResponder) async -> LoginTokenIssue
    /// The number of requests made.
    private let requests = Mutex(0)

    /// An issuer reporting `initial` first, answering requests with `answer`.
    init(initial: LoginTokenAvailability, answer: @escaping @Sendable (any UIAResponder) async -> LoginTokenIssue = { _ in .cancelled }) {
        (reports, reporter) = AsyncStream.makeStream(of: LoginTokenAvailability.self)
        self.answer = answer
        reporter.yield(initial)
    }

    /// The number of requests made so far.
    var requestCount: Int {
        requests.withLock { $0 }
    }

    /// Reports `availability` to the follower.
    func report(_ availability: LoginTokenAvailability) {
        reporter.yield(availability)
    }

    /// Not read by the model.
    func availability() async -> LoginTokenAvailability {
        .unavailable(.notYetKnown)
    }

    /// Reports every availability the test added.
    func followAvailability(_ report: @escaping @MainActor @Sendable (LoginTokenAvailability) -> Void) async {
        for await availability in reports {
            await report(availability)
        }
    }

    /// Counts the request and answers it.
    func issue(responder: any UIAResponder) async -> LoginTokenIssue {
        requests.withLock { $0 += 1 }
        return await answer(responder)
    }
}

/// Settings › Accounts' "Sign in another device": the `m.get_login_token` gate, the request through the authentication
/// sheet, the countdown that clears the token, and every way a request ends.
@MainActor
struct LoginTokenModelTests {
    /// The token every issuing scenario receives.
    nonisolated private static let token = LoginTokenText("syt_login_token_ABC")

    /// A model over `issuer`, following its availability, with the countdown on `clock`.
    private static func model(_ issuer: ScriptedLoginTokenIssuer, clock: ManualTestClock = ManualTestClock()) async -> LoginTokenModel {
        let model = LoginTokenModel(issuer: issuer, stages: UIAStageModel(), clock: clock)
        model.start()
        _ = await awaitState(of: model) { $0.availability != .unavailable(.notYetKnown) }
        return model
    }

    /// The capability decides: absent, `enabled: false` and `enabled: true` give not advertised, disabled and available;
    /// only the last offers the action, and generating where it is not offered sends nothing.
    @Test func loginTokenIsOfferedOnlyWhenTheCapabilityIsEnabled() async throws {
        // Arrange
        let capabilities: [Knowledge<ServerCapabilities>] = [
            .known(ServerCapabilities()),
            .known(ServerCapabilities(getLoginToken: BooleanCapability(enabled: false))),
            .known(ServerCapabilities(getLoginToken: BooleanCapability(enabled: true))),
        ]
        let issuers = capabilities.map {
            ScriptedLoginTokenIssuer(initial: LoginTokenAvailability(api: .legacy, access: .member, capabilities: $0)) { _ in .issued(Self.token, lifetime: .seconds(120)) }
        }
        var models: [LoginTokenModel] = []
        for issuer in issuers {
            models.append(await Self.model(issuer))
        }

        // Act
        for model in models {
            model.generate()
        }
        let issued = try #require(models.last)
        _ = await awaitState(of: issued) { if case .showing = $0.activity { true } else { false } }

        // Assert
        #expect(models.map(\.state.availability) == [.unavailable(.notAdvertised), .unavailable(.disabled), .available])
        #expect(models.map(\.offered) == [false, false, true])
        #expect(issuers.map(\.requestCount) == [0, 0, 1])
        #expect(models.dropLast().allSatisfy { $0.state.activity == .idle })
        #expect(issued.state.activity == .showing(Self.token, remaining: .seconds(120)))
    }

    /// Facts that were never read, cannot be read, or say the server has no `/capabilities` offer nothing.
    @Test func unknownOrAbsentCapabilitiesOfferNothing() {
        // Arrange
        let facts: [Knowledge<ServerCapabilities>] = [.unknown(.notYetLoaded), .unavailable(.denied), .confirmedAbsent]

        // Act
        let availabilities = facts.map { LoginTokenAvailability(api: .legacy, access: .member, capabilities: $0) }

        // Assert
        #expect(availabilities == [.unavailable(.notYetKnown), .unavailable(.notYetKnown), .unavailable(.notAdvertised)])
    }

    /// An account signed in through the OAuth 2.0 API is never offered a token, whatever the capability says, since the
    /// endpoint's UIA belongs to the legacy API; the same capabilities offer it to a legacy account.
    @Test func loginTokenIsNeverOfferedToAnAccountSignedInThroughOAuth() {
        // Arrange
        let capabilities: [Knowledge<ServerCapabilities>] = [
            .known(ServerCapabilities(getLoginToken: BooleanCapability(enabled: true))), .known(ServerCapabilities()), .unknown(.notYetLoaded),
        ]

        // Act
        let oauth = capabilities.map { LoginTokenAvailability(api: .oauth, access: .member, capabilities: $0) }
        let legacy = capabilities.map { LoginTokenAvailability(api: .legacy, access: .member, capabilities: $0) }

        // Assert
        #expect(oauth == Array(repeating: .unavailable(.signedInThroughOAuth), count: 3))
        #expect(legacy == [.available, .unavailable(.notAdvertised), .unavailable(.notYetKnown)])
    }

    /// A guest is never offered a token, whatever the capability says and whichever API issued its tokens, since a
    /// guest's operations (`guest_access.md`) do not include `POST /login/get_token`; the same capabilities offer it to a
    /// member signed in through the legacy API.
    @Test func loginTokenIsNeverOfferedToAGuest() {
        // Arrange
        let capabilities: [Knowledge<ServerCapabilities>] = [
            .known(ServerCapabilities(getLoginToken: BooleanCapability(enabled: true))), .known(ServerCapabilities()), .unknown(.notYetLoaded),
        ]

        // Act
        let legacyGuest = capabilities.map { LoginTokenAvailability(api: .legacy, access: .guest, capabilities: $0) }
        let oauthGuest = capabilities.map { LoginTokenAvailability(api: .oauth, access: .guest, capabilities: $0) }
        let member = capabilities.map { LoginTokenAvailability(api: .legacy, access: .member, capabilities: $0) }

        // Assert
        #expect(legacyGuest == Array(repeating: .unavailable(.guestAccount), count: 3))
        #expect(oauthGuest == Array(repeating: .unavailable(.guestAccount), count: 3))
        #expect(member == [.available, .unavailable(.notAdvertised), .unavailable(.notYetKnown)])
    }

    /// A rate-limit answer holds the account in a wait counted down from the server's delay: asking again or closing the
    /// sheet does nothing while it runs, and once it has passed a new request is sent.
    @Test func rateLimitedRequestWaitsBeforeAnotherCodeMayBeRequested() async throws {
        // Arrange
        let clock = ManualTestClock()
        let answers = Mutex<[LoginTokenIssue]>([.rateLimited(retryAfter: .seconds(30)), .issued(Self.token, lifetime: .seconds(120))])
        let issuer = ScriptedLoginTokenIssuer(initial: .available) { _ in answers.withLock { $0.removeFirst() } }
        let model = await Self.model(issuer, clock: clock)
        model.generate()
        let limited = await awaitState(of: model) { if case .rateLimited = $0.activity { true } else { false } }
        await yieldUntil { clock.sleeperCount == 1 }

        // Act
        model.generate()
        model.dismiss()
        let whileWaiting = model.state.activity
        let requestsWhileWaiting = issuer.requestCount
        clock.advance(by: .seconds(29))
        let lastSecond = await awaitState(of: model) { $0.activity == .rateLimited(remaining: .seconds(1)) }
        await yieldUntil { clock.sleeperCount == 1 }
        clock.advance(by: .seconds(1))
        let waited = await awaitState(of: model) { $0.activity == .idle }
        model.generate()
        let shown = await awaitState(of: model) { if case .showing = $0.activity { true } else { false } }

        // Assert
        #expect(limited.activity == .rateLimited(remaining: .seconds(30)))
        #expect(whileWaiting == .rateLimited(remaining: .seconds(30)))
        #expect(requestsWhileWaiting == 1)
        #expect(lastSecond.activity == .rateLimited(remaining: .seconds(1)))
        #expect(waited == LoginTokenState(availability: .available, activity: .idle))
        #expect(shown.activity == .showing(Self.token, remaining: .seconds(120)))
        #expect(issuer.requestCount == 2)
    }

    /// A token valid for 120 000 ms counts down on the clock and is cleared exactly when the lifetime has passed.
    @Test func loginTokenExpiresAndIsCleared() async throws {
        // Arrange
        let clock = ManualTestClock()
        let issuer = ScriptedLoginTokenIssuer(initial: .available) { _ in .issued(Self.token, lifetime: .milliseconds(120_000)) }
        let model = await Self.model(issuer, clock: clock)
        model.generate()
        let shown = await awaitState(of: model) { if case .showing = $0.activity { true } else { false } }
        await yieldUntil { clock.sleeperCount == 1 }

        // Act
        clock.advance(by: .seconds(119))
        let lastSecond = await awaitState(of: model) { $0.activity == .showing(Self.token, remaining: .seconds(1)) }
        await yieldUntil { clock.sleeperCount == 1 }
        clock.advance(by: .seconds(1))
        let ended = await awaitState(of: model) { $0.activity == .expired }
        await yieldUntil { model.runningTasks == 1 }

        // Assert
        #expect(shown.activity == .showing(Self.token, remaining: .seconds(120)))
        #expect(lastSecond.activity == .showing(Self.token, remaining: .seconds(1)))
        #expect(ended == LoginTokenState(availability: .available, activity: .expired))
        #expect(model.runningTasks == 1)
    }

    /// The server's password stage is asked through the shared authentication sheet; the password the user enters
    /// answers it, and the token the server then issues is shown.
    @Test func generatingAsksForThePasswordThroughTheSheetAndShowsTheToken() async throws {
        // Arrange
        let stage = UIAStageRequest(session: nil, step: .collectPassword(.user("@ada:example.org")), previousAttempt: .none)
        let answers = Mutex<[UIAAnswer]>([])
        let issuer = ScriptedLoginTokenIssuer(initial: .available) { responder in
            let answer = await responder.respond(to: stage)
            answers.withLock { $0.append(answer) }
            return answer == .password(Passphrase("correct horse")) ? .issued(Self.token, lifetime: .seconds(120)) : .cancelled
        }
        let model = await Self.model(issuer)
        model.generate()
        let asked = await awaitState(of: model.stages) { $0 != .idle }

        // Act
        model.stages.submitPassword("correct horse")
        let shown = await awaitState(of: model) { if case .showing = $0.activity { true } else { false } }

        // Assert
        #expect(asked == .asking(stage))
        #expect(answers.withLock { $0 } == [.password(Passphrase("correct horse"))])
        #expect(shown.activity == .showing(Self.token, remaining: .seconds(120)))
        #expect(model.stages.state == .idle)
    }

    /// Cancelling the authentication returns to idle without a notice; a refusal and a lost connection are shown as
    /// their typed failures; a server whose facts turned the capability off by the time of the request hides the action.
    @Test func everyEndOfARequestIsTyped() async throws {
        // Arrange
        let ends: [LoginTokenIssue] = [
            .cancelled, .failed(.refused(.forbidden)), .failed(.connection(.offline)), .unavailable(.disabled),
        ]
        var models: [LoginTokenModel] = []
        for end in ends {
            models.append(await Self.model(ScriptedLoginTokenIssuer(initial: .available) { _ in end }))
        }

        // Act
        var states: [LoginTokenState] = []
        for model in models {
            model.generate()
            states.append(await awaitState(of: model) { $0.activity != .authenticating })
        }

        // Assert
        #expect(
            states == [
                LoginTokenState(availability: .available, activity: .idle),
                LoginTokenState(availability: .available, activity: .failed(.refused(.forbidden))),
                LoginTokenState(availability: .available, activity: .failed(.connection(.offline))),
                LoginTokenState(availability: .unavailable(.disabled), activity: .idle),
            ])
        #expect(models.map(\.offered) == [true, true, true, false])
    }

    /// The authentication's failures map to the model's outcomes: the user's cancel, the server's refusal, a request
    /// without an answer, an exchange Fabric cannot complete, and a rate limit with its stated wait or the minute
    /// `login_token.yaml` suggests when it states none.
    @Test func authenticationFailuresMapToTypedOutcomes() {
        // Arrange
        let failures: [UIAFailure] = [
            .abandoned(.cancelledByUser), .abandoned(.failed(.rejected(.forbidden, status: 403))), .abandoned(.failed(.connectivity(.noPath))),
            .abandoned(.unsupported([])), .abandoned(.failed(.rateLimited(retryAfter: .seconds(12)))),
            .abandoned(.failed(.rateLimited(retryAfter: nil))),
        ]

        // Act
        let outcomes = failures.map(AccountLoginTokens.issue(of:))

        // Assert
        #expect(
            outcomes == [
                .cancelled, .failed(.refused(.forbidden)), .failed(.connection(.offline)), .failed(.authenticationAbandoned(.unsupported([]))),
                .rateLimited(retryAfter: .seconds(12)), .rateLimited(retryAfter: .seconds(60)),
            ])
    }

    /// Dismissing a shown token clears it and stops its countdown; a later change of the facts still reaches the model.
    @Test func dismissingClearsTheTokenAndTheFactsKeepFollowing() async throws {
        // Arrange
        let clock = ManualTestClock()
        let issuer = ScriptedLoginTokenIssuer(initial: .available) { _ in .issued(Self.token, lifetime: .seconds(120)) }
        let model = await Self.model(issuer, clock: clock)
        model.generate()
        _ = await awaitState(of: model) { if case .showing = $0.activity { true } else { false } }

        // Act
        model.dismiss()
        await yieldUntil { model.runningTasks == 1 }
        issuer.report(.unavailable(.disabled))
        let followed = await awaitState(of: model) { !$0.availability.isAvailable }

        // Assert
        #expect(followed == LoginTokenState(availability: .unavailable(.disabled), activity: .idle))
        #expect(model.runningTasks == 1)
        #expect(clock.sleeperCount == 0)
    }
}

/// Whether an availability offers the action, for readable predicates.
extension LoginTokenAvailability {
    /// Whether it is `available`.
    fileprivate var isAvailable: Bool {
        self == .available
    }
}
