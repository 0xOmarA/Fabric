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

    /// Starts the exchange side as a tracked task of `activity`: it asks `model` and keeps the answer. The exchange waits
    /// for the user as an external wait, so `activity.quiescent()` returns once the sheet asks or the exchange ended, and
    /// a sheet that does not ask, or an answer that does not end the exchange, fails the assertions at once.
    private static func ask(_ model: UIAStageModel, _ request: UIAStageRequest, in activity: Activity) -> UIAExchange {
        let exchange = UIAExchange()
        let asking: @MainActor () async -> Void = {
            exchange.answer = await model.respond(to: request)
        }
        activity.root("test.uiaExchange", operation: asking)
        return exchange
    }

    /// The password the user types resumes the suspended exchange and clears the sheet.
    @Test func typedPasswordAnswersTheSuspendedExchange() async {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel()
        let answer = Self.ask(model, Self.passwordStage, in: activity)
        await activity.quiescent()
        let asking = model.state

        // Act
        model.submitPassword("correct horse")

        // Assert
        #expect(asking == .asking(Self.passwordStage))
        await activity.quiescent()
        #expect(answer.answer == .password(Passphrase("correct horse")))
        #expect(model.state == .idle)
    }

    /// A rejected stage is shown again with the rejection attached, and the exchange stays open until cancelled.
    @Test func rejectedStageIsShownWithItsRejectionAndCancelEndsTheExchange() async {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel()
        let answer = Self.ask(model, Self.rejectedPasswordStage, in: activity)
        await activity.quiescent()
        let asking = model.state

        // Act
        model.cancel()

        // Assert
        #expect(asking == .asking(Self.rejectedPasswordStage))
        await activity.quiescent()
        #expect(answer.answer == .cancel)
        #expect(model.state == .idle)
    }

    /// A second stage while one waits cancels the first, so no exchange stays suspended without a sheet.
    @Test func secondStageCancelsTheFirstAndShowsItself() async {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel()
        let token = UIAStageRequest(session: nil, step: .collectRegistrationToken, previousAttempt: .none)
        let first = Self.ask(model, Self.passwordStage, in: activity)
        await activity.quiescent()
        let firstShown = model.state

        // Act
        let second = Self.ask(model, token, in: activity)
        await activity.quiescent()
        let firstAnswer = first.answer
        let shown = model.state
        model.submitRegistrationToken(" token-1 ")
        await activity.quiescent()

        // Assert
        #expect(firstShown == .asking(Self.passwordStage))
        #expect(firstAnswer == .cancel)
        #expect(shown == .asking(token))
        #expect(second.answer == .registrationToken("token-1"))
    }

    /// Terms, an email address and its confirmation are answered with what the user did.
    @Test func termsEmailAndConfirmationAreAnsweredAsTheUserDidThem() async {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel()
        let terms = UIAStageRequest(session: nil, step: .acceptTerms([]), previousAttempt: .none)
        let email = UIAStageRequest(session: nil, step: .collectEmailAddress, previousAttempt: .none)
        let validation = UIAStageRequest(
            session: nil, step: .awaitEmailValidation(ThreePidValidation(sid: "sid", clientSecret: "secret")), previousAttempt: .none)
        var shown: [UIAStageState] = []

        // Act
        let termsAnswer = Self.ask(model, terms, in: activity)
        await activity.quiescent()
        shown.append(model.state)
        model.acceptTerms()
        await activity.quiescent()
        let accepted = termsAnswer.answer
        let emailAnswer = Self.ask(model, email, in: activity)
        await activity.quiescent()
        shown.append(model.state)
        model.submitEmailAddress("  ada@example.org ")
        await activity.quiescent()
        let address = emailAnswer.answer
        let validationAnswer = Self.ask(model, validation, in: activity)
        await activity.quiescent()
        shown.append(model.state)
        model.confirmEmail()
        await activity.quiescent()
        let confirmed = validationAnswer.answer

        // Assert
        #expect(shown == [.asking(terms), .asking(email), .asking(validation)])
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

/// The exchange side of a stage: the answer the sheet gave it, once it gave one.
@MainActor
private final class UIAExchange {
    /// The answer, absent while the exchange waits.
    var answer: UIAAnswer?
}
