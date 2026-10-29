package import FabricAPI
package import FabricCore

/// The state of one user-interactive authentication exchange (EI 1.9).
///
/// One resumable state machine (`UIAExchange`) serves login, registration, login-token generation and, through
/// the parked intents of other packages, cross-signing reset, device deletion, password change and
/// deactivation. A wrong password re-prompts in `awaitingStage` with the rejection attached; it never abandons
/// a journaled operation (C67).
package enum UIAState: Sendable, Equatable {
    /// The server listed flows; the planner picks the first flow whose stages Fabric supports.
    case challenged(UIAChallenge)
    /// A stage needs user input (password, token, terms, email, phone number or code, a browser page).
    case awaitingStage(UIAStageRequest)
    /// A request is on its way; waiting for the server's answer.
    case submitting(UIAStageKind)
    /// The server accepted; the protected request completed.
    case completed
    /// The user cancelled, no flow can be completed, the server's stage parameters are invalid, or the request
    /// failed; the protected operation returns to its consistent state.
    case abandoned(UIAAbandonment)
}

/// What one stage needs from the user, as the sign-in sheet renders it.
package struct UIAStageRequest: Sendable, Equatable {
    /// The UIA session, when the server named one.
    package let session: UIASessionID?
    /// The planner's step: what to collect or open.
    package let step: UIANextStep
    /// Whether the server rejected the previous attempt of this stage (a wrong password, an invalid token), so
    /// the sheet can say so while it asks again.
    package let previousAttempt: StageError

    /// A request for `step` in `session`.
    package init(session: UIASessionID?, step: UIANextStep, previousAttempt: StageError) {
        self.session = session
        self.step = step
        self.previousAttempt = previousAttempt
    }
}

/// What a submission carried.
package enum UIAStageKind: Sendable, Equatable {
    /// The protected request without `auth`, which asks the server for its flows.
    case initialRequest
    /// A stage answer of this type.
    case stage(AuthStageType)
    /// `auth: {session}` alone, after a browser stage the server completes on its own pages.
    case sessionOnly
}

/// Why an exchange ended without completing.
package enum UIAAbandonment: Sendable, Equatable {
    /// The user cancelled a stage.
    case cancelledByUser
    /// No offered flow can be completed by Fabric.
    case unsupported([UIAFlow])
    /// The server sent parameters Fabric cannot show for a stage of the chosen flow (terms without a version, a
    /// translation or a usable address); the spec says the exchange stops with an error presented to the user.
    case invalidParameters(UIAParametersProblem)
    /// The server asked again for an automatic stage Fabric had just submitted, without completing it.
    case noProgress(AuthStageType)
    /// The browser sheet could not be presented or failed.
    case browser(WebAuthFailure)
    /// The protected request failed for a reason other than UIA.
    case failed(NetworkFailure)
}

/// What the user answered to a stage request.
package enum UIAAnswer: Sendable, Equatable {
    /// The account password (`collectPassword`).
    case password(Passphrase)
    /// A registration token (`collectRegistrationToken`).
    case registrationToken(String)
    /// The listed policies were accepted (`acceptTerms`).
    case acceptedTerms
    /// The address to validate (`collectEmailAddress`).
    case emailAddress(String)
    /// The user followed the validation link (`awaitEmailValidation`).
    case emailConfirmed
    /// The number to validate (`collectPhoneNumber`).
    case phoneNumber(PhoneNumber)
    /// The code of the text message (`awaitPhoneValidation` whose code goes to a `submit_url`).
    case phoneCode(String)
    /// The user followed the text message (`awaitPhoneValidation` whose server validates on its own).
    case phoneConfirmed
    /// Send the text message again (`awaitPhoneValidation`).
    case resendPhoneCode
    /// The user cancelled.
    case cancel
}

/// The sheet that answers stage requests: FabricPresentation's UIA view model in the app, a script in tests.
package protocol UIAResponder: Sendable {
    /// Asks the user for what `request` needs and returns the answer, or `.cancel`.
    func respond(to request: UIAStageRequest) async -> UIAAnswer
}

/// Why an interactive request did not complete.
package enum UIAFailure: Error, Sendable, Equatable {
    /// The exchange was abandoned for this reason.
    case abandoned(UIAAbandonment)
}
