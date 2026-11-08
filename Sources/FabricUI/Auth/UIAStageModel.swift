package import FabricAPI
package import FabricAccount
internal import FabricCore
internal import Foundation

/// What the user-interactive-authentication sheet shows.
nonisolated package enum UIAStageState: Sendable, Equatable {
    /// No stage waits for the user.
    case idle
    /// A stage waits for the user's answer.
    case asking(UIAStageRequest)
    /// The terms stage waits for the user to tick every policy and accept them.
    case acceptingTerms(TermsAcceptance)
}

/// The terms stage as the user works through it: the request, its policies and the ones ticked so far. The spec
/// asks for a checkbox per policy and an answer only once the user accepted each (`m.login.terms`), so the ticks
/// belong to this one request: a new request, a re-ask after a rejection included, starts with none ticked.
nonisolated package struct TermsAcceptance: Sendable, Equatable {
    /// The `acceptTerms` request shown.
    package let request: UIAStageRequest
    /// The policies of the request, in the server's order.
    package let policies: [TermsPolicy]
    /// The identifiers of the policies the user ticked.
    package let accepted: Set<String>

    /// The terms stage of `request` with `accepted` ticked; only the model builds it, from the request's own policies.
    fileprivate init(request: UIAStageRequest, policies: [TermsPolicy], accepted: Set<String>) {
        self.request = request
        self.policies = policies
        self.accepted = accepted
    }

    /// Whether every listed policy is ticked, so the stage may be answered.
    package var isComplete: Bool {
        policies.allSatisfy { accepted.contains($0.id) }
    }
}

/// The sheet that answers the user stages of an interactive exchange (EI 1.9, ES 1.4.5): the password, terms, a
/// registration token, an email address with its confirmation, and a phone number with the code of its text message
/// (or the confirmation that the user followed it) and Resend Code, and a parked operation's browser step (Continue in
/// Browser, then Done). It is the `UIAResponder` the sign-in executor and
/// the parked-intent flows call, so the exchange suspends here until the user answers or cancels.
///
/// A stage the server rejected is asked again with `previousAttempt` set, so the sheet names the rejection and keeps
/// the exchange; only `cancel()` ends it. The terms stage keeps a tick per policy and answers only once every policy
/// is ticked; its ticks start empty for each request. A second request while one waits cancels the first, so no caller
/// stays suspended without a sheet to answer it. The exchange waits for the user as an external wait on `ui.uiaStage`
/// (backbone 3.7, CR-W13-41), so a manual clock never waits for the answer.
///
/// ```swift
/// let sheet = UIAStageModel()
/// let session = try await flows.register(username: "ada", password: password, on: options.validationHosts, deviceName: nil, responder: sheet)
/// ```
package final class UIAStageModel: StateModel<UIAStageState>, UIAResponder {
    /// The suspended exchange, resumed by the user's answer.
    private var waiting: TrackedResumer<UIAAnswer, Never>?

    /// A sheet with nothing to answer.
    package init() {
        super.init(.idle)
    }

    /// Shows `request` and suspends until the user answers it.
    nonisolated package func respond(to request: UIAStageRequest) async -> UIAAnswer {
        await ask(request)
    }

    /// Answers the password stage.
    package func submitPassword(_ text: String) {
        answer(.password(Passphrase(text)))
    }

    /// Answers the registration-token stage.
    package func submitRegistrationToken(_ token: String) {
        answer(.registrationToken(token.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// The identifiers of the policies ticked in the terms stage shown; none when no terms stage is shown.
    package var acceptedPolicies: Set<String> {
        guard case .acceptingTerms(let terms) = state else {
            return []
        }
        return terms.accepted
    }

    /// Whether the terms stage shown has every policy ticked, so `acceptTerms()` answers it.
    package var canAcceptTerms: Bool {
        guard case .acceptingTerms(let terms) = state else {
            return false
        }
        return terms.isComplete
    }

    /// Ticks or unticks the policy `policyId` of the terms stage shown; an identifier the stage does not list, or no
    /// terms stage, changes nothing.
    package func setAccepted(_ policyId: String, _ accepted: Bool) {
        guard case .acceptingTerms(let terms) = state, terms.policies.contains(where: { $0.id == policyId }) else {
            return
        }
        let ticked = accepted ? terms.accepted.union([policyId]) : terms.accepted.subtracting([policyId])
        move(to: .acceptingTerms(TermsAcceptance(request: terms.request, policies: terms.policies, accepted: ticked)))
    }

    /// Accepts the listed terms once every policy is ticked; before that the stage stays shown and nothing is
    /// answered.
    package func acceptTerms() {
        guard canAcceptTerms else {
            return
        }
        answer(.acceptedTerms)
    }

    /// Answers the email stage with the address to validate.
    package func submitEmailAddress(_ address: String) {
        answer(.emailAddress(address.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// Reports that the user followed the validation link.
    package func confirmEmail() {
        answer(.emailConfirmed)
    }

    /// Answers the phone stage with the number to validate and the country it is dialled from. A number that
    /// cannot be sent (no two-letter country, nothing typed) throws and leaves the stage waiting.
    package func submitPhoneNumber(country: String, number: String) throws(PhoneNumberError) {
        answer(.phoneNumber(try PhoneNumber(country: country, number: number)))
    }

    /// Answers the phone stage with the code of the text message, passed on exactly as typed like every validation
    /// code (`ValidationCode`). An empty code, or one longer than 255 code points, throws and leaves the stage waiting.
    package func submitPhoneCode(_ code: String) throws(ValidationCodeError) {
        answer(.phoneCode(try ValidationCode(code)))
    }

    /// Reports that the user followed the text message (a server that validates the number on its own).
    package func confirmPhone() {
        answer(.phoneConfirmed)
    }

    /// Asks for another text message to the same number.
    package func resendPhoneCode() {
        answer(.resendPhoneCode)
    }

    /// Continue in Browser of a browser step: the operation opens the step's page in the default browser and asks
    /// again for Done (DESIGN 3.22.12).
    package func openBrowserPage() {
        answer(.openBrowserPage)
    }

    /// Done of a browser step whose page is open: the user finished there, so the request is resubmitted with the
    /// session alone and the server's answer decides.
    package func finishBrowserStep() {
        answer(.browserFinished)
    }

    /// Ends the exchange: the sheet was closed or the user chose not to continue.
    package func cancel() {
        answer(.cancel)
    }

    /// Shows `request` and waits.
    private func ask(_ request: UIAStageRequest) async -> UIAAnswer {
        answer(.cancel)
        return await ExternalWait.wait(on: "ui.uiaStage") { (resumer: TrackedResumer<UIAAnswer, Never>) in
            waiting = resumer
            move(to: Self.shown(request))
        }
    }

    /// The state that shows `request`: the terms stage with nothing ticked, or the stage as asked.
    private static func shown(_ request: UIAStageRequest) -> UIAStageState {
        guard case .acceptTerms(let policies) = request.step else {
            return .asking(request)
        }
        return .acceptingTerms(TermsAcceptance(request: request, policies: policies, accepted: []))
    }

    /// Resumes the suspended exchange with `answer` and clears the sheet.
    private func answer(_ answer: UIAAnswer) {
        guard let continuation = waiting else {
            return
        }
        waiting = nil
        move(to: .idle)
        continuation.resume(returning: answer)
    }
}
