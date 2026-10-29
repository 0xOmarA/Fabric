import FabricAPI
import FabricAccount
import FabricCore
import Testing

@testable import FabricUI

/// `UIAStageModel`: the sheet that answers the user stages of an interactive exchange.
@MainActor
struct UIAStageModelTests {
    /// A password stage of the scenarios.
    private static let passwordStage = UIAStageRequest(session: nil, step: .collectPassword(.user("ada")), previousAttempt: .none)

    /// A password stage the server rejected once.
    private static let rejectedPasswordStage = UIAStageRequest(
        session: nil, step: .collectPassword(.user("ada")), previousAttempt: .rejected(.forbidden))

    /// Runs the exchange side: asks `model` and returns the answer.
    private static func ask(_ model: UIAStageModel, _ request: UIAStageRequest) async -> UIAAnswer {
        await model.respond(to: request)
    }

    /// The password the user types resumes the suspended exchange and clears the sheet.
    @Test(.timeLimit(.minutes(1))) func typedPasswordAnswersTheSuspendedExchange() async {
        // Arrange
        let model = UIAStageModel()
        async let answer = Self.ask(model, Self.passwordStage)
        let asking = await awaitState(of: model) { $0 != .idle }

        // Act
        model.submitPassword("correct horse")

        // Assert
        #expect(asking == .asking(Self.passwordStage))
        #expect(await answer == .password(Passphrase("correct horse")))
        #expect(model.state == .idle)
    }

    /// A rejected stage is shown again with the rejection attached, and the exchange stays open until cancelled.
    @Test(.timeLimit(.minutes(1))) func rejectedStageIsShownWithItsRejectionAndCancelEndsTheExchange() async {
        // Arrange
        let model = UIAStageModel()
        async let answer = Self.ask(model, Self.rejectedPasswordStage)
        let asking = await awaitState(of: model) { $0 != .idle }

        // Act
        model.cancel()

        // Assert
        #expect(asking == .asking(Self.rejectedPasswordStage))
        #expect(await answer == .cancel)
        #expect(model.state == .idle)
    }

    /// A second stage while one waits cancels the first, so no exchange stays suspended without a sheet.
    @Test(.timeLimit(.minutes(1))) func secondStageCancelsTheFirstAndShowsItself() async {
        // Arrange
        let model = UIAStageModel()
        async let first = Self.ask(model, Self.passwordStage)
        _ = await awaitState(of: model) { $0 == .asking(Self.passwordStage) }

        // Act
        async let second = Self.ask(model, UIAStageRequest(session: nil, step: .collectRegistrationToken, previousAttempt: .none))
        let firstAnswer = await first
        let shown = await awaitState(of: model) { $0 != .asking(Self.passwordStage) && $0 != .idle }
        model.submitRegistrationToken(" token-1 ")

        // Assert
        #expect(firstAnswer == .cancel)
        #expect(shown == .asking(UIAStageRequest(session: nil, step: .collectRegistrationToken, previousAttempt: .none)))
        #expect(await second == .registrationToken("token-1"))
    }

    /// Terms, an email address and its confirmation are answered with what the user did.
    @Test(.timeLimit(.minutes(1))) func termsEmailAndConfirmationAreAnsweredAsTheUserDidThem() async throws {
        // Arrange
        let model = UIAStageModel()
        let policies = try AuthFixtures.termsPolicies()
        let terms = UIAStageRequest(session: nil, step: .acceptTerms(policies), previousAttempt: .none)
        let email = UIAStageRequest(session: nil, step: .collectEmailAddress, previousAttempt: .none)
        let validation = UIAStageRequest(
            session: nil, step: .awaitEmailValidation(ThreePidValidation(sid: "sid", clientSecret: "secret")), previousAttempt: .none)

        // Act
        async let termsAnswer = Self.ask(model, terms)
        _ = await awaitState(of: model) { $0 != .idle }
        for policy in policies {
            model.setAccepted(policy.id, true)
        }
        model.acceptTerms()
        let accepted = await termsAnswer
        async let emailAnswer = Self.ask(model, email)
        _ = await awaitState(of: model) { $0 == .asking(email) }
        model.submitEmailAddress("  ada@example.org ")
        let address = await emailAnswer
        async let validationAnswer = Self.ask(model, validation)
        _ = await awaitState(of: model) { $0 == .asking(validation) }
        model.confirmEmail()
        let confirmed = await validationAnswer

        // Assert
        #expect(accepted == .acceptedTerms)
        #expect(address == .emailAddress("ada@example.org"))
        #expect(confirmed == .emailConfirmed)
    }

