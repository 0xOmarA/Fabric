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
            session: nil, step: .awaitEmailValidation(ThreePidValidation(sid: "sid", clientSecret: "secret")), previousAttempt: .none)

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

    /// The phone stage is answered with the typed number (country upper-cased, spaces trimmed), the code of the text
    /// message, the confirmation that the user followed it, or Resend Code.
    @Test(.timeLimit(.minutes(1))) func phoneNumberCodeConfirmationAndResendAreAnsweredAsTheUserDidThem() async throws {
        // Arrange
        let model = UIAStageModel()
        let number = UIAStageRequest(session: nil, step: .collectPhoneNumber, previousAttempt: .none)
        let pending = PhoneValidation(
            number: try PhoneNumber(country: "GB", number: "07700900123"), session: ThreePidValidation(sid: "sid", clientSecret: "secret"),
            sendAttempt: 1, code: .submitURL(try EndpointURL("https://example.org/submit")))
        let code = UIAStageRequest(session: nil, step: .awaitPhoneValidation(pending), previousAttempt: .none)

        // Act
        async let numberAnswer = Self.ask(model, number)
        _ = await awaitState(of: model) { $0 == .asking(number) }
        try model.submitPhoneNumber(country: " gb", number: " 07700900123 ")
        let typedNumber = await numberAnswer
        async let codeAnswer = Self.ask(model, code)
        _ = await awaitState(of: model) { $0 == .asking(code) }
        model.submitPhoneCode(" 123456\n")
        let typedCode = await codeAnswer
        async let resendAnswer = Self.ask(model, code)
        _ = await awaitState(of: model) { $0 == .asking(code) }
        model.resendPhoneCode()
        let resend = await resendAnswer
        async let confirmAnswer = Self.ask(model, code)
        _ = await awaitState(of: model) { $0 == .asking(code) }
        model.confirmPhone()
        let confirmed = await confirmAnswer

        // Assert
        #expect(typedNumber == .phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")))
        #expect(typedCode == .phoneCode("123456"))
        #expect(resend == .resendPhoneCode)
        #expect(confirmed == .phoneConfirmed)
    }

    /// A number without a two-letter country is refused before it reaches the exchange, which keeps waiting on the
    /// same stage.
    @Test(.timeLimit(.minutes(1))) func phoneNumberWithoutACountryKeepsTheStageWaiting() async throws {
        // Arrange
        let model = UIAStageModel()
        let number = UIAStageRequest(session: nil, step: .collectPhoneNumber, previousAttempt: .none)
        async let answer = Self.ask(model, number)
        _ = await awaitState(of: model) { $0 == .asking(number) }

        // Act
        let refused = Result { () throws(PhoneNumberError) in try model.submitPhoneNumber(country: "United Kingdom", number: "07700900123") }
        let stillAsking = model.state
        model.cancel()

        // Assert
        #expect(refused.failure == .countryNotTwoLetters)
        #expect(stillAsking == .asking(number))
        #expect(await answer == .cancel)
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

extension Result {
    /// The failure, or `nil` for a success.
    fileprivate var failure: Failure? {
        switch self {
        case .success: nil
        case .failure(let error): error
        }
    }
}
