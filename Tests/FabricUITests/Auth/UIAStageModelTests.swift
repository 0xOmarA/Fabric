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
    @Test(.timeLimit(.minutes(1))) func termsEmailAndConfirmationAreAnsweredAsTheUserDidThem() async {
        // Arrange
        let model = UIAStageModel()
        let terms = UIAStageRequest(session: nil, step: .acceptTerms([]), previousAttempt: .none)
        let email = UIAStageRequest(session: nil, step: .collectEmailAddress, previousAttempt: .none)
        let validation = UIAStageRequest(
            session: nil, step: .awaitEmailValidation(ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: nil)), previousAttempt: .none)

        // Act
        async let termsAnswer = Self.ask(model, terms)
        _ = await awaitState(of: model) { $0 == .asking(terms) }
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
