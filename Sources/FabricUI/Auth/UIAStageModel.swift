package import FabricAccount
internal import FabricCore
internal import Foundation

/// What the user-interactive-authentication sheet shows.
nonisolated package enum UIAStageState: Sendable, Equatable {
    /// No stage waits for the user.
    case idle
    /// A stage waits for the user's answer.
    case asking(UIAStageRequest)
}

/// The sheet that answers the user stages of an interactive exchange (EI 1.9, ES 1.4.5): the password, terms, a
/// registration token and an email address with its confirmation. It is the `UIAResponder` the sign-in executor and
/// the parked-intent flows call, so the exchange suspends here until the user answers or cancels.
///
/// A stage the server rejected is asked again with `previousAttempt` set, so the sheet names the rejection and keeps
/// the exchange; only `cancel()` ends it. A second request while one waits cancels the first, so no caller stays
/// suspended without a sheet to answer it. The exchange waits for the user as an external wait on `ui.uiaStage`
/// (backbone 3.7, CR-W13-41), so a manual clock never waits for the answer.
///
/// ```swift
/// let sheet = UIAStageModel()
/// let session = try await flows.register(username: "ada", password: password, on: server, deviceName: nil, responder: sheet)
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

    /// Accepts the listed terms.
    package func acceptTerms() {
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

    /// Ends the exchange: the sheet was closed or the user chose not to continue.
    package func cancel() {
        answer(.cancel)
    }

    /// Shows `request` and waits.
    private func ask(_ request: UIAStageRequest) async -> UIAAnswer {
        answer(.cancel)
        return await ExternalWait.wait(on: "ui.uiaStage") { (resumer: TrackedResumer<UIAAnswer, Never>) in
            waiting = resumer
            move(to: .asking(request))
        }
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