    /// With two policies, accepting while only one is ticked leaves the stage shown and the exchange suspended;
    /// once both are ticked the acceptance answers it. Unticking takes a policy back out.
    @Test(.timeLimit(.minutes(1))) func termsAreAnsweredOnlyOnceEveryPolicyIsTicked() async throws {
        // Arrange
        let model = UIAStageModel()
        let policies = try AuthFixtures.termsPolicies()
        let terms = UIAStageRequest(session: nil, step: .acceptTerms(policies), previousAttempt: .none)
        async let answer = Self.ask(model, terms)
        _ = await awaitState(of: model) { $0 != .idle }

        // Act
        let before = model.canAcceptTerms
        model.setAccepted("privacy_policy", true)
        model.setAccepted("terms_of_service", true)
        model.setAccepted("terms_of_service", false)
        model.setAccepted("cookie_policy", true)
        model.acceptTerms()
        let afterOne = (state: model.state, ticked: model.acceptedPolicies, ready: model.canAcceptTerms)
        model.setAccepted("terms_of_service", true)
        let ready = model.canAcceptTerms
        model.acceptTerms()

        // Assert
        #expect(!before)
        guard case .acceptingTerms(let shown) = afterOne.state else {
            Issue.record("the terms stage was answered with one policy ticked: \(afterOne.state)")
            return
        }
        #expect(shown.request == terms)
        #expect(afterOne.ticked == ["privacy_policy"])
        #expect(!afterOne.ready)
        #expect(ready)
        #expect(await answer == .acceptedTerms)
        #expect(model.state == .idle)
    }

    /// Ticks belong to one request: the server asking the terms again (a rejection attached) shows them unticked.
    @Test(.timeLimit(.minutes(1))) func termsTicksResetForEachRequest() async throws {
        // Arrange
        let model = UIAStageModel()
        let policies = try AuthFixtures.termsPolicies()
        let first = UIAStageRequest(session: nil, step: .acceptTerms(policies), previousAttempt: .none)
        let again = UIAStageRequest(session: nil, step: .acceptTerms(policies), previousAttempt: .rejected(.forbidden))
        async let firstAnswer = Self.ask(model, first)
        _ = await awaitState(of: model) { $0 != .idle }
        for policy in policies {
            model.setAccepted(policy.id, true)
        }

        // Act
        async let secondAnswer = Self.ask(model, again)
        let cancelled = await firstAnswer
        let shown = await awaitState(of: model) { state in
            if case .acceptingTerms(let terms) = state { terms.request == again } else { false }
        }
        let ticked = model.acceptedPolicies
        model.acceptTerms()
        let unanswered = model.state
        model.cancel()

        // Assert
        #expect(cancelled == .cancel)
        guard case .acceptingTerms(let terms) = shown else {
            Issue.record("the re-asked terms were not shown: \(shown)")
            return
        }
        #expect(terms.accepted.isEmpty)
        #expect(ticked.isEmpty)
        #expect(unanswered == shown)
        #expect(await secondAnswer == .cancel)
    }

    /// An answer with nothing waiting changes nothing.
    @Test func answerWithNoStageWaitingChangesNothing() {
        // Arrange
        let model = UIAStageModel()

        // Act
        model.submitPassword("late")
        model.cancel()

        // Assert
        #expect(model.state == .idle)
    }
}
