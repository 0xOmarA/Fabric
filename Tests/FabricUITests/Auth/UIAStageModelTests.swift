import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricTestTime
import Foundation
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
            exchange.answer = await model.responder(for: .registration).respond(to: request)
        }
        activity.root("test.uiaExchange", operation: asking)
        return exchange
    }

    /// The password the user types resumes the suspended exchange and clears the sheet.
    @Test func typedPasswordAnswersTheSuspendedExchange() async {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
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
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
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
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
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
    @Test func termsEmailAndConfirmationAreAnsweredAsTheUserDidThem() async throws {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
        let policies = try AuthFixtures.termsPolicies()
        let terms = UIAStageRequest(session: nil, step: .acceptTerms(policies), previousAttempt: .none)
        let email = UIAStageRequest(session: nil, step: .collectEmailAddress, previousAttempt: .none)
        let validation = UIAStageRequest(
            session: nil, step: .awaitEmailValidation(ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: nil)), previousAttempt: .none)
        var shown: [UIAStageState] = []

        // Act
        let termsAnswer = Self.ask(model, terms, in: activity)
        await activity.quiescent()
        let termsShown = model.state
        for policy in policies {
            model.setAccepted(policy.id, true)
        }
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
        guard case .acceptingTerms(let shownTerms) = termsShown else {
            Issue.record("the terms stage was not shown with its policies: \(termsShown)")
            return
        }
        #expect(shownTerms.request == terms)
        #expect(shown == [.asking(email), .asking(validation)])
        #expect(accepted == .acceptedTerms)
        #expect(address == .emailAddress("ada@example.org"))
        #expect(confirmed == .emailConfirmed)
    }

    /// With two policies, accepting while only one is ticked leaves the stage shown and the exchange suspended;
    /// once both are ticked the acceptance answers it. Unticking takes a policy back out.
    @Test func termsAreAnsweredOnlyOnceEveryPolicyIsTicked() async throws {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
        let policies = try AuthFixtures.termsPolicies()
        let terms = UIAStageRequest(session: nil, step: .acceptTerms(policies), previousAttempt: .none)
        let answer = Self.ask(model, terms, in: activity)
        await activity.quiescent()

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
        await activity.quiescent()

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
        #expect(answer.answer == .acceptedTerms)
        #expect(model.state == .idle)
    }

    /// Ticks belong to one request: the server asking the terms again (a rejection attached) shows them unticked.
    @Test func termsTicksResetForEachRequest() async throws {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
        let policies = try AuthFixtures.termsPolicies()
        let first = UIAStageRequest(session: nil, step: .acceptTerms(policies), previousAttempt: .none)
        let again = UIAStageRequest(session: nil, step: .acceptTerms(policies), previousAttempt: .rejected(.forbidden))
        let firstAnswer = Self.ask(model, first, in: activity)
        await activity.quiescent()
        for policy in policies {
            model.setAccepted(policy.id, true)
        }

        // Act
        let secondAnswer = Self.ask(model, again, in: activity)
        await activity.quiescent()
        let cancelled = firstAnswer.answer
        let shown = model.state
        let ticked = model.acceptedPolicies
        model.acceptTerms()
        let unanswered = model.state
        model.cancel()
        await activity.quiescent()

        // Assert
        #expect(cancelled == .cancel)
        guard case .acceptingTerms(let terms) = shown, terms.request == again else {
            Issue.record("the re-asked terms were not shown: \(shown)")
            return
        }
        #expect(terms.accepted.isEmpty)
        #expect(ticked.isEmpty)
        #expect(unanswered == shown)
        #expect(secondAnswer.answer == .cancel)
    }

    /// The phone stage is answered with the typed number (country upper-cased, spaces trimmed), the code of the text
    /// message exactly as typed (a validation code is never modified), the confirmation that the user followed it, or
    /// Resend Code.
    @Test func phoneNumberCodeConfirmationAndResendAreAnsweredAsTheUserDidThem() async throws {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
        let number = UIAStageRequest(session: nil, step: .collectPhoneNumber, previousAttempt: .none)
        let pending = PhoneValidation(
            number: try PhoneNumber(country: "GB", number: "07700900123"),
            session: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: try EndpointURL("https://example.org/submit")), sendAttempt: 1)
        let code = UIAStageRequest(session: nil, step: .awaitPhoneValidation(pending), previousAttempt: .none)
        let typed = try ValidationCode(" 123456 ")
        var shown: [UIAStageState] = []

        // Act
        let numberAnswer = Self.ask(model, number, in: activity)
        await activity.quiescent()
        shown.append(model.state)
        try model.submitPhoneNumber(country: " gb", number: " 07700900123 ")
        await activity.quiescent()
        let typedNumber = numberAnswer.answer
        let codeAnswer = Self.ask(model, code, in: activity)
        await activity.quiescent()
        shown.append(model.state)
        try model.submitPhoneCode(" 123456 ")
        await activity.quiescent()
        let typedCode = codeAnswer.answer
        let resendAnswer = Self.ask(model, code, in: activity)
        await activity.quiescent()
        shown.append(model.state)
        model.resendPhoneCode()
        await activity.quiescent()
        let resend = resendAnswer.answer
        let confirmAnswer = Self.ask(model, code, in: activity)
        await activity.quiescent()
        shown.append(model.state)
        model.confirmPhone()
        await activity.quiescent()
        let confirmed = confirmAnswer.answer

        // Assert
        #expect(shown == [.asking(number), .asking(code), .asking(code), .asking(code)])
        #expect(typedNumber == .phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")))
        #expect(typedCode == .phoneCode(typed))
        #expect(resend == .resendPhoneCode)
        #expect(confirmed == .phoneConfirmed)
    }

    /// A number without a two-letter country is refused before it reaches the exchange, which keeps waiting on the
    /// same stage.
    @Test func phoneNumberWithoutACountryKeepsTheStageWaiting() async throws {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
        let number = UIAStageRequest(session: nil, step: .collectPhoneNumber, previousAttempt: .none)
        let answer = Self.ask(model, number, in: activity)
        await activity.quiescent()

        // Act
        let refused = Result { () throws(PhoneNumberError) in try model.submitPhoneNumber(country: "United Kingdom", number: "07700900123") }
        await activity.quiescent()
        let stillAsking = model.state
        let unanswered = answer.answer
        model.cancel()
        await activity.quiescent()

        // Assert
        #expect(refused.failure == .countryNotTwoLetters)
        #expect(stillAsking == .asking(number))
        #expect(unanswered == nil)
        #expect(answer.answer == .cancel)
    }

    /// A code that cannot be sent, empty or longer than the 255 code points a validation code may have, is refused
    /// before it reaches the exchange, which keeps waiting on the same stage; a code of exactly 255 code points answers.
    @Test func phoneCodeThatCannotBeSentKeepsTheStageWaiting() async throws {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
        let pending = PhoneValidation(
            number: try PhoneNumber(country: "GB", number: "07700900123"),
            session: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: try EndpointURL("https://example.org/submit")), sendAttempt: 1)
        let code = UIAStageRequest(session: nil, step: .awaitPhoneValidation(pending), previousAttempt: .none)
        let longest = String(repeating: "é", count: ValidationCode.maximumLength)
        let longestCode = try ValidationCode(longest)
        let answer = Self.ask(model, code, in: activity)
        await activity.quiescent()

        // Act
        let empty = Result { () throws(ValidationCodeError) in try model.submitPhoneCode("") }
        let tooLong = Result { () throws(ValidationCodeError) in try model.submitPhoneCode(longest + "1") }
        await activity.quiescent()
        let stillAsking = model.state
        let unanswered = answer.answer
        try model.submitPhoneCode(longest)
        await activity.quiescent()

        // Assert
        #expect(empty.failure == .empty)
        #expect(tooLong.failure == .tooLong)
        #expect(stillAsking == .asking(code))
        #expect(unanswered == nil)
        #expect(answer.answer == .phoneCode(longestCode))
    }

    /// A browser step is shown as asked; Continue in Browser answers it with the request to open its page, and once
    /// the page is open Done answers that the user finished there.
    @Test func browserStepAnswersContinueInBrowserThenDone() async throws {
        // Arrange
        let activity = Activity.tracked()
        let model = UIAStageModel(time: ManualTimeSource().timeSource)
        let page = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/m.login.sso/fallback/web?session=s"))
        let toOpen = UIAStageRequest(session: try UIASessionID("s"), step: .completeInBrowser(page, .fallback(.sso)), previousAttempt: .none)
        let opened = toOpen.with(browser: .opened)

        // Act
        let openAnswer = Self.ask(model, toOpen, in: activity)
        await activity.quiescent()
        let shownToOpen = model.state
        model.openBrowserPage()
        await activity.quiescent()
        let continued = openAnswer.answer
        let doneAnswer = Self.ask(model, opened, in: activity)
        await activity.quiescent()
        let shownOpened = model.state
        model.finishBrowserStep()
        await activity.quiescent()
        let done = doneAnswer.answer

        // Assert
        #expect(shownToOpen == .asking(toOpen))
        #expect(continued == .openBrowserPage)
        #expect(shownOpened == .asking(opened))
        #expect(done == .browserFinished)
        #expect(model.state == .idle)
    }

    /// An answer with nothing waiting changes nothing.
    @Test func answerWithNoStageWaitingChangesNothing() {
        // Arrange
        let model = UIAStageModel(time: ManualTimeSource().timeSource)

        // Act
        model.submitPassword("late")
        model.cancel()

        // Assert
        #expect(model.state == .idle)
    }

    /// A phone number the server refused is asked for again with why (DESIGN 3.22.12): held by another account, or not
    /// allowed by the server; any other refusal keeps the general line.
    @Test func refusedPhoneNumberSaysWhyItWasRefused() {
        // Arrange
        let refusals: [MatrixErrorKind] = [.threepidInUse, .threepidDenied, .forbidden]

        // Act
        let lines = refusals.map { refusal in
            AuthCopy.stageRejection(UIAStageRequest(session: nil, step: .collectPhoneNumber, previousAttempt: .rejected(refusal)))
        }

        // Assert
        #expect(
            lines == [
                "This phone number is already used by another account.", "The server doesn't accept this phone number.",
                "The server did not accept that. Try again.",
            ])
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

/// The exchange side of a stage: the answer the sheet gave it, once it gave one.
@MainActor
private final class UIAExchange {
    /// The answer, absent while the exchange waits.
    var answer: UIAAnswer?
}
